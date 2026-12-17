import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#endif
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct SignalOperatorLaunchTests {
    @Test(.blocking) func aMissingGateScriptRetainsFailureBlocking() async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("missing-gate-")
            defer { try? FileManager.default.removeItem(at: home) }
            let runtime = HookClientRuntime(python: HookClientRuntime.fixture.python,
                                            script: home.appendingPathComponent("missing-client.py"))
            let gate = try JSONDecoder().decode(JSONValue.self, from: Data(OperatorLaunch.gateSettings(
                endpoint: .fixture, runtime: runtime, tokenFile: home.appendingPathComponent("token")).utf8))
            let hook = gate["hooks"]?["PreToolUse"]?.arrayValue?.first?["hooks"]?.arrayValue?.first
            #expect(hook?["onFailure"] == "block")
            let command = try #require(gate["hooks"]?["PreToolUse"]?.arrayValue?.first?["hooks"]?.arrayValue?.first?["command"]?.stringValue)
            let result = try ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", command], in: home, timeout: 5)
            #expect(result.status != 0, "onFailure:block must see a failed hook")
            #expect(result.stdout.isEmpty)
        }
    }

    @Test(.blocking) func anInterruptedPrepareCanReuseItsUnpublishedCredential() async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("prepare-retry-")
            defer { try? FileManager.default.removeItem(at: home) }
            let session = OperatorSession(createdAt: Date())
            let folder = OperatorLaunch.folder(home: home)
            let obstruction = folder.appendingPathComponent("brief.md")
            try FileManager.default.createDirectory(at: obstruction, withIntermediateDirectories: true)
            let profile = OperatorProfile(model: "sonnet", reasoning: "high", instructions: "")
            #expect(throws: (any Error).self) {
                try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home)
            }
            let credential = OperatorLaunch.credentialFile(for: session, in: folder)
            let unpublished = try String(contentsOf: credential, encoding: .utf8)
            try FileManager.default.removeItem(at: obstruction)
            let prepared = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home)
            #expect(prepared.token == unpublished)
            #expect(try String(contentsOf: credential, encoding: .utf8) == unpublished)
        }
    }

    @Test(.blocking, arguments: ["/missing/python", "/bin/false"])
    func anUnavailableClientFailsBeforePublishingOperatorFiles(python: String) async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("operator-unavailable-")
            defer { try? FileManager.default.removeItem(at: home) }
            let runtime = HookClientRuntime(python: URL(fileURLWithPath: python), script: HookClientRuntime.fixture.script)
            #expect(throws: HarnessServiceError.self) {
                try OperatorLaunch.prepare(session: OperatorSession(createdAt: Date()),
                                           profile: OperatorProfile(model: "sonnet", reasoning: "high", instructions: ""),
                                           runtime: runtime, home: home)
            }
            #expect(!FileManager.default.fileExists(atPath: OperatorLaunch.folder(home: home).path))
        }
    }

    @Test(.blocking) func generatedClientsKeepCredentialsPrivateAcrossRestartAndRotation() async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("operator-proof-")
            let socketRoot = URL(fileURLWithPath: "/tmp/hp-" + UUID().uuidString.prefix(8))
            defer {
                try? FileManager.default.removeItem(at: home)
                try? FileManager.default.removeItem(at: socketRoot)
            }
            try FileManager.default.createDirectory(at: socketRoot, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let endpoint = HookEndpoint(socketPath: socketRoot.appendingPathComponent("private/hooks.sock").path)
            var session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            let profile = OperatorProfile(model: "sonnet", reasoning: "high", instructions: "")
            var mcp: [JSONValue] = [], gate: [JSONValue] = []
            for _ in 1...2 {
                let prepared = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture,
                                                          endpoint: endpoint, home: home)
                let clients = OperatorLaunch.clientFolder(for: session, in: prepared.folder)
                mcp.append(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: clients.appendingPathComponent("mcp.json"))))
                gate.append(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: clients.appendingPathComponent("gate.json"))))
                session.generation += 1
            }
            let input: JSONValue = ["endpoint": .string(endpoint.socketPath), "mcp": .array(mcp), "gate": .array(gate)]
            let daemon = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent()
            let config = home.appendingPathComponent("probe.json")
            try PrivateFile.write(JSONEncoder().encode(input), to: config)
            let result = try ProcessRunner.run(HookClientRuntime.fixture.python,
                                               ["-I", daemon.appendingPathComponent("tests/operator_client_probe.py").path, config.path],
                                               in: home, timeout: 30)
            #expect(result.status == 0 && result.stdout == "private receiver proof passed\n", "\(result.stderr)")
        }
    }

    @Test(.blocking) func onePrivateFolderReusesOnlyTheCurrentGenerationsTokenAndDisablesIdleCompaction() async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("aiterm-signal-launch-")
            defer { try? FileManager.default.removeItem(at: home) }
            var session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            let profile = OperatorProfile(model: "sonnet", reasoning: "high", instructions: "Use the repository's own checks.")
            let first = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home)
            let same = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home)
            #expect(first.folder == OperatorLaunch.folder(home: home))
            #expect(first.token == same.token)
            #expect(first.folder.lastPathComponent == "operator")
            let credential = OperatorLaunch.credentialFile(for: session, in: first.folder)
            let clients = credential.deletingLastPathComponent()
            let gateBytes = try Data(contentsOf: clients.appendingPathComponent("gate.json"))
            let mcpBytes = try Data(contentsOf: clients.appendingPathComponent("mcp.json"))
            let launchBytes = try Data(contentsOf: clients.appendingPathComponent("launch.sh"))
            let launchText = String(decoding: launchBytes, as: UTF8.self)
            #expect(launchText.contains(AgentCommand.shellWord(clients.appendingPathComponent("gate.json").path)))
            #expect(launchText.contains(AgentCommand.shellWord(clients.appendingPathComponent("mcp.json").path)))
            let gateText = String(decoding: gateBytes, as: UTF8.self)
            #expect(!gateText.contains(first.token))
            #expect(try String(contentsOf: credential, encoding: .utf8) == first.token)
            let gate = try JSONDecoder().decode(JSONValue.self, from: gateBytes)
            #expect(gate["idleCompaction"] == false)
            #expect(gate["hooks"]?["PreToolUse"]?.arrayValue?.count == 1)
            let hook = gate["hooks"]?["PreToolUse"]?.arrayValue?.first?["hooks"]?.arrayValue?.first
            #expect(hook?["type"] == "command")
            #expect(hook?["onFailure"] == "block")
            #expect(hook?["timeout"] == 240)
            #expect(hook?["command"]?.stringValue?.contains(credential.path) == true)
            let config = try JSONDecoder().decode(JSONValue.self, from: mcpBytes)
            #expect(config["mcpServers"]?["aiterm"]?["type"] == "stdio")
            let args = config["mcpServers"]?["aiterm"]?["args"]?.arrayValue?.compactMap(\.stringValue) ?? []
            #expect(args.contains(credential.path) && args.contains(HookEndpoint(home: home).socketPath))
            let brief = try String(contentsOf: first.folder.appendingPathComponent("brief.md"), encoding: .utf8)
            #expect(brief.hasSuffix("Use the repository's own checks.\n"))
            for file in [first.folder.appendingPathComponent("token"), first.folder.appendingPathComponent("session.json"),
                         credential, clients.appendingPathComponent("mcp.json"), clients.appendingPathComponent("gate.json"),
                         clients.appendingPathComponent("launch.sh")] {
                let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
                #expect(mode == 0o600)
            }
            for name in ["mcp.json", "gate.json", "launch.sh"] {
                try PrivateFile.write(Data("synthetic legacy sender".utf8), to: first.folder.appendingPathComponent(name))
            }
            session.generation += 1
            let fresh = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home)
            #expect(fresh.folder == first.folder && fresh.token != first.token)
            #expect(try OperatorLaunch.authority(in: first.folder)?.generation == 2)
            #expect(try String(contentsOf: credential, encoding: .utf8) == first.token)
            #expect(OperatorLaunch.credentialFile(for: session, in: fresh.folder) != credential)
            #expect(try Data(contentsOf: clients.appendingPathComponent("mcp.json")) == mcpBytes)
            #expect(try Data(contentsOf: clients.appendingPathComponent("gate.json")) == gateBytes)
            #expect(try Data(contentsOf: clients.appendingPathComponent("launch.sh")) == launchBytes)
            #expect(first.command != fresh.command, "even a delayed eval captures its generation's launch file")
            for name in ["mcp.json", "gate.json", "launch.sh"] {
                #expect(!FileManager.default.fileExists(atPath: first.folder.appendingPathComponent(name).path))
            }
        }
    }

    /// Claude takes a command-line prompt's turn before its MCP servers connect, and takes none when they do: the
    /// first message would find no run_status. No chat, fresh or resumed, is launched with one; a fresh chat's first
    /// message is the `chat_opened` wake (`OperatorWaker`). An earlier build's `first-message.md` is removed.
    @Test(.blocking) func noChatIsLaunchedWithAFirstMessage() async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("aiterm-signal-launch-")
            defer { try? FileManager.default.removeItem(at: home) }
            let session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            let profile = OperatorProfile(model: "sonnet", reasoning: "high", instructions: "")
            let folder = OperatorLaunch.folder(home: home)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stale = folder.appendingPathComponent("first-message.md")
            try Data("AiTerm opened this chat.".utf8).write(to: stale)
            func launched(resuming conversation: String?) throws -> String {
                let prepared = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home, resuming: conversation)
                let launch = OperatorLaunch.clientFolder(for: session, in: prepared.folder).appendingPathComponent(OperatorLaunch.launchFile)
                return (try? String(contentsOf: launch, encoding: .utf8)) ?? prepared.command
            }
            let fresh = try launched(resuming: nil)
            #expect(!FileManager.default.fileExists(atPath: stale.path))
            for line in [fresh, try launched(resuming: "c0nv")] {
                #expect(line.hasSuffix(AgentCommand.shellWord("--strict-mcp-config")), "nothing follows the last option: \(line)")
                #expect(!line.contains("first-message"))
            }
            let gate = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: OperatorLaunch.clientFolder(for: session, in: folder).appendingPathComponent(OperatorLaunch.gateFile)))
            let matchers = try #require(gate["hooks"]?["PreToolUse"]?.arrayValue)
            let hooks = try #require(matchers.first?["hooks"]?.arrayValue)
            #expect(hooks.first?["onFailure"] == "block")
        }
    }

    /// Claude asks to trust each `--add-dir` folder it has no saved trust for, and never saves it
    /// for the home folder: a project there would stop every launch on that question. The Operator
    /// adds no folder and reads through allowed Read, Grep and Glob instead.
    @Test(.blocking) func theLaunchAddsNoFolderAndAllowsTheReadTools() async throws {
        let folder = URL(fileURLWithPath: "/run")
        func allowed(_ words: [String]) -> [String] {
            Array(words.drop { $0 != "--allowedTools" }.dropFirst().prefix { !$0.hasPrefix("--") })
        }
        for words in [OperatorLaunch.launchWords(model: "sonnet", effort: "high", folder: folder),
                      OperatorLaunch.launchWords(model: "sonnet", effort: "high", folder: folder, resuming: "c0nv")] {
            #expect(!words.contains("--add-dir"))
            #expect(allowed(words) == ["mcp__aiterm__*", "Bash", "Read", "Grep", "Glob"])
            #expect(words.last == "--strict-mcp-config")
        }
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("aiterm-signal-launch-")
            defer { try? FileManager.default.removeItem(at: home) }
            let session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            let prepared = try OperatorLaunch.prepare(session: session, profile: OperatorProfile(model: "sonnet", reasoning: "high", instructions: ""), runtime: .fixture,
                                                      home: home)
            let line = (try? String(contentsOf: OperatorLaunch.clientFolder(for: session, in: prepared.folder)
                .appendingPathComponent(OperatorLaunch.launchFile), encoding: .utf8)) ?? prepared.command
            #expect(!line.contains("--add-dir"))
            #expect(line.contains("--allowedTools 'mcp__aiterm__*' Bash Read Grep Glob --strict-mcp-config"))
        }
    }

    @Test func theCurrentContextTokensDecodeWithoutBreakingOlderSessions() throws {
        let bytes = Data(#"{"sessionId":"s","windowId":"w","active":false,"work":[],"tabIndex":0,"agent":"claude","state":"idle","title":"Operator","cwd":"/operator","contextTokens":39239}"#.utf8)
        let session = try JSONDecoder().decode(SessionInfo.self, from: bytes)
        #expect(session.contextTokens == 39239)
        let old = Data(#"{"sessionId":"s","windowId":"w","active":false,"work":[],"tabIndex":0,"agent":"claude","state":"idle","title":"Operator","cwd":"/operator"}"#.utf8)
        #expect(try JSONDecoder().decode(SessionInfo.self, from: old).contextTokens == nil)
    }
    @Test(arguments: [(nil, false), ("", false), ("unknown", false), ("2.1.294", false), ("2.1.295", true), ("2.1.301", true), ("2.2.0", true)])
    func theGateRequiresAKnownVersionWithBlockingHookFailures(version: String?, supported: Bool) {
        #expect(OperatorLaunch.supportsUserDecisionGate(version, for: .claude) == supported)
    }

    @Test(arguments: [(nil, false), ("", false), ("unknown", false), ("0.173.9", false), ("0.174.0", true), ("0.175.0", true), ("1.0.0", true)])
    func codexOperatorRequiresMinimumVersion0_174_0(version: String?, supported: Bool) {
        #expect(OperatorLaunch.supportsUserDecisionGate(version, for: .codex) == supported)
        #expect(!OperatorLaunch.supportsUserDecisionGate("9.9.9", for: .agy))
        #expect(!OperatorLaunch.supportsUserDecisionGate("9.9.9", for: .pi))
    }

    @Test(.blocking) func codexGeneratedClientsKeepCredentialsPrivateAndEnforceToolPolicy() async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("codex-operator-proof-")
            let socketRoot = URL(fileURLWithPath: "/tmp/hc-" + UUID().uuidString.prefix(8))
            defer {
                try? FileManager.default.removeItem(at: home)
                try? FileManager.default.removeItem(at: socketRoot)
            }
            try FileManager.default.createDirectory(at: socketRoot, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let endpoint = HookEndpoint(socketPath: socketRoot.appendingPathComponent("private/hooks.sock").path)
            var session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            let profile = OperatorProfile(model: "gpt-6-astra", reasoning: "medium", instructions: "Follow repo checks.")
            var scripts: [JSONValue] = []
            var folder: URL?
            for _ in 1...2 {
                let prepared = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture,
                                                          endpoint: endpoint, home: home, agent: .codex)
                folder = prepared.folder
                #expect(prepared.command.hasPrefix(". "))
                #expect(!OperatorLaunch.needsClientReload(home: home, agent: .codex))
                let launch = OperatorLaunch.clientFolder(for: session, in: prepared.folder).appendingPathComponent(OperatorLaunch.launchFile)
                scripts.append(.string(launch.path))
                // Codex Operator must not touch ~/.codex/config.toml to trust its folder.
                #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path))
                session.generation += 1
            }
            let rawFolder = try #require(folder)
            let physical = realpath(rawFolder.path, nil).map { ptr in defer { free(ptr) }; return String(cString: ptr) } ?? rawFolder.path
            let input: JSONValue = [
                "mode": "codex",
                "endpoint": .string(endpoint.socketPath),
                "launchScripts": .array(scripts),
                "physicalFolder": .string(physical),
            ]
            let daemon = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent()
            let config = home.appendingPathComponent("probe-codex.json")
            try PrivateFile.write(JSONEncoder().encode(input), to: config)
            let result = try ProcessRunner.run(HookClientRuntime.fixture.python,
                                               ["-I", daemon.appendingPathComponent("tests/operator_client_probe.py").path, config.path],
                                               in: home, timeout: 30)
            #expect(result.status == 0 && result.stdout == "codex private receiver proof passed\n", "\(result.stderr)")
        }
    }

    @Test(.blocking) func codexOperatorComposesTelemetryWhenNoGlobalDriverAndOmitsBriefOnResume() async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("codex-operator-resume-")
            defer { try? FileManager.default.removeItem(at: home) }
            let endpoint = HookEndpoint(home: home)
            let session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000))
            let profile = OperatorProfile(model: "gpt-6-astra", reasoning: "medium", instructions: "Always cite files.")

            // Even if the user disabled hooks in config.toml, the Operator launch explicitly re-enables them.
            let codexDir = home.appendingPathComponent(".codex")
            try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
            try "[features]\nhooks = false\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

            // Without global Codex driver, session telemetry hooks are composed alongside the Operator gate.
            let fresh = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture,
                                                   endpoint: endpoint, home: home, agent: .codex)
            let freshScript = try String(contentsOf: OperatorLaunch.clientFolder(for: session, in: fresh.folder)
                .appendingPathComponent(OperatorLaunch.launchFile), encoding: .utf8)
            #expect(freshScript.contains("features.hooks=true"))
            #expect(freshScript.contains("AITERM_SESSION_BUNDLE=1"))
            #expect(freshScript.contains("mcp_servers.aiterm_hooks="))
            #expect(freshScript.components(separatedBy: "tool_timeout_sec=240").count == 2)
            #expect(freshScript.contains("developer_instructions="))
            #expect(!freshScript.contains("first-message.md"))

            // With a .current global Codex driver and a resumed conversation, telemetry and brief are omitted.
            let driver = CodexDriver(home: home, endpoint: endpoint, runtime: .fixture)
            try driver.install()
            let resumed = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture,
                                                     endpoint: endpoint, home: home, resuming: "thread-1", agent: .codex)
            let resumedScript = try String(contentsOf: OperatorLaunch.clientFolder(for: session, in: resumed.folder)
                .appendingPathComponent(OperatorLaunch.launchFile), encoding: .utf8)
            #expect(!resumedScript.contains("AITERM_SESSION_BUNDLE=1"))
            #expect(!resumedScript.contains("mcp_servers.aiterm_hooks="))
            #expect(resumedScript.contains("tool_timeout_sec=240"))
            #expect(!resumedScript.contains("developer_instructions="))
            #expect(!resumedScript.contains("first-message.md"))
            #expect(resumedScript.contains("codex resume thread-1"))
        }
    }

    @Test(.blocking, arguments: [AgentKind.claude, AgentKind.codex])
    func unavailableLoginShellFailsClosedBeforePublishingOperatorFiles(agent: AgentKind) async throws {
        try await BackgroundWork.run {
            let home = try ScratchFolder.make("operator-shell-unavailable-")
            defer { try? FileManager.default.removeItem(at: home) }
            let failingLocator = LoginShellLocator(names: ["claude", "codex"], shell: { _ in nil })
            let config = HarnessConfig(claude: .loginShell(failingLocator), codex: .loginShell(failingLocator))
            #expect(throws: HarnessServiceError.self) {
                try OperatorLaunch.prepare(session: OperatorSession(createdAt: Date()),
                                           profile: OperatorProfile(model: "sonnet", reasoning: "high", instructions: ""),
                                           runtime: .fixture, home: home, config: config, agent: agent)
            }
            #expect(!FileManager.default.fileExists(atPath: OperatorLaunch.folder(home: home).appendingPathComponent("session.json").path))
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude.json").path))
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path))
        }
    }

    @Test func unsupportedHarnessesRefuseOperatorPrepare() throws {
        let home = try ScratchFolder.make("operator-unsupported-")
        defer { try? FileManager.default.removeItem(at: home) }
        for agent in [AgentKind.agy, AgentKind.pi] {
            #expect(throws: HarnessServiceError.self) {
                try OperatorLaunch.prepare(session: OperatorSession(createdAt: Date()),
                                           profile: OperatorProfile(model: "m", reasoning: nil, instructions: ""),
                                           runtime: .fixture, home: home, agent: agent)
            }
        }
    }

    @Test func codexOperatorPreToolUseTrustParsesExpectedEvents() throws {
        let trusted = Data(#"{"data":[{"hooks":[{"eventName":"preToolUse","source":"sessionFlags","trustStatus":"trusted","enabled":true}]}]}"#.utf8)
        let untrusted = Data(#"{"data":[{"hooks":[{"eventName":"preToolUse","source":"sessionFlags","trustStatus":"untrusted","enabled":true}]}]}"#.utf8)
        #expect(CodexAppServer.parseSessionHooksTrust(trusted, expectedEvents: ["preToolUse"]) == .trusted)
        #expect(CodexAppServer.parseSessionHooksTrust(untrusted, expectedEvents: ["preToolUse"]) == .untrusted)
        #expect(CodexAppServer.parseSessionHooksTrust(trusted, expectedEvents: CodexAppServer.expectedSessionHookEvents.union(["preToolUse"])) == .checkFailed)
    }

    @Test(.blocking) func needsClientReloadUsesRecordedAuthorityAgentNotSettingsChoice() throws {
        let home = try ScratchFolder.make("operator-reload-agent-")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000), agent: .codex)
        let profile = OperatorProfile(agent: .codex, model: "gpt-6-astra", reasoning: "medium", instructions: "")
        _ = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home, agent: .codex)

        // Authority records `.codex`; checking reload even if Settings now picks `.claude` must NOT raise a false reload notice.
        #expect(!OperatorLaunch.needsClientReload(home: home))
        #expect(!OperatorLaunch.needsClientReload(home: home, agent: .claude))

        // Removing Codex's expected launch.sh makes needsClientReload report true.
        let launchFile = OperatorLaunch.clientFolder(for: session, in: OperatorLaunch.folder(home: home))
            .appendingPathComponent(OperatorLaunch.launchFile)
        try FileManager.default.removeItem(at: launchFile)
        #expect(OperatorLaunch.needsClientReload(home: home))
    }

    @Test(.blocking) func claudeOperatorGateExplicitlyReEnablesHooksAgainstUserDisableAllHooks() throws {
        let home = try ScratchFolder.make("operator-claude-hooks-enabled-")
        defer { try? FileManager.default.removeItem(at: home) }
        let claudeDir = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try Data(#"{"disableAllHooks":true}"#.utf8).write(to: claudeDir.appendingPathComponent("settings.json"))

        let session = OperatorSession(createdAt: Date(timeIntervalSince1970: 1_800_000_000), agent: .claude)
        let profile = OperatorProfile(agent: .claude, model: "claude-opus-5-5", reasoning: "high", instructions: "")
        let prepared = try OperatorLaunch.prepare(session: session, profile: profile, runtime: .fixture, home: home, agent: .claude)
        let gateURL = OperatorLaunch.clientFolder(for: session, in: prepared.folder).appendingPathComponent(OperatorLaunch.gateFile)
        let gateJSON = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: gateURL)) as? [String: Any])
        #expect(gateJSON["disableAllHooks"] as? Bool == false)
    }
}
