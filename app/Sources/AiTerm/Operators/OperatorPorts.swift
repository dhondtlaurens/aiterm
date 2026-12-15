import Foundation
import AiTermCore

struct OperatorClock: Sendable {
    var now: @Sendable () -> Date = { Date() }
}

struct OperatorPorts {
    var home: URL
    var clientRuntime: @Sendable () -> HookClientRuntime? = { nil }
    /// Per-session adapter bundles prepared off `@MainActor` before launching workers.
    var sessionBundles: SessionBundleProvider = .none
    /// Bundled harness resources (e.g. Claude's status-line shim) forwarded into `OperatorLaunch.prepare`.
    var operatorResources: @Sendable () -> [AgentKind: String] = { [:] }
    /// Refreshes the integration notice after an Operator open activated its current client files.
    var clientConfigurationChanged: @MainActor () async -> Void = {}
    /// Per-harness runtime configuration, from the login shell.
    var harnessConfig = HarnessConfig()
    var git: any GitRunning
    var workerGuardExecutable: URL = Bundle.main.executableURL!
    var notifications: any OperatorNotifications
    /// The Oracle's runner.
    var oracle: OracleRunner = .unavailable
    /// What New Signal's Write buttons run Claude through (`QueryWriterRunner`).
    var queryWriter: HeadlessRun = .unavailable
    var clock = OperatorClock()
    /// Holds a window the Operator opens on its own until you pause (`PauseGate`); tests never wait.
    var pause: PauseGate = .never
    /// When the Mac's network comes back, which makes a failed signal read due again.
    var network: NetworkWatch = .none
    /// When the Mac completes a full wake from sleep, which clears transient backoff and reconciles promptly.
    var wake: SystemWakeWatch = .none
    var now: @Sendable () -> Date { clock.now }
    /// What every owner starts its work through, so that a test waits for all of it at once (`OperatorWork.settled`).
    let work = OperatorWork()
    /// How often the session reconciler looks at the real tabs.
    var reconcileInterval: Duration = .seconds(OperatorTiming.reconcileInterval)
    /// Short debounce on live worker turn-end edges so batched CLI transcript flushes (e.g. Claude Code JSONL)
    /// settle on disk before `refreshTurns()` reads them; tests override to `.zero`.
    var workerEdgeDelay: Duration = .milliseconds(350)
    /// The agents the login shell found, which a task may run: the app's `AgentIntegrations.availableAgents`.
    var installedAgents: @MainActor () -> Set<AgentKind> = { Set(AgentKind.allCases) }
    /// The version each agent CLI installed here reports (`AgentVersions`). Blocking: read through `BackgroundWork`.
    var installedVersions: @Sendable ([AgentKind]) -> [AgentKind: String] = { _ in [:] }
    /// The Operator's launch-only version check can retry an unavailable read. Nil uses the
    /// installed-version port (the isolated fixtures' reader); status and worker reads stay cached.
    var operatorVersion: (@Sendable () -> String?)?
    /// Per-agent retryable version check used when an Operator runs on a configured harness.
    var operatorVersionFor: (@Sendable (AgentKind) -> String?)?
    /// The Operator CLI's version read past the cache, which the launch check asks before it refuses a
    /// version below its requirement: behind a version manager's shim an upgrade leaves the file
    /// stamp the cache is keyed on as it was. Nil, as in the isolated fixtures, refuses on the first read.
    var freshOperatorVersion: (@Sendable () -> String?)?
    /// Per-agent uncached version refresh used when an Operator runs on a configured harness.
    var freshOperatorVersionFor: (@Sendable (AgentKind) -> String?)?
    /// Settings › Operator's current profile (`OperatorProfileStore.load`). Blocking: read
    /// through `BackgroundWork`.
    var profile: @Sendable () -> OperatorProfile = { OperatorProfileStore.load(operatorDefault: OperatorProfileStore.operatorDefault(models: [])) }
    /// The preferences Settings keeps: where each start saves its Agents rows as the last signal's
    /// (`OperatorProfileStore.lastAgents`), where New Signal reads them and Settings › Agents' defaults, and where the
    /// Oracle's settings are read again during a signal.
    var preferences: UserDefaults = .standard

    /// One reader supplies ordinary cached versions, the launch's retry of an unavailable read and
    /// its fresh read of a version too old, which then becomes the cached one.
    mutating func useVersionReader(_ reader: AgentVersions) {
        let operatorAgent = AgentKind.operatorAgent
        installedVersions = { reader.current($0) }
        operatorVersion = { reader.current([operatorAgent], retryUnavailable: true)[operatorAgent] }
        freshOperatorVersion = { reader.current([operatorAgent], refresh: true)[operatorAgent] }
        operatorVersionFor = { agent in reader.current([agent], retryUnavailable: true)[agent] }
        freshOperatorVersionFor = { agent in reader.current([agent], refresh: true)[agent] }
    }

    /// The app's ports: its home, git and Jira, and what Settings › Agents (`agents`) and the app's `preferences` keep.
    @MainActor static func live(home: URL, git: any GitRunning, jiraSettings: @escaping @Sendable () -> JiraConfig?,
                                harnessConfig: HarnessConfig = HarnessConfig(), agents: AgentIntegrations,
                                preferences: UserDefaults, sessionBundles: SessionBundleProvider = .none) -> OperatorPorts {
        var ports = OperatorPorts(home: home, harnessConfig: harnessConfig, git: git, notifications: LiveOperatorNotifications(),
                                  oracle: .live)
        let runtime = agents.clientRuntime
        ports.clientRuntime = { runtime.resolve() }
        ports.sessionBundles = sessionBundles
        let statusLineResources = agents.operatorStatusLineResources
        ports.operatorResources = { statusLineResources }
        ports.clientConfigurationChanged = { [weak agents] in await agents?.refreshUpgradeNotice() }
        ports.queryWriter = .live
        ports.network = .live
        ports.wake = .live
        ports.pause = .live
        ports.useVersionReader(.shared)
        ports.installedAgents = { [weak agents] in agents?.availableAgents ?? [] }
        // Read the Operator's current model, Oracle and standing instructions from its preferences.
        ports.profile = agents.operatorProfile
        ports.preferences = preferences
        return ports
    }
}
