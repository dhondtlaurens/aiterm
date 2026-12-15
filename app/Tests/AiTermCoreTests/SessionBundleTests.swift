import Foundation
import Synchronization
import Testing
#if canImport(Darwin)
import Darwin
#endif
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite(.blocking) struct SessionBundleTests {
    private var hooksFolder: URL { HookClientRuntime.fixture.hookCommand.deletingLastPathComponent() }

    private var resources: HarnessResources {
        HarnessResources.bundled(resourceURL: hooksFolder.deletingLastPathComponent())
    }

    private func context(home: URL, endpoint: HookEndpoint? = nil, runtime: HookClientRuntime = .fixture,
                         resources: HarnessResources? = nil, readOnly: Bool = false) -> SessionBundleContext {
        SessionBundleContext(
            home: home,
            endpoint: endpoint ?? HookEndpoint(home: home),
            runtime: runtime,
            resources: resources ?? self.resources,
            readOnly: readOnly
        )
    }

    private func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    private func makeSchemaOneBundle(in root: URL) throws -> (runtime: HookClientRuntime, claudeShim: String, agyShim: String) {
        let manager = FileManager.default
        let hooks = root.appendingPathComponent("hooks")
        let daemon = root.appendingPathComponent("daemon/aitermd")
        try manager.createDirectory(at: hooks, withIntermediateDirectories: true)
        try manager.createDirectory(at: daemon, withIntermediateDirectories: true)
        for name in ["hook-transport.sh", "claude-statusline-shim.sh", "agy-statusline-shim.sh"] {
            try manager.copyItem(at: hooksFolder.appendingPathComponent(name), to: hooks.appendingPathComponent(name))
        }
        let legacyHook = hooks.appendingPathComponent("aiterm-hook.sh")
        try Data("#!/bin/zsh -f\n# AiTerm hook command schema: 1.\nsource \"${0:A:h}/hook-transport.sh\" || exit 1\naiterm_post \"$1\" \"$2\" \"${3:-2}\"\n".utf8)
            .write(to: legacyHook)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacyHook.path)
        let script = daemon.appendingPathComponent("hook_client.py")
        try manager.copyItem(at: HookClientRuntime.fixture.script, to: script)
        return (
            HookClientRuntime(python: HookClientRuntime.fixture.python, script: script),
            hooks.appendingPathComponent("claude-statusline-shim.sh").path,
            hooks.appendingPathComponent("agy-statusline-shim.sh").path
        )
    }

    private func fakeCodexAppServer(in dir: URL, responseJSON: String, counterFile: URL? = nil,
                                    recordCodexHome: URL? = nil, sleepSeconds: Int = 0) throws -> URL {
        let scriptURL = dir.appendingPathComponent("codex")
        let countLine = counterFile.map { "printf x >> \(AgentCommand.shellQuote($0.path))\n" } ?? ""
        let envLine = recordCodexHome.map { "printf '%s' \"${CODEX_HOME-<unset>}\" > \(AgentCommand.shellQuote($0.path))\n" } ?? ""
        let body = sleepSeconds > 0
            ? "read a; read b; read c; sleep \(sleepSeconds)\n"
            : """
              read a; echo '{"id":1,"result":{"userAgent":"test"}}'
              read b; read c
              echo '\(responseJSON)'
              sleep 30
              """
        let script = "#!/bin/sh\n\(countLine)\(envLine)\(body)\n"
        try Data(script.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    private func hooksListJSON(trustByEvent: [String: String], enabled: Bool = true) throws -> String {
        let hooks = CodexAppServer.expectedSessionHookEvents.sorted().map { event -> [String: Any] in
            [
                "eventName": event,
                "source": "sessionFlags",
                "sourcePath": "/<session-flags>/config.toml",
                "key": "/<session-flags>/config.toml:\(event):0:0",
                "trustStatus": trustByEvent[event] ?? "trusted",
                "enabled": enabled,
            ]
        }
        let payload: [String: Any] = ["id": 2, "result": ["data": [["cwd": "/tmp", "errors": [], "warnings": [], "hooks": hooks]]]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Claude

    @Test func claudeBundleWritesPrivatePluginAndSettingsWithoutMutatingGlobalConfig() throws {
        let home = try ScratchFolder.make("sb-claude-")
        defer { try? FileManager.default.removeItem(at: home) }
        let userSettings = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: userSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalUserJSON = #"{"statusLine":{"type":"command","command":"my-custom-sl --flag","padding":2}}"#
        try Data(originalUserJSON.utf8).write(to: userSettings)

        let bundle = try #require(try Harness.claude.prepareSessionBundle(context(home: home)))
        let sessions = AiTermPaths.sessionsDirectory(home: home)
        let plugin = sessions.appendingPathComponent("claude-plugin")
        let settingsFile = sessions.appendingPathComponent("claude-settings.json")
        let originalFile = sessions.appendingPathComponent("claude-statusline-original.cmd")

        #expect(bundle.arguments == ["--plugin-dir", plugin.path, "--settings", settingsFile.path])
        #expect(bundle.environment == [
            "AITERM_SESSION_BUNDLE": "1",
            "AITERM_STATUSLINE_ORIGINAL_FILE": originalFile.path,
        ])
        #expect(bundle.wrapperScript == nil)
        #expect(try mode(of: sessions) == 0o700)
        #expect(try mode(of: plugin) == 0o700)
        #expect(try mode(of: settingsFile) == 0o600)
        #expect(try mode(of: originalFile) == 0o600)

        // Global user settings stayed byte-identical.
        #expect(try String(contentsOf: userSettings, encoding: .utf8) == originalUserJSON)
        // Foreign statusLine command preserved for the shim, along with padding: 2.
        #expect(try String(contentsOf: originalFile, encoding: .utf8) == "my-custom-sl --flag")
        let sessionSettings = try #require(JSONSerialization.jsonObject(with: try Data(contentsOf: settingsFile)) as? [String: Any])
        let statusLine = try #require(sessionSettings["statusLine"] as? [String: Any])
        #expect(statusLine["command"] as? String == resources[.claude])
        #expect(statusLine["padding"] as? Int == 2)

        // Plugin hooks carry arg 4 'session' and SubagentStop stays waited-on with printf '{}'.
        let pluginJSON = try String(contentsOf: plugin.appendingPathComponent(".claude-plugin/plugin.json"), encoding: .utf8)
        #expect(pluginJSON == #"{"name":"aiterm-hooks"}"#)
        let hooksObj = try #require(JSONSerialization.jsonObject(with: try Data(contentsOf: plugin.appendingPathComponent("hooks/hooks.json"))) as? [String: Any])
        let hooks = try #require(hooksObj["hooks"] as? [String: [[String: Any]]])
        #expect(Set(hooks.keys) == Set(ClaudeSettings.events))
        let stopHook = try #require((hooks["Stop"]?.first?["hooks"] as? [[String: Any]])?.first)
        #expect((stopHook["command"] as? String)?.hasSuffix(" 'session'") == true)
        let subagentStop = try #require((hooks["SubagentStop"]?.first?["hooks"] as? [[String: Any]])?.first)
        #expect((subagentStop["command"] as? String)?.contains(" 'session' >/dev/null 2>&1; printf '{}'") == true)
        #expect(subagentStop["async"] == nil)
    }

    @Test func claudeStatusLineHandlesMissingOursAndMalformedSettingsSafely() throws {
        let home = try ScratchFolder.make("sb-claude-sl-")
        defer { try? FileManager.default.removeItem(at: home) }
        let originalFile = AiTermPaths.sessionsDirectory(home: home).appendingPathComponent("claude-statusline-original.cmd")

        // Missing user settings → empty session original file + AITERM_STATUSLINE_ORIGINAL_FILE set (no stale fallback).
        let missing = try #require(try Harness.claude.prepareSessionBundle(context(home: home)))
        #expect(missing.environment["AITERM_STATUSLINE_ORIGINAL_FILE"] == originalFile.path)
        #expect(try String(contentsOf: originalFile, encoding: .utf8).isEmpty)

        // Malformed user settings → degrades gracefully to empty original file.
        let userSettings = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: userSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not valid json".utf8).write(to: userSettings)
        let malformed = try #require(try Harness.claude.prepareSessionBundle(context(home: home)))
        #expect(malformed.environment["AITERM_STATUSLINE_ORIGINAL_FILE"] == originalFile.path)
        #expect(try String(contentsOf: originalFile, encoding: .utf8).isEmpty)

        // Already pointing to AiTerm's shim → AITERM_STATUSLINE_ORIGINAL_FILE left unset so shim falls back to global original.
        try Data(#"{"statusLine":{"type":"command","command":"/Applications/AiTerm.app/Contents/Resources/hooks/claude-statusline-shim.sh"}}"#.utf8)
            .write(to: userSettings)
        let ours = try #require(try Harness.claude.prepareSessionBundle(context(home: home)))
        #expect(ours.environment["AITERM_STATUSLINE_ORIGINAL_FILE"] == nil)
    }

    @Test func claudeSkipsRedundantSessionHooksBesideOlderSchemaOneGlobalBundle() throws {
        let home = try ScratchFolder.make("sb-claude-old-")
        let oldBundleDir = try ScratchFolder.make("sb-old-bundle-")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: oldBundleDir)
        }
        let old = try makeSchemaOneBundle(in: oldBundleDir)
        let endpoint = HookEndpoint(home: home)
        try ClaudeDriver(home: home, endpoint: endpoint, shimPath: old.claudeShim, runtime: old.runtime).install()

        // New bundle prepares session bundle against home with schema-1 global driver installed → skips --plugin-dir.
        let bundle = try #require(try Harness.claude.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        #expect(!bundle.arguments.contains("--plugin-dir"))
        #expect(bundle.arguments.contains("--settings"))
        #expect(bundle.environment["AITERM_SESSION_BUNDLE"] == nil)

        // Replacing global statusLine with a custom command makes Driver.probe() report .outdated,
        // yet the schema-1 global hooks are still active — must still skip --plugin-dir while
        // injecting --settings to preserve the custom status line.
        let claudeSettingsURL = home.appendingPathComponent(".claude/settings.json")
        var settingsObj = try #require(JSONSerialization.jsonObject(with: try Data(contentsOf: claudeSettingsURL)) as? [String: Any])
        settingsObj["statusLine"] = ["type": "command", "command": "echo custom-claude-sl"]
        try JSONSerialization.data(withJSONObject: settingsObj, options: ClaudeSettings.jsonOptions).write(to: claudeSettingsURL)
        #expect(ClaudeDriver(home: home, endpoint: endpoint, shimPath: try #require(resources[.claude]), runtime: .fixture).probe().state == .outdated)
        let customSLBundle = try #require(try Harness.claude.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        #expect(!customSLBundle.arguments.contains("--plugin-dir"))
        #expect(customSLBundle.arguments.contains("--settings"))
        #expect(customSLBundle.environment["AITERM_SESSION_BUNDLE"] == nil)
        let originalFile = try #require(customSLBundle.environment["AITERM_STATUSLINE_ORIGINAL_FILE"])
        #expect(try String(contentsOfFile: originalFile, encoding: .utf8) == "echo custom-claude-sl")

        // Once repaired to schema-2 bundle, --plugin-dir and AITERM_SESSION_BUNDLE=1 are injected normally.
        try ClaudeDriver(home: home, endpoint: endpoint, shimPath: try #require(resources[.claude]), runtime: .fixture).install()
        let upgraded = try #require(try Harness.claude.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        #expect(upgraded.arguments.contains("--plugin-dir"))
        #expect(upgraded.environment["AITERM_SESSION_BUNDLE"] == "1")
    }

    // MARK: - Antigravity

    @Test func agyBundleWritesHooksAndSingleMergedSettingsForReviewAndNormal() throws {
        let home = try ScratchFolder.make("sb-agy-")
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = AiTermPaths.sessionsDirectory(home: home)

        // Normal launch with no user statusLine sets stack_with_default: true.
        let normal = try #require(try Harness.agy.prepareSessionBundle(context(home: home, readOnly: false)))
        let agyDir = sessions.appendingPathComponent("agy")
        let normalSettings = sessions.appendingPathComponent("agy-settings.json")
        let originalFile = sessions.appendingPathComponent("agy-statusline-original.cmd")
        #expect(normal.arguments == ["--add-dir", agyDir.path, "--settings", normalSettings.path])
        #expect(normal.environment == [
            "AITERM_SESSION_BUNDLE": "1",
            "AITERM_STATUSLINE_ORIGINAL_FILE": originalFile.path,
        ])
        #expect(!normal.replacesSettingsFlag)

        let normalObj = try #require(JSONSerialization.jsonObject(with: try Data(contentsOf: normalSettings)) as? [String: Any])
        let normalSL = try #require(normalObj["statusLine"] as? [String: Any])
        #expect(normalSL["command"] as? String == resources[.agy])
        #expect(normalSL["stack_with_default"] as? Bool == true)
        #expect(normalObj["permissions"] == nil)

        // Review launch merges statusLine + permissions.deny into ONE --settings file with replacesSettingsFlag = true.
        let review = try #require(try Harness.agy.prepareSessionBundle(context(home: home, readOnly: true)))
        let reviewSettings = sessions.appendingPathComponent("agy-review-settings.json")
        #expect(review.arguments == ["--add-dir", agyDir.path, "--settings", reviewSettings.path])
        #expect(review.replacesSettingsFlag)
        let reviewObj = try #require(JSONSerialization.jsonObject(with: try Data(contentsOf: reviewSettings)) as? [String: Any])
        #expect((reviewObj["statusLine"] as? [String: Any])?["command"] as? String == resources[.agy])
        let deny = try #require((reviewObj["permissions"] as? [String: Any])?["deny"] as? [String])
        #expect(deny.contains("write_file(*)"))
        #expect(deny.contains("command(git commit)"))

        // Hooks file carries arg 4 'session' and trailing printf '{}'.
        let hooksObj = try #require(JSONSerialization.jsonObject(with: try Data(contentsOf: agyDir.appendingPathComponent(".agents/hooks.json"))) as? [String: Any])
        let aiterm = try #require(hooksObj["aiterm"] as? [String: [[String: Any]]])
        #expect(Set(aiterm.keys) == Set(AgyHooks.events))
        let stopCmd = try #require(aiterm["Stop"]?.first?["command"] as? String)
        #expect(stopCmd.contains(" 'session' >/dev/null 2>&1; printf '{}'"))
    }

    @Test func agySkipsRedundantSessionHooksBesideOlderSchemaOneGlobalBundle() throws {
        let home = try ScratchFolder.make("sb-agy-old-")
        let oldBundleDir = try ScratchFolder.make("sb-agy-old-bundle-")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: oldBundleDir)
        }
        let old = try makeSchemaOneBundle(in: oldBundleDir)
        let endpoint = HookEndpoint(home: home)
        try AgyDriver(home: home, endpoint: endpoint, shimPath: old.agyShim, runtime: old.runtime).install()

        let bundle = try #require(try Harness.agy.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        #expect(!bundle.arguments.contains("--add-dir"))
        #expect(bundle.arguments.contains("--settings"))
        #expect(bundle.environment["AITERM_SESSION_BUNDLE"] == nil)

        // Replacing Antigravity's global statusLine with a custom command makes AgyDriver.probe()
        // report .outdated, yet schema-1 global hooks are still active — must still skip --add-dir.
        let agySettingsURL = home.appendingPathComponent(AgyStatusLine.path)
        try Data(#"{"statusLine":{"type":"command","command":"echo custom-agy-sl"}}"#.utf8).write(to: agySettingsURL)
        #expect(AgyDriver(home: home, endpoint: endpoint, shimPath: try #require(resources[.agy]), runtime: .fixture).probe().state == .outdated)
        let customSLBundle = try #require(try Harness.agy.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        #expect(!customSLBundle.arguments.contains("--add-dir"))
        #expect(customSLBundle.arguments.contains("--settings"))
        #expect(customSLBundle.environment["AITERM_SESSION_BUNDLE"] == nil)
        let originalFile = try #require(customSLBundle.environment["AITERM_STATUSLINE_ORIGINAL_FILE"])
        #expect(try String(contentsOfFile: originalFile, encoding: .utf8) == "echo custom-agy-sl")
    }

    // MARK: - Codex

    @Test func codexSkipsSessionBundleWhenGlobalDriverIsCurrentAndInjectsWrapperWhenMissingOrOutdated() throws {
        let home = try ScratchFolder.make("sb-codex-")
        defer { try? FileManager.default.removeItem(at: home) }
        let endpoint = HookEndpoint(home: home)

        // Missing global driver → injects stable 0700 wrapper script.
        let bundle = try #require(try Harness.codex.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        let wrapperPath = try #require(bundle.wrapperScript)
        let wrapperURL = URL(fileURLWithPath: wrapperPath)
        #expect(wrapperURL == AiTermPaths.sessionsDirectory(home: home).appendingPathComponent("codex-launch.sh"))
        #expect(try mode(of: wrapperURL) == 0o700)
        #expect(bundle.environment == ["AITERM_SESSION_BUNDLE": "1"])
        let script = try String(contentsOf: wrapperURL, encoding: .utf8)
        #expect(script.contains("AITERM_SESSION_BUNDLE=1 codex "))
        #expect(!script.contains("set -eu"))
        #expect(!script.contains("exec codex "))
        #expect(script.contains(#"env_vars=["ITERM_SESSION_ID","AITERM_SESSION_BUNDLE"]"#))
        #expect(script.contains(#"_aiterm_session_bundle="1""#))
        #expect(bundle.arguments.contains { $0.contains(" 'session'") })
        #expect(!script.contains("--dangerously-bypass-hook-trust"))

        // Second call keeps wrapper byte-identical.
        let second = try #require(try Harness.codex.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        #expect(second == bundle)
        #expect(try String(contentsOf: wrapperURL, encoding: .utf8) == script)

        // Current global driver → skips injection AND unreadyReason returns nil without locating codex.
        try CodexDriver(home: home, endpoint: endpoint, runtime: .fixture).install()
        #expect(try Harness.codex.prepareSessionBundle(context(home: home, endpoint: endpoint)) == nil)
        let locateCalled = Mutex(false)
        let reason = Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture) { _ in
            locateCalled.withLock { $0 = true }
            return nil
        }
        #expect(reason == nil)
        #expect(!locateCalled.withLock { $0 })

        // Outdated global driver → injects wrapper again.
        let configURL = home.appendingPathComponent(CodexDriver.configPath)
        try Data("# >>> aiterm hooks >>>\n# <<< aiterm hooks <<<\n".utf8).write(to: configURL)
        #expect(try Harness.codex.prepareSessionBundle(context(home: home, endpoint: endpoint))?.wrapperScript == wrapperPath)
    }

    @Test func codexTrustCheckVerifiesLiveHooksListFailsClosedAndInvalidatesCache() throws {
        CodexAppServer.clearSessionHooksTrustCache()
        let home = try ScratchFolder.make("sb-codex-trust-")
        let bin = try ScratchFolder.make("sb-codex-bin-")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: bin)
        }
        let endpoint = HookEndpoint(home: home)
        let counter = bin.appendingPathComponent("calls")

        // 1. All 6 trusted → ready; second call hits cache (still 1 invocation).
        let trustedBin = try fakeCodexAppServer(in: bin, responseJSON: try hooksListJSON(trustByEvent: [:]), counterFile: counter)
        #expect(Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in trustedBin.path }) == nil)
        #expect(Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in trustedBin.path }) == nil)
        #expect(try String(contentsOf: counter, encoding: .utf8).count == 1)

        // 2. Touching ~/.codex/config.toml invalidates the cache and re-runs hooks/list.
        let configURL = home.appendingPathComponent(CodexDriver.configPath)
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# changed\n".utf8).write(to: configURL)
        #expect(Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in trustedBin.path }) == nil)
        #expect(try String(contentsOf: counter, encoding: .utf8).count == 2)

        // 3. Untrusted hook → actionable message.
        let untrustedBin = try fakeCodexAppServer(in: bin, responseJSON: try hooksListJSON(trustByEvent: ["stop": "untrusted"]))
        #expect(Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in untrustedBin.path })
                == "Session hooks need review. Launch a Codex task once and choose “Trust all and continue”.")

        // 4. Modified (stale hash) hook → same untrusted message.
        let modifiedBin = try fakeCodexAppServer(in: bin, responseJSON: try hooksListJSON(trustByEvent: ["sessionStart": "modified"]))
        #expect(Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in modifiedBin.path })
                == "Session hooks need review. Launch a Codex task once and choose “Trust all and continue”.")

        // 5. Timeout / broken server → fails closed.
        let slowBin = try fakeCodexAppServer(in: bin, responseJSON: "{}", sleepSeconds: 30)
        let flags = CodexHookConfig.sessionFlags(endpoint: endpoint, runtime: .fixture)
        #expect(CodexAppServer.sessionHooksTrusted(executable: slowBin, extraArguments: flags, home: home,
                                                   environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"], timeout: 0.3) == .checkFailed)
        let brokenBin = bin.appendingPathComponent("codex-broken")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: brokenBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brokenBin.path)
        #expect(Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in brokenBin.path })
                == "Could not check session hook trust. Launch a Codex task once and choose “Trust all and continue”.")
    }

    @Test func codexTrustCheckHonorsConfiguredCodexHomeAndFailsClosedWhenLoginShellIsUnavailable() throws {
        CodexAppServer.clearSessionHooksTrustCache()
        let home = try ScratchFolder.make("sb-codex-home-")
        let customProfile = try ScratchFolder.make("sb-codex-profile-")
        let bin = try ScratchFolder.make("sb-codex-profile-bin-")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: customProfile)
            try? FileManager.default.removeItem(at: bin)
        }
        let endpoint = HookEndpoint(home: home)
        let recordedEnv = bin.appendingPathComponent("seen-codex-home")
        let fakeBin = try fakeCodexAppServer(in: bin, responseJSON: try hooksListJSON(trustByEvent: [:]), recordCodexHome: recordedEnv)

        // Explicit CODEX_HOME override is passed to codex app-server (not default ~/.codex).
        let configured = Harness.codex(config: CodexConfig(customProfile.path))
        #expect(configured.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in fakeBin.path }) == nil)
        #expect(try String(contentsOf: recordedEnv, encoding: .utf8) == customProfile.path)

        // Default CodexConfig() clears any CODEX_HOME override so the default profile is checked.
        CodexAppServer.clearSessionHooksTrustCache()
        #expect(Harness.codex.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in fakeBin.path }) == nil)
        #expect(try String(contentsOf: recordedEnv, encoding: .utf8) == "<unset>")

        // Current global Codex driver installed in customProfile skips trust check without launching codex.
        try CodexDriver(home: home, endpoint: endpoint, runtime: .fixture, codexConfig: CodexConfig(customProfile.path)).install()
        let locateCalled = Mutex(false)
        #expect(configured.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture) { _ in
            locateCalled.withLock { $0 = true }
            return fakeBin.path
        } == nil)
        #expect(!locateCalled.withLock { $0 })

        // Unavailable login shell fails closed rather than checking the wrong profile.
        let failedLocator = LoginShellLocator(shell: { _ in nil })
        let unavailable = Harness.codex(config: CodexConfig.loginShell(failedLocator))
        #expect(unavailable.sessionBundleUnreadyReason(home: home, endpoint: endpoint, runtime: .fixture, locate: { _ in fakeBin.path })
                == "Could not check session hook trust. Launch a Codex task once and choose “Trust all and continue”.")
    }

    // MARK: - Pi

    @Test func piBundleMaterializesSessionExtensionAndCoexistsWithLegacySchemaEight() throws {
        let home = try ScratchFolder.make("sb-pi-")
        defer { try? FileManager.default.removeItem(at: home) }
        let endpoint = HookEndpoint(home: home)

        // No global install → materializes sessions/pi/aiterm-status.ts with isSessionBundle = true.
        let bundle = try #require(try Harness.pi.prepareSessionBundle(context(home: home, endpoint: endpoint)))
        let extURL = AiTermPaths.sessionsDirectory(home: home).appendingPathComponent("pi/aiterm-status.ts")
        #expect(bundle.arguments == ["-e", extURL.path])
        #expect(bundle.environment == ["AITERM_SESSION_BUNDLE": "1"])
        let rendered = try String(contentsOf: extURL, encoding: .utf8)
        let encodedSocket = String(decoding: try JSONEncoder().encode(endpoint.socketPath), as: UTF8.self)
        #expect(rendered.contains("const isSessionBundle: boolean = true;"))
        #expect(rendered.contains(encodedSocket))
        #expect(!rendered.contains(PiDriver.sessionBundlePlaceholder))

        // Legacy schema-8 global extension targeting the current endpoint → skips -e to avoid double-posting.
        let globalURL = home.appendingPathComponent(PiDriver.path)
        try FileManager.default.createDirectory(at: globalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("// AiTerm PI extension schema: 8\nconst socketPath = \(encodedSocket);\n".utf8).write(to: globalURL)
        #expect(try Harness.pi.prepareSessionBundle(context(home: home, endpoint: endpoint)) == nil)

        // Legacy schema-8 targeting a DIFFERENT endpoint → still injects -e for the current endpoint.
        try Data("// AiTerm PI extension schema: 8\nconst socketPath = \"/elsewhere/hooks.sock\";\n".utf8).write(to: globalURL)
        #expect(try Harness.pi.prepareSessionBundle(context(home: home, endpoint: endpoint)) == bundle)

        // A schema-9 global copy yields under AITERM_SESSION_BUNDLE=1, so it is no legacy one after a newer schema ships.
        try Data("// AiTerm PI extension schema: 9\nconst socketPath = \(encodedSocket);\n".utf8).write(to: globalURL)
        #expect(try Harness.pi.prepareSessionBundle(context(home: home, endpoint: endpoint)) == bundle)

        // The current global install → injects -e normally.
        try PiDriver(home: home, endpoint: endpoint, source: try #require(resources[.pi])).install()
        #expect(try Harness.pi.prepareSessionBundle(context(home: home, endpoint: endpoint)) == bundle)
    }

    // MARK: - Provider fallback

    @Test func providerDegradesGracefullyWhenResourcesOrRuntimeAreUnavailable() throws {
        let home = try ScratchFolder.make("sb-provider-")
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(SessionBundleProvider.none.prepare(for: .claude) == nil)
        #expect(SessionBundleProvider.none.unreadyReason(for: .codex) == nil)

        let disallowed = HarnessResources([:], installationAllowed: false, unavailableReason: "translocated")
        let providerNoInstall = SessionBundleProvider.live(home: home, runtime: { .fixture }, resources: disallowed)
        #expect(providerNoInstall.prepare(for: .claude) == nil)
        #expect(providerNoInstall.unreadyReason(for: .codex) == nil)

        let providerNoRuntime = SessionBundleProvider.live(home: home, runtime: { nil }, resources: resources)
        #expect(providerNoRuntime.prepare(for: .claude) == nil)
        #expect(providerNoRuntime.unreadyReason(for: .codex) == nil)
    }
}
