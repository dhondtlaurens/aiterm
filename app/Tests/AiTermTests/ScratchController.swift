import Foundation
import Testing
import Synchronization
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

extension WorkspaceStore {
    /// A workspace that is never saved — never loaded, so nothing writes its file — holding `state`,
    /// for an owner a test builds without a controller.
    static func holding(_ state: AppState) -> WorkspaceStore {
        let workspace = WorkspaceStore(file: StateStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("aiterm-test-unsaved-\(UUID().uuidString).json")))
        workspace.mutate { $0 = state }
        return workspace
    }
}

extension AppController {
    /// What the workspace file holds once the changes made so far are saved: the save they are
    /// waiting on is made now, as quitting makes it, rather than a moment later.
    func savedWorkspace() throws -> AppState {
        #expect(workspace.flush(), "the workspace saves")
        return try workspace.file.load()
    }

    /// Locks the workspace as a failed save does: a directory stands where the backup goes, so
    /// the next save fails, and a change is saved into it — the sidebar's frame, which no test of
    /// a locked workspace reads.
    func breakSaving() throws {
        // A save still waiting is made first, so none can write the backup between its removal and the directory.
        workspace.flush()
        let backup = workspace.file.backupURL
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        workspace.mutate { $0.sidebarFrame = CGRect(x: 0, y: 0, width: 1, height: 1) }
        #expect(!workspace.flush(), "saving fails")
        #expect(!canChangeWorkspace)
    }

    /// The controller a test builds: the bare home, no bundle — so there is no helper to find
    /// Python for — no login shell to find the agent CLIs, a workspace file nothing else uses, no
    /// Keychain read for Settings, no iTerm2 started — when a row is chosen while it is away, or at
    /// launch, which finds it running — and Backpack Mode over the inert ports with its password in
    /// memory — no `sudo`, no Wi-Fi scan, no System Settings — and no load read off this Mac. A test
    /// that needs a different one of them names it. A peek waits no time: a test awaits the one it
    /// starts.
    ///
    /// Questions go to a ``ScriptedPrompter`` that answers none, so one a test did not expect fails
    /// it ("Unexpected prompt") rather than opening a modal `NSAlert` that blocks the run. A test
    /// that expects one passes its own. The lookups come last, after `scan` and `operatorPorts`. Every port
    /// lands in one `AppPorts` and every wait in one `AppTimings`, the designated initializer's two groups.
    convenience init(store: StateStore? = nil, preferences: InterfacePreferences,
                     harnessHome: URL = ScratchHome.bare, harnessConfig: HarnessConfig = HarnessConfig(),
                     bundledResourcesURL: URL? = nil,
                     prompter: Prompter = ScriptedPrompter(),
                     setBadge: @escaping @MainActor (String?) -> Void = { _ in },
                     activateIterm: @escaping @MainActor () -> Void = {}, launchIterm: @escaping @MainActor () -> Void = {},
                     itermRunning: @escaping @MainActor () -> Bool = { true },
                     backpackPorts: BackpackPorts = .inert,
                     backpackSecrets: any SecretStore = MemorySecretStore(),
                     openLocationSettings: @escaping @MainActor () -> Void = {},
                     machineSensor: any MachineSensor = InertMachineSensor(),
                     resetsReaders: [AgentKind: any UsageResetsReader] = [:], usageCache: UsageCache = .none, historyFolder: URL? = nil,
                     ssh: SSHTunnelPorts = .inert,
                     peekDelay: Duration = .zero,
                     checkoutPollInterval: Duration = .seconds(2), toastLifetime: Duration = .seconds(10),
                     connectionGrace: Duration = .seconds(10),
                     git: any GitRunning = GitRunner.hermetic(),
                     scan: @escaping CheckoutMonitor.Scanner = {
                         WorkspaceScan.run(cwds: $0, projects: $1, tasks: $2, branches: $3, remotes: $4, diffs: $5)
                     },
                     operatorPorts: OperatorPorts? = nil,
                     sessionBundles: SessionBundleProvider? = nil,
                     locateAgents: @escaping @Sendable () -> Set<AgentKind>? = { nil },
                     findPython: @escaping @Sendable () -> URL? = { nil },
                     jiraSettings: @escaping @Sendable () -> JiraConfig? = { nil },
                     gitLabSettings: @escaping @Sendable () -> GitLabConfig? = { nil },
                     gitHubSettings: @escaping @Sendable () -> GitHubConfig? = { nil },
                     integrationSettings: (@Sendable () -> IntegrationSettingsState)? = nil) {
        let scratch = ScratchFolder.path("aiterm-test-state-", suffix: ".json")
        let ports = AppPorts(store: store ?? StateStore(url: scratch), harnessHome: harnessHome, harnessConfig: harnessConfig,
                             bundledResourcesURL: bundledResourcesURL, locateAgents: locateAgents, findPython: findPython,
                             jiraSettings: jiraSettings, gitLabSettings: gitLabSettings, gitHubSettings: gitHubSettings,
                             integrationSettings: integrationSettings ?? {
                                 IntegrationSettingsState(jira: .init(config: jiraSettings()), gitLab: .init(config: gitLabSettings()))
                             },
                             prompter: prompter, setBadge: setBadge, activateIterm: activateIterm, launchIterm: launchIterm,
                             itermRunning: itermRunning, backpackPorts: backpackPorts,
                             backpackSecrets: backpackSecrets, openLocationSettings: openLocationSettings, machineSensor: machineSensor,
                             resetsReaders: resetsReaders, usageCache: usageCache, historyFolder: historyFolder, ssh: ssh,
                             git: git, scan: scan, operatorPorts: operatorPorts ?? .scratch(),
                             sessionBundles: sessionBundles)
        self.init(preferences: preferences, ports: ports,
                  timings: AppTimings(peekDelay: peekDelay, checkoutPollInterval: checkoutPollInterval, toastLifetime: toastLifetime,
                                      connectionGrace: connectionGrace))
    }
}

enum ControllerSnapshots {
    /// A connected snapshot whose tabs name none of the task's windows.
    static let empty = DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [], usage: .empty)
}

/// What the daemon had been asked each time iTerm2 was brought forward.
@MainActor final class ControllerItermFocus {
    var server: RecordingDaemon?
    private(set) var seen: [[String]] = []
    func activate() { seen.append(server?.requests.map(\.method) ?? []) }
}

@MainActor final class ControllerCallCounter {
    private(set) var count = 0
    func record() { count += 1 }
}
