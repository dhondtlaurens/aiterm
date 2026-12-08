import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport
@testable import AiTerm

/// What AgentIntegrations hears from, and tells, the workspace it serves.
@MainActor
struct AgentIntegrationsTests {
    @Test func aLegacyOperatorIsNamedUntilItsClientFilesAreRegenerated() async throws {
        let home = try ScratchFolder.make("operator-upgrade-notice-")
        defer { try? FileManager.default.removeItem(at: home) }
        let resource = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provider = HookClientRuntimeProvider(resources: resource, findPython: { HookClientRuntime.fixture.python })
        var notices: [OperationIssue?] = []
        let agents = AgentIntegrations(harnessHome: home, bundledResourcesURL: resource, locateAgents: { [] },
                                       rememberedModels: { [:] }, defaults: ScratchDefaults.make(), clientRuntime: provider,
                                       upgradeNotice: { names, needsOperator in notices.append(AgentIntegrations.upgradeIssue(names, operatorNeedsReload: needsOperator)) })
        let session = OperatorSession(createdAt: Date())
        let prepared = try await BackgroundWork.run {
            try OperatorLaunch.prepare(session: session, profile: OperatorProfile(model: "sonnet", reasoning: "high", instructions: ""),
                                       runtime: .fixture, home: home)
        }
        try Data("synthetic legacy client".utf8).write(to: prepared.folder.appendingPathComponent("mcp.json"))
        await agents.refreshUpgradeNotice()
        let issue = try #require(notices.last ?? nil)
        #expect(issue.reason?.contains("Operator: close and reopen") == true)
        #expect(issue.reason?.contains("Repair in Settings") == false)
        _ = try await BackgroundWork.run {
            try OperatorLaunch.prepare(session: session, profile: OperatorProfile(model: "sonnet", reasoning: "high", instructions: ""),
                                       runtime: .fixture, home: home)
        }
        await agents.refreshUpgradeNotice()
        #expect(notices.last == .some(nil))
    }

    @Test func aRemovedCLIDoesNotGetARepairPromptForItsLeftoverConfiguration() async throws {
        let home = try ScratchFolder.make("removed-cli-upgrade-")
        defer { try? FileManager.default.removeItem(at: home) }
        let resource = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provider = HookClientRuntimeProvider(resources: resource, findPython: { HookClientRuntime.fixture.python })
        let file = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[mcp_servers.aiterm_hooks]\nurl = \"http://127.0.0.1:12345/mcp\"\n".utf8).write(to: file)
        var notices: [[AgentKind]] = []
        let agents = AgentIntegrations(harnessHome: home, bundledResourcesURL: resource, locateAgents: { [.claude] },
                                       rememberedModels: { [:] }, defaults: ScratchDefaults.make(), clientRuntime: provider,
                                       upgradeNotice: { names, _ in notices.append(names) })
        agents.availableAgents = [.claude]
        await agents.refreshUpgradeNotice()
        #expect(notices.last == [])
    }

    @Test func launchReportsOwnedLegacyHooksAndClearsAfterRepair() async throws {
        let home = try ScratchFolder.make("upgrade-notice-")
        defer { try? FileManager.default.removeItem(at: home) }
        let resource = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provider = HookClientRuntimeProvider(resources: resource, findPython: { HookClientRuntime.fixture.python })
        var notices: [[AgentKind]] = []
        let agents = AgentIntegrations(harnessHome: home, bundledResourcesURL: resource, locateAgents: { [.claude] },
                                       rememberedModels: { [:] }, defaults: ScratchDefaults.make(),
                                       clientRuntime: provider, upgradeNotice: { names, _ in notices.append(names) })
        await agents.refreshUpgradeNotice()
        #expect(notices.last == [])
        let settings = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"hooks":{"Stop":[{"hooks":[{"_aiterm":true,"type":"http","url":"http://127.0.0.1:12345/hook/claude"}]}]}}"#.utf8)
            .write(to: settings)
        await agents.refreshUpgradeNotice()
        #expect(notices.last == [.claude])
        let shim = resource.appendingPathComponent("hooks/claude-statusline-shim.sh").path
        try ClaudeDriver(home: home, endpoint: HookEndpoint(home: home), shimPath: shim, runtime: .fixture).install()
        await agents.refreshUpgradeNotice()
        #expect(notices.last == [])
        #expect(AgentIntegrations.upgradeIssue([.claude])?.reason?.contains("Repair in Settings") == true)
        #expect(AgentIntegrations.upgradeIssue([]) == nil)
    }

    private func controller() throws -> (AppController, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = AppController(store: StateStore(url: root.appendingPathComponent("state.json")), preferences: .scratch(),
                                       harnessHome: root.appendingPathComponent("home"), bundledResourcesURL: nil)
        try controller.workspace.load()
        return (controller, root)
    }

    /// The test process hook reports any CLI launched synchronously by an unmarked test.
    @Test func aScratchControllersNativeSkillReadsStayOnDisk() throws {
        let (controller, root) = try controller()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let manifest = home.appendingPathComponent(".agents/skills/example/SKILL.md")
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "Example".write(to: manifest, atomically: true, encoding: .utf8)
        let skills = controller.agents.nativeSkills
        #expect(skills.discover(agent: .agy, projectPath: nil, home: home).isEmpty)
        #expect(skills.discover(agent: .pi, projectPath: root.path, home: home).map(\.name) == ["skill:example"])
    }

    /// A CLI installed from Settings is offered by the New Task sheet already open, without a
    /// relaunch: the sheet's model reads the CLIs live, and what draws them redraws.
    @Test func anOpenCreationSheetOffersACLISettingsInstalled() throws {
        let (controller, root) = try controller()
        defer { try? FileManager.default.removeItem(at: root) }
        controller.agents.availableAgents = [.claude]
        let project = Project.make(name: "Repo", path: "/repo", addedAt: Date())
        let model = controller.sheets.makeCreationModel(
            project: project, draft: TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil),
            catalogue: [], jira: nil)
        #expect(model.availableAgents == [.claude])

        #expect(invalidates({ _ = model.availableAgents }, by: { controller.agents.harnessSettingsModel().cliInstalled(.pi) }))
        #expect(model.availableAgents == [.claude, .pi])
    }

    /// Settings' model pickers fall back on the model each agent last ran with, read from the
    /// workspace as it is when asked — tasks created while Settings is retained change the answer.
    @Test func theSettingsModelReadsTheWorkspacesRememberedModels() throws {
        let (controller, root) = try controller()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = controller.agents.harnessSettingsModel()
        #expect(settings.rememberedModels().isEmpty)

        controller.workspace.mutate { $0.lastModelByAgent[.codex] = "gpt-5.6" }
        #expect(settings.rememberedModels() == [.codex: "gpt-5.6"])
    }

    /// Launch probes do not restore the retired TCP discovery record.
    @Test func theLaunchProbeDoesNotPublishANetworkReceiver() async throws {
        let (controller, root) = try controller()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        #expect(!FileManager.default.fileExists(atPath: AiTermPaths.supportDirectory(home: home).appendingPathComponent("hook-port").path))

        await controller.agents.probeStatusLine()

        #expect(!FileManager.default.fileExists(atPath: AiTermPaths.supportDirectory(home: home).appendingPathComponent("hook-port").path))
    }

    /// Settings' Install of Claude's driver reaches the footer: the model tells the integrations, which
    /// re-read Claude's settings, and the Claude row stops saying "Usage disconnected".
    @Test func aClaudeInstallFromSettingsFlipsTheFootersUsageRow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), resources = root.appendingPathComponent("resources")
        let shim = resources.appendingPathComponent("hooks/claude-statusline-shim.sh")
        try FileManager.default.createDirectory(at: shim.deletingLastPathComponent(), withIntermediateDirectories: true)
        for name in ["claude-statusline-shim.sh", "hook-transport.sh"] {
            try FileManager.default.copyItem(at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent().appendingPathComponent(name),
                                             to: shim.deletingLastPathComponent().appendingPathComponent(name))
        }
        let controller = AppController(store: StateStore(url: root.appendingPathComponent("state.json")), preferences: .scratch(),
                                       harnessHome: home, bundledResourcesURL: resources)
        func claudeNote() -> String? {
            SidebarModel.usageVendorRows(UsageSnapshot.empty, now: Date(), calendar: .current,
                                         statusLineInstalled: controller.agents.statusLineInstalled)
                .first { $0.vendor == .claude }?.note
        }
        await controller.agents.refreshStatusLineState()
        #expect(claudeNote() == "Usage disconnected")

        // What the driver's Install does to the file the footer reads.
        let settings = home.appendingPathComponent(".claude/settings.json")
        let model = controller.agents.harnessSettingsModel(service: InstallingService {
            try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"statusLine":{"type":"command","command":"\#(shim.path)"}}"#.utf8).write(to: settings)
        })
        await model.install(.claude)

        await eventually(describing: "the footer to stop saying the status line is gone") { claudeNote() == "No usage data yet" }
    }

    /// Antigravity's usage reaches AiTerm only through its status line, as Claude's does: the probe reads whether its
    /// settings still run AiTerm's shim, and the footer's Antigravity row says "Usage disconnected" when they do not.
    @Test func theProbeReadsWhetherAntigravityRunsTheShim() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), resources = root.appendingPathComponent("resources")
        let shim = resources.appendingPathComponent("hooks/agy-statusline-shim.sh")
        try FileManager.default.createDirectory(at: shim.deletingLastPathComponent(), withIntermediateDirectories: true)
        for name in ["agy-statusline-shim.sh", "hook-transport.sh"] {
            try FileManager.default.copyItem(at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent().appendingPathComponent(name),
                                             to: shim.deletingLastPathComponent().appendingPathComponent(name))
        }
        let controller = AppController(store: StateStore(url: root.appendingPathComponent("state.json")), preferences: .scratch(),
                                       harnessHome: home, bundledResourcesURL: resources)
        func agyNote() -> String? {
            SidebarModel.usageVendorRows(UsageSnapshot.empty, now: Date(), calendar: .current,
                                         statusLineInstalled: controller.agents.statusLineInstalled)
                .first { $0.vendor == .agy }?.note
        }
        await controller.agents.refreshStatusLineState()
        #expect(agyNote() == "Usage disconnected")

        let settings = home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"statusLine":{"type":"command","command":"\#(shim.path)"}}"#.utf8).write(to: settings)
        await controller.agents.refreshStatusLineState()
        #expect(agyNote() == "No usage data yet")
    }
}

extension AgentIntegrationsTests {
    /// Reads of Claude's settings start in order but finish on a pool: one that lands after a
    /// newer one does not take back what the newer one found. Here the first read is held until
    /// the second has been applied, then answers the opposite.
    @Test func aStatusLineReadThatLandsLateDoesNotOverwriteANewerOne() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("resources")
        let shim = resources.appendingPathComponent("hooks/claude-statusline-shim.sh")
        try FileManager.default.createDirectory(at: shim.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        let reads = HeldFirstRead()
        let agents = AgentIntegrations(harnessHome: root.appendingPathComponent("home"), bundledResourcesURL: resources,
                                       locateAgents: { nil }, rememberedModels: { [:] },
                                       statusLineIsInstalled: { _, _ in reads.answer() })

        let late = Task { await agents.refreshStatusLineState() }
        await eventually(describing: "the first read to be held") { reads.firstIsHeld }
        await agents.refreshStatusLineState()
        #expect(agents.statusLineInstalled[.claude] == false)
        reads.release()
        await late.value

        #expect(agents.statusLineInstalled[.claude] == false, "the earlier read's answer landed last and was not applied")
    }
}

/// Answers `true` to the first read once `release` is called, and `false` at once to every other.
private final class HeldFirstRead: Sendable {
    private let state = Mutex((reads: 0, held: false, released: false))
    var firstIsHeld: Bool { state.withLock { $0.held } }
    func release() { state.withLock { $0.released = true } }

    func answer() -> Bool {
        let first = state.withLock { state in
            state.reads += 1
            if state.reads == 1 { state.held = true }
            return state.reads == 1
        }
        guard first else { return false }
        while !state.withLock({ $0.released }) { Thread.sleep(forTimeInterval: 0.005) }
        return true
    }
}

/// A Settings service whose Install runs `install` and answers with a current, ready card.
private struct InstallingService: HarnessServicing {
    let install: @Sendable () throws -> Void

    private func ready(_ agent: AgentKind) -> HarnessSnapshot {
        .reduce(agent: agent, cliAvailable: true, integrationState: .current,
                models: [AgentModel(id: "m", label: "M", detail: nil, efforts: [], defaultEffort: nil)])
    }

    func probe(_ agent: AgentKind) async -> HarnessSnapshot { ready(agent) }
    func install(_ agent: AgentKind) async throws -> HarnessSnapshot { try install(); return ready(agent) }
    func test(_ snapshot: HarnessSnapshot) async -> HarnessSnapshot { snapshot }
}

extension AgentIntegrationsTests {
    @Test func aProfilePortSeesAgentsDiscoveredAfterItWasCreated() async throws {
        let (controller, root) = try controller()
        defer { try? FileManager.default.removeItem(at: root) }
        let read = controller.agents.operatorProfile
        controller.agents.availableAgents = [.claude]
        let missing = await BackgroundWork.run { read() }
        #expect(!missing.oracle.isOn)
        controller.agents.availableAgents = [.claude, .codex]
        let installed = await BackgroundWork.run { read() }
        #expect(installed.oracle.isOn)
    }
}

extension AgentIntegrationsTests {
    @Test func movedSettingsDriveTheUsageProbeAndDisplayedFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home"), resources = root.appendingPathComponent("resources")
        let hooks = resources.appendingPathComponent("hooks")
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        let shim = hooks.appendingPathComponent("claude-statusline-shim.sh")
        for name in ["claude-statusline-shim.sh", "hook-transport.sh"] {
            try FileManager.default.copyItem(at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent().appendingPathComponent(name),
                                             to: hooks.appendingPathComponent(name))
        }
        let directory = root.appendingPathComponent("Claude Profile")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["type": "command", "command": shim.path]])
        try data.write(to: directory.appendingPathComponent("settings.json"))
        let agents = AgentIntegrations(harnessHome: home, bundledResourcesURL: resources,
                                       locateAgents: { nil }, rememberedModels: { [:] }, defaults: InterfacePreferences.scratch().defaults,
                                       config: HarnessConfig(claude: ClaudeConfig(directory.path)))
        await agents.refreshStatusLineState()
        #expect(agents.statusLineInstalled[.claude] == true)
        #expect(agents.configPaths[.claude] == directory.path)
    }
}

extension AgentIntegrationsTests {
    /// Settings › Operator's `/` lists Claude's skills from the configured folder in the harness home.
    @Test func operatorSettingsListClaudesSkillsFromTheConfiguredFolder() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        for (folder, name) in [(".claude", "wrong-folder"), ("profile", "moved")] {
            let skill = home.appendingPathComponent("\(folder)/skills/\(name)/SKILL.md")
            try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: A skill\n---\nBody\n".write(to: skill, atomically: true, encoding: .utf8)
        }
        let agents = AgentIntegrations(harnessHome: home, bundledResourcesURL: nil, locateAgents: { nil }, rememberedModels: { [:] },
                                       defaults: InterfacePreferences.scratch().defaults, config: HarnessConfig(claude: ClaudeConfig("~/profile")))
        let settings = agents.operatorSettings()
        await settings.load()
        let names = settings.completions.all.map(\.name)
        #expect(names.contains("moved") && !names.contains("wrong-folder"))
    }

    /// What an agent's card gives it, which the Operator's tasks launch with: its card's default in
    /// Settings › Agents, else the model last picked for that agent, else empty — the agent's own.
    @Test func anAgentRunsWithItsCardsDefaultElseTheModelLastPickedElseItsOwn() {
        let defaults = ScratchDefaults.make()
        let none = AgentIntegrations.taskModel(.claude, remembered: [:], defaults: defaults)
        #expect(none.model == "" && none.reasoning == nil)
        let remembered = AgentIntegrations.taskModel(.codex, remembered: [.codex: "gpt-5", .claude: "opus"], defaults: defaults)
        #expect(remembered.model == "gpt-5" && remembered.reasoning == nil)
        ModelSettings.save(ModelPreference(model: "sonnet", reasoning: "high"), for: .claude, defaults: defaults)
        let card = AgentIntegrations.taskModel(.claude, remembered: [.claude: "opus"], defaults: defaults)
        #expect(card.model == "sonnet" && card.reasoning == "high")
        let pi = AgentIntegrations.taskModel(.pi, remembered: [.pi: "openai-codex/gpt-5.6-sol", .claude: "opus"], defaults: defaults)
        #expect(pi.model == "openai-codex/gpt-5.6-sol" && pi.reasoning == nil, "PI's own, never Claude's")
    }

    /// With a complete runnable app bundle, per-session status-line shims keep the usage footer
    /// connected even when no global driver is installed; an unavailable bundle still warns.
    @Test func aCompleteBundleReportsStatusLineConnectedWithoutGlobalInstall() async throws {
        let home = try ScratchFolder.make("statusline-bundle-ready-")
        defer { try? FileManager.default.removeItem(at: home) }
        let resource = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let runtime = HookClientRuntimeProvider(resources: resource, findPython: { HookClientRuntime.fixture.python })
        let complete = AgentIntegrations(harnessHome: home, bundledResourcesURL: resource, locateAgents: { nil },
                                         rememberedModels: { [:] }, defaults: ScratchDefaults.make(), clientRuntime: runtime)
        await complete.refreshStatusLineState()
        #expect(complete.statusLineInstalled[.claude] == true)
        #expect(complete.statusLineInstalled[.agy] == true)
        let rows = SidebarModel.usageVendorRows(UsageSnapshot.empty, now: Date(), calendar: .current,
                                                statusLineInstalled: complete.statusLineInstalled)
        #expect(rows.first { $0.vendor == .claude }?.note == "No usage data yet")
        #expect(rows.first { $0.vendor == .agy }?.note == "No usage data yet")

        let unavailable = AgentIntegrations(harnessHome: home, bundledResourcesURL: nil, locateAgents: { nil },
                                            rememberedModels: { [:] }, defaults: ScratchDefaults.make())
        await unavailable.refreshStatusLineState()
        #expect(unavailable.statusLineInstalled[.claude] == false)
        #expect(unavailable.statusLineInstalled[.agy] == false)
    }
}
