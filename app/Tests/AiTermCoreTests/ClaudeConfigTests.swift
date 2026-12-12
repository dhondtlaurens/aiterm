import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite(.blocking) struct ClaudeConfigTests {
    @Test func aTransientShellFailureCannotFreezeTheHelpersProfiles() async throws {
        let calls = Mutex(0)
        let locator = LoginShellLocator(names: [], environmentVariables: ["CODEX_HOME"], shell: { _ in
            calls.withLock { count in
                count += 1
                return count == 1 ? nil : "--aiterm-claude-config-dir--\n~/First Profile\n--aiterm-env--CODEX_HOME\n~/Second Profile\n--aiterm-python-candidates--\n"
            }
        })
        let config = HarnessConfig(claude: .loginShell(locator), codex: .loginShell(locator))
        let home = ScratchHome.bare
        let profile = try await config.helperProfile(home: home)
        #expect(profile.claudeDirectory == home.appendingPathComponent("First Profile").path)
        #expect(profile.environment["AITERM_CODEX_SESSIONS"] == home.appendingPathComponent("Second Profile/sessions").path)
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func stoppingTheHelperCancelsAProfileRetry() async {
        let asked = TestLatch()
        let locator = LoginShellLocator(names: [], shell: { _ in asked.signal(); return nil })
        let config = HarnessConfig(codex: .loginShell(locator))
        let startup = Task { try await config.helperProfile(home: ScratchHome.bare) }
        await asked.wait()
        startup.cancel()
        await #expect(throws: CancellationError.self) { _ = try await startup.value }
    }

    @Test func aFailedProfileLookupCannotInstallIntoTheDefaultDirectory() throws {
        let home = try ScratchFolder.make("unavailable-profile-")
        defer { try? FileManager.default.removeItem(at: home) }
        let locator = LoginShellLocator(names: [], shell: { _ in nil })
        let drivers: [any HarnessDriver] = [
            ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/bin/sh", runtime: .fixture, claudeConfig: .loginShell(locator)),
            CodexDriver(home: home, endpoint: .fixture, runtime: .fixture, codexConfig: .loginShell(locator)),
        ]
        for driver in drivers {
            #expect(driver.probe().state == .resourceUnavailable)
            #expect(throws: HarnessServiceError.self) { try driver.install() }
        }
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path))
    }

    @Test func resolvesUnsetEmptyAbsoluteAndTilde() {
        let home = ScratchHome.bare
        for value in [nil, ""] as [String?] {
            #expect(ClaudeConfig(value).directory(home: home) == home.appendingPathComponent(".claude"))
            #expect(ClaudeConfig(value).globalJSON(home: home) == home.appendingPathComponent(".claude.json"))
        }
        #expect(ClaudeConfig("~/Claude Profile").directory(home: home) == home.appendingPathComponent("Claude Profile"))
        #expect(ClaudeConfig("~").directory(home: home) == home)
        #expect(ClaudeConfig("/tmp/Claude Profile").directory(home: home).path == "/tmp/Claude Profile")
        #expect(ClaudeConfig("~/.claude").globalJSON(home: home) == home.appendingPathComponent(".claude/.claude.json"))
    }

    @Test func theTwoHarnessesKeepIndependentOverridesIncludingAnAnsweredDefault() {
        let calls = Mutex(0)
        let locator = LoginShellLocator(names: [], environmentVariables: ["CODEX_HOME"], shell: { _ in
            calls.withLock { count in
                count += 1
                return count == 1 ? nil : "--aiterm-claude-config-dir--\n\n--aiterm-env--CODEX_HOME\n~/Code Profile\n--aiterm-python-candidates--\n"
            }
        })
        let first = ClaudeConfig.loginShell(locator), second = CodexConfig.loginShell(locator)
        #expect(second.resolve() == .unavailable)
        #expect(first.resolve() == .resolved(nil))
        #expect(second.directory(home: ScratchHome.bare) == ScratchHome.bare.appendingPathComponent("Code Profile"))
        locator.forget()
        #expect(first.resolve() == .resolved(nil))
        #expect(second.resolve() == .resolved("~/Code Profile"))
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func loginShellValueIsReadAlongsideExecutableLocations() throws {
        let locator = LoginShellLocator(shell: { query in
            #expect(query.contains("CLAUDE_CONFIG_DIR"))
            return "banner\nclaude\t/usr/bin/true\n--aiterm-claude-config-dir--\n~/Claude Profile\n--aiterm-python-candidates--\n/usr/bin/python3\n"
        })
        let answers = try #require(locator.current())
        #expect(answers.claudeConfigDirectory == "~/Claude Profile")
        #expect(answers.executables["claude"] == "/usr/bin/true")
        #expect(answers.pythonOutput == "/usr/bin/python3\n")
    }

    @Test func movedReadersAndDriverUseOnlyTheConfiguredFolder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func write(_ path: String, _ text: String) throws {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let config = ClaudeConfig("~/profile")
        try write(".claude/settings.json", #"{"availableModels":["wrong"]}"#)
        try write("profile/settings.json", #"{"availableModels":["moved"]}"#)
        try write("profile/.claude.json", #"{"additionalModelOptionsCache":[{"value":"extra"}]}"#)
        try write("profile/cache/model-catalog/org-cc.json", #"{"catalog":{"config":{"models":[{"id":"cached"}]}}}"#)
        let catalogue = ModelCatalogue(home: home, runner: .nothingInstalled, config: HarnessConfig(claude: config))
        #expect(catalogue.read(.claude).models.map(\.id) == ["cached", "moved", "extra"])
        try write("profile/settings.json", #"{"availableModels":["updated-longer"]}"#)
        #expect(catalogue.read(.claude).models.map(\.id) == ["cached", "updated-longer", "extra"])
        try write("profile/skills/user/SKILL.md", "---\nname: user\ndescription: user skill\n---\nBody")
        try write("profile/commands/command.md", "A command")
        try write("project/.claude/skills/local/SKILL.md", "---\nname: local\ndescription: project skill\n---\nBody")
        try write(".claude/commands/wrong.md", "Wrong")
        try write("profile/plugins/cache/official/plugin/1.0/skills/plugin-skill/SKILL.md", "---\ndescription: Plugin skill\n---\nBody")
        let skills = SkillCatalog.discover(agent: .claude, projectPath: home.appendingPathComponent("project").path,
                                           home: home, config: HarnessConfig(claude: config))
        #expect(Set(skills.map(\.name)) == ["user", "command", "local", "plugin:plugin-skill"])
        let shim = HookClientRuntime.fixture.hookCommand.deletingLastPathComponent().appendingPathComponent("claude-statusline-shim.sh").path
        let driver = ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture, claudeConfig: config)
        try driver.install()
        #expect(ClaudeSettings.statusLineIsInstalled(home: home, shimPath: shim, claudeConfig: config))
        #expect(!ClaudeSettings.statusLineIsInstalled(home: home, shimPath: shim))
        #expect(try String(contentsOf: home.appendingPathComponent(".claude/settings.json"), encoding: .utf8) == #"{"availableModels":["wrong"]}"#)
        try write("profile/settings.json", "invalid JSON")
        #expect(throws: (any Error).self) { try driver.install() }
        #expect(try String(contentsOf: home.appendingPathComponent("profile/settings.json"), encoding: .utf8) == "invalid JSON")
        #expect(driver.probe().explanation?.contains("~/profile/settings.json") == true)
    }
}

extension ClaudeConfigTests {
    @Test func theShellQueryPreservesSpacesAndLiteralShellCharacters() throws {
        let locator = LoginShellLocator(names: ["true"])
        let result = try ProcessRunner.run(URL(fileURLWithPath: "/bin/zsh"),
                                           ["-fc", "CLAUDE_CONFIG_DIR='~/Claude $profile; folder'; " + locator.query], timeout: 5)
        #expect(result.status == 0)
        let answers = LoginShellLocator.answers(result.stdout, names: ["true"], isExecutable: { _ in true })
        #expect(answers.claudeConfigDirectory == "~/Claude $profile; folder")
    }

    @Test func externalSettingsKeepSymlinksBackupsAndRefusalPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), directory = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("dotfiles.json"), settings = directory.appendingPathComponent("settings.json")
        let original = Data(#"{"userSetting":true}"#.utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: target)
        let driver = ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/bin/sh", runtime: .fixture, claudeConfig: ClaudeConfig(directory.path))
        try driver.install()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settings.path) == target.path)
        #expect(try Data(contentsOf: settings.appendingPathExtension("aiterm-backup")) == original)
        let merged = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any])
        #expect(merged["userSetting"] as? Bool == true)
        try Data("broken".utf8).write(to: target)
        #expect(throws: (any Error).self) { try driver.install() }
        #expect(driver.probe().explanation?.contains(settings.path) == true)
        #expect(try String(contentsOf: target, encoding: .utf8) == "broken")
        try FileManager.default.removeItem(at: target)
        #expect(throws: (any Error).self) { try driver.install() }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settings.path) == target.path)
    }
}

extension ClaudeConfigTests {
    /// A login shell that failed or ran out of time has said nothing about `CLAUDE_CONFIG_DIR`: the
    /// next reader asks again, and only an answer is kept for the launch.
    @Test func aFailedLoginShellIsNotKeptForTheLaunch() {
        let shells = Mutex(0)
        let locator = LoginShellLocator(names: ["true"], shell: { _ in
            shells.withLock { count in
                count += 1
                return count == 1 ? nil : "--aiterm-claude-config-dir--\n~/Claude Profile\n--aiterm-python-candidates--\n"
            }
        })
        let config = ClaudeConfig.loginShell(locator), home = ScratchHome.bare
        #expect(config.resolve() == .unavailable, "the shell failed: profile resolution fails closed")
        #expect(config.resolve() == .resolved("~/Claude Profile"))
        #expect(config.directory(home: home) == home.appendingPathComponent("Claude Profile"))
        #expect(config.globalJSON(home: home) == home.appendingPathComponent("Claude Profile/.claude.json"))
        #expect(shells.withLock { $0 } == 2, "an answer is kept")
    }
}
