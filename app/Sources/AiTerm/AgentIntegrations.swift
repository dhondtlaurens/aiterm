import Foundation
import Synchronization
import AiTermCore

/// The agent CLIs and AiTerm's hooks into them, as this machine has them: which CLIs the login
/// shell finds, whether Claude Code still runs AiTerm's usage shim, and the Settings model that
/// installs and repairs both.
@MainActor
@Observable
final class AgentIntegrations {
    /// which agent CLIs are actually on the login shell's `PATH`. Probed once at launch,
    /// and joined by any CLI Settings installs; until the probe answers, every agent is assumed
    /// present so the sheet is never wrongly blocked. Written only by `probe()` and Settings'
    /// installs, and by tests that need an agent missing; the creation sheets read it live.
    var availableAgents: Set<AgentKind> = Set(AgentKind.allCases) {
        didSet { profileAvailability.set(availableAgents) }
    }
    private let profileAvailability = ProfileAgentAvailability()
    /// Whether AiTerm's shim is still Claude Code's `statusLine` command. Re-read at every launch
    /// and after every hook repair, never cached in UserDefaults: the shim is the whole Claude
    /// usage feed and anything that edits `~/.claude/settings.json` can take it back out, so the
    /// footer has to be able to say "not installed" instead of promising data that is not coming.
    private(set) var claudeStatusLineInstalled = true
    /// The same of Antigravity's: whether AiTerm's shim is still its `statusLine` command, the whole of its usage feed.
    private(set) var agyStatusLineInstalled = true
    /// Reads of Claude's settings start in order but finish on a pool, so a slow earlier read can
    /// land after a later one: only a read newer than the last one applied may assign.
    @ObservationIgnored private var statusLineReadsStarted = 0
    @ObservationIgnored private var statusLineReadsApplied = 0
    let nativeSkills: NativeSkills
    /// Every agent's model list, kept until its files change: what the creation sheets offer and
    /// what Settings' cards show, read through one catalogue so the two agree, and so a sheet opened
    /// again does not read `~/.claude.json` or launch PI again.
    let catalogue: ModelCatalogue
    let claudeConfig: ClaudeConfig
    let clientRuntime: HookClientRuntimeProvider
    private let upgradeNotice: @MainActor ([AgentKind], Bool) -> Void
    private(set) var claudeConfigPath: String?

    /// Settings › Operator's profile as these defaults keep it, read by the Operator for its next
    /// session, off the main actor.
    var operatorProfile: @Sendable () -> OperatorProfile {
        // UserDefaults is thread-safe, though not marked Sendable.
        nonisolated(unsafe) let defaults = defaults
        let catalogue = catalogue, availability = profileAvailability
        return {
            OperatorProfileStore.load(defaults, claudeDefault: OperatorProfileStore.claudeDefault(
                models: (try? catalogue.models(for: .claude)) ?? [], defaults: defaults), installed: availability.get())
        }
    }

    /// Settings › Operator's staged edits, over these defaults and this catalogue: a new one for each
    /// opening of Settings, so Cancel drops it.
    func operatorSettings() -> OperatorSettingsModel {
        let home = harnessHome, claudeConfig = self.claudeConfig, skills = nativeSkills
        return .live(defaults: defaults, catalogue: catalogue, installed: { [weak self] in self?.availableAgents ?? [] },
                     skills: { skills.discover(agent: $0, projectPath: nil, home: home, claudeConfig: claudeConfig) })
    }

    /// The model and reasoning an agent's card gives it: its default in Settings › Agents, else the
    /// model last picked for that agent (`remembered`, the workspace's), else empty, the agent's own
    /// default (`Harness.readOnlyHeadless`). What the Operator's tasks launch with when it names none.
    /// Read when each task starts, off the main actor.
    nonisolated static func taskModel(_ agent: AgentKind, remembered: [AgentKind: String],
                                       defaults: UserDefaults = .standard) -> (model: String, reasoning: String?) {
        ModelSettings.load(for: agent, defaults: defaults).map { ($0.model, $0.reasoning) } ?? (remembered[agent] ?? "", nil)
    }
    private let defaults: UserDefaults

    /// The model each agent last ran with, from the workspace. Read live by the Settings model,
    /// which outlives any one sheet.
    private let rememberedModels: @MainActor () -> [AgentKind: String]
    private let harnessHome: URL
    private let bundledResourcesURL: URL?
    /// Claude Code's status-line shim in the bundle, looked up once: the footer's probe asks whether
    /// Claude Code still runs it.
    private let claudeShim: String?
    /// Antigravity's status-line shim in the bundle, looked up once for the same probe.
    private let agyShim: String?
    /// What the drivers install from the bundle, for the Settings service: looked up when Settings
    /// first asks, not at launch, which need not wait on reading the PI extension.
    @ObservationIgnored private lazy var resources = HarnessResources.bundled(resourceURL: bundledResourcesURL)
    /// Which agent CLIs the login shell finds, nil when it could not tell.
    private let locateAgents: @Sendable () -> Set<AgentKind>?
    /// Whether Claude Code's settings in a home run a shim at a path: `ClaudeSettings`' answer, which
    /// a test that orders two reads replaces.
    private let statusLineIsInstalled: @Sendable (_ home: URL, _ shimPath: String, _ config: ClaudeConfig) -> Bool
    @ObservationIgnored private var retainedHarnessSettings: HarnessSettingsModel?

    init(harnessHome: URL, bundledResourcesURL: URL?, locateAgents: @escaping @Sendable () -> Set<AgentKind>?,
         rememberedModels: @escaping @MainActor () -> [AgentKind: String],
         statusLineIsInstalled: (@Sendable (_ home: URL, _ shimPath: String) -> Bool)? = nil,
         defaults: UserDefaults = .standard, claudeConfig: ClaudeConfig = ClaudeConfig(), nativeSkills: NativeSkills = .filesystem,
         clientRuntime: HookClientRuntimeProvider? = nil, upgradeNotice: @escaping @MainActor ([AgentKind], Bool) -> Void = { _, _ in }) {
        self.clientRuntime = clientRuntime ?? HookClientRuntimeProvider(resources: bundledResourcesURL)
        self.upgradeNotice = upgradeNotice
        self.nativeSkills = nativeSkills
        self.defaults = defaults
        self.claudeConfig = claudeConfig
        self.harnessHome = harnessHome
        self.bundledResourcesURL = bundledResourcesURL
        let shims = HarnessResources.bundled(resourceURL: bundledResourcesURL, for: [.claude, .agy])
        claudeShim = shims[.claude]
        agyShim = shims[.agy]
        catalogue = ModelCatalogue(home: harnessHome, runner: .live, claudeConfig: claudeConfig)
        self.locateAgents = locateAgents
        self.rememberedModels = rememberedModels
        self.statusLineIsInstalled = { home, shim, config in
            statusLineIsInstalled?(home, shim) ?? ClaudeSettings.statusLineIsInstalled(home: home, shimPath: shim, claudeConfig: config)
        }
    }

    /// Over a scratch store (``ScratchDefaults``) and no login shell, every agent assumed present: for
    /// a Settings sheet or a test that never probes.
    static func inert(claudeConfigPath: String? = nil) -> AgentIntegrations {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("AiTerm.inert-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let agents = AgentIntegrations(harnessHome: scratch.appendingPathComponent("home"),
                                 bundledResourcesURL: nil, locateAgents: { nil }, rememberedModels: { [:] },
                                 defaults: ScratchDefaults.make())
        agents.claudeConfigPath = claudeConfigPath
        return agents
    }

    /// Claude Code's status-line shim in the bundle, if it is there and can be run. Bundle lookups
    /// are optional because `swift run`, damaged copies and translocated apps do not necessarily
    /// contain installable resources. Settings reports that state instead of persisting a path
    /// that cannot work after launch.
    var shimURL: URL? { claudeShim.map(URL.init(fileURLWithPath:)) }

    /// The launch probes, together: the CLI lookup is a login shell costing the better part of a
    /// second, and the status line is a read of Claude's settings that need not wait for it.
    func probe() async {
        let locate = locateAgents
        async let agents = BackgroundWork.run { locate() }
        async let statusLine: Void = probeStatusLine()
        let (installed, _) = await (agents, statusLine)
        guard !Task.isCancelled else { return }
        // Unknown when the login shell failed: every agent stays offered rather than none.
        if let installed { availableAgents = installed }
        await refreshUpgradeNotice()
    }

    /// Reads the status line without publishing a network receiver or changing agent configuration.
    func probeStatusLine() async { await readStatusLine() }

    /// Re-reads whether the shim is still Claude Code's status line, after a Claude install, so the
    /// footer stays honest when another tool edits Claude's settings. Internal, not private, for
    /// `theStatusLineProbeReadsTheHarnessHome`.
    func refreshStatusLineState() async { await readStatusLine() }

    /// Off the main actor, both: `settings.json` is the user's file, of any size, and parsing it
    /// must not hold up the app.
    private func readStatusLine() async {
        let shim = claudeShim, agyShim = agyShim, home = harnessHome, isInstalled = statusLineIsInstalled, config = claudeConfig
        statusLineReadsStarted += 1
        let read = statusLineReadsStarted
        let (installed, agyInstalled, directory) = await BackgroundWork.run {
            let directory = config.directory(home: home)
            // The harness home this was given, never the default: in a test that is a temporary
            // directory, and the developer's own `~/.claude` says nothing about it.
            return (shim.map { isInstalled(home, $0, config) } ?? false,
                    agyShim.map { AgyStatusLine.isInstalled(home: home, shimPath: $0) } ?? false, directory.path)
        }
        guard !Task.isCancelled, read > statusLineReadsApplied else { return }
        statusLineReadsApplied = read
        claudeStatusLineInstalled = installed
        agyStatusLineInstalled = agyInstalled
        claudeConfigPath = directory
    }

    static let upgradeIssueTitle = "Agent integrations need an update."
    static func upgradeIssue(_ agents: [AgentKind], operatorNeedsReload: Bool = false) -> OperationIssue? {
        var actions: [String] = []
        if !agents.isEmpty {
            actions.append(agents.map(\.displayName).joined(separator: ", ")
                + ": choose Repair in Settings › Agents, then reload or restart those agent sessions.")
        }
        if operatorNeedsReload { actions.append("Operator: close and reopen its chat window once to activate its private helper connection.") }
        guard !actions.isEmpty else { return nil }
        return OperationIssue(title: upgradeIssueTitle, reason: actions.joined(separator: " ") + " Existing work is kept.")
    }

    func refreshUpgradeNotice() async {
        let runtime = clientRuntime, home = harnessHome, resources = self.resources, config = claudeConfig, installed = availableAgents
        let (outdated, operatorNeedsReload) = await BackgroundWork.run { () -> ([AgentKind], Bool) in
            let operatorNeedsReload = OperatorLaunch.needsClientReload(home: home)
            guard resources.installationAllowed, let client = runtime.resolve() else { return ([], operatorNeedsReload) }
            let outdated = resources.requiringRepair(home: home, runtime: client, claudeConfig: config).filter(installed.contains)
            return (outdated, operatorNeedsReload)
        }
        guard !Task.isCancelled else { return }
        upgradeNotice(outdated, operatorNeedsReload)
    }

    /// Retained across Settings presentations, and its service with it, so the last-known-good PI
    /// catalogue survives a transient discovery failure and SwiftUI recomposing the sheet root does
    /// not probe again. The remembered models are read live for the same reason: it outlives a sheet.
    ///
    /// `service` stands in for the real one in a test that must not launch a login shell. It is used
    /// by the call that builds the model, the first; a later one is handed the model already built,
    /// with the service it was built with, so passing one then is a mistake.
    func harnessSettingsModel(service: (any HarnessServicing)? = nil) -> HarnessSettingsModel {
        if let retainedHarnessSettings {
            assert(service == nil, "the Settings model is already built, with the service it was given first")
            return retainedHarnessSettings
        }
        let service = service ?? HarnessService(
            home: harnessHome, resolveClientRuntime: { [clientRuntime] in clientRuntime.resolve() },
            catalogue: catalogue, resources: resources, claudeConfig: claudeConfig)
        let settings = HarnessSettingsModel(
            service: service, rememberedModels: { [weak self] in self?.rememberedModels() ?? [:] },
            // The defaults the rest of the agents' settings are kept in: a test's scratch ones, never this Mac's.
            defaults: defaults,
            integrationChanged: { [weak self] agent in
                Task {
                    if agent == .claude || agent == .agy { await self?.refreshStatusLineState() }
                    await self?.refreshUpgradeNotice()
                }
            },
            cliInstalled: { [weak self] agent in self?.availableAgents.insert(agent) })
        retainedHarnessSettings = settings
        return settings
    }
}

/// A background profile read sees the latest CLI probe, including after the port was created.
private final class ProfileAgentAvailability: Sendable {
    private let agents = Mutex(Set(AgentKind.allCases))
    func set(_ installed: Set<AgentKind>) { agents.withLock { $0 = installed } }
    func get() -> Set<AgentKind> { agents.withLock { $0 } }
}
