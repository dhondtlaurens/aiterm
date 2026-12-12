import Foundation
import AiTermCore

/// The app's link to its helper: the daemon process, the socket connection to it and how far the
/// chain to iTerm2 reaches. Process health, socket health and iTerm2's own availability are kept
/// apart — a running helper is not a connected one. Every event the connection delivers goes on to
/// the `onEvent` hooks once the link has taken what is its own.
@MainActor
@Observable
final class HelperLink {
    /// How far the chain to iTerm2 reaches. The sidebar banner and the iTerm settings card read it.
    var itermConnection: ItermConnection = .starting {
        didSet {
            if itermConnection != oldValue { refreshConnectionBanner() }
        }
    }
    private(set) var connectionBanner: ConnectionBanner?
    @ObservationIgnored private var connectionGraceTask: Task<Void, Never>?
    private let connectionGrace: Duration
    /// The connected daemon, if there is one; every request the app makes goes to it.
    @ObservationIgnored private(set) var daemon: (any DaemonCommands)?
    @ObservationIgnored private var supervisor: DaemonSupervisor?
    @ObservationIgnored private var connection: DaemonConnection?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var running = false
    /// Set when a client attaches, cleared by the first snapshot it delivers — the bootstrap one.
    @ObservationIgnored private var awaitingAttachSnapshot = false

    /// The Python the helper runs on and the folder its package is in: what the delivery check runs
    /// with too (`MessagingChecks.run`).
    struct Runtime: Equatable {
        let python: URL
        let daemonDir: URL
    }
    /// Known once Python is found; nil before, and without one.
    @ObservationIgnored private(set) var runtime: Runtime?

    private let socketPath: String
    /// The bundle's resources, where the daemon's package is.
    private let bundledResourcesURL: URL?
    private let preferences: InterfacePreferences
    /// Who hears the events, and of a daemon attaching: the owners built after the link, which
    /// add themselves (`onEvent`, `onAttach`).
    @ObservationIgnored private let eventHooks = HookList<DaemonEvent>()
    @ObservationIgnored private let attachHooks = HookList<Void>()
    /// The worktrees last sent to the attached daemon (`sendWorktrees`); nil when it has none from this app.
    @ObservationIgnored private var sentWorktrees: TaskWorktrees?
    /// Where a request that failed with no caller waiting to say so is reported.
    private let notices: Notices
    private let findPython: @Sendable () -> URL?
    private let harnessConfig: HarnessConfig
    private let harnessHome: URL
    @ObservationIgnored private var profile: HarnessConfig.HelperProfile?

    init(socketPath: String = AiTermPaths.socketPath, bundledResourcesURL: URL?, preferences: InterfacePreferences,
         findPython: @escaping @Sendable () -> URL? = { PythonLocator.find() },
         harnessConfig: HarnessConfig = HarnessConfig(), harnessHome: URL = FileManager.default.homeDirectoryForCurrentUser,
         notices: Notices, connectionGrace: Duration = .seconds(10)) {
        self.socketPath = socketPath
        self.findPython = findPython
        self.harnessConfig = harnessConfig
        self.harnessHome = harnessHome
        self.bundledResourcesURL = bundledResourcesURL
        self.preferences = preferences
        self.notices = notices
        self.connectionGrace = connectionGrace
    }

    /// Adds `hook` to what hears every event the connection delivers, once the link has taken its own.
    @discardableResult
    func onEvent(_ hook: @escaping @MainActor (DaemonEvent) -> Void) -> HookList<DaemonEvent>.Token {
        eventHooks.add(hook)
    }

    /// Adds `hook` to what hears that a daemon attached.
    @discardableResult
    func onAttach(_ hook: @escaping @MainActor () -> Void) -> HookList<Void>.Token {
        attachHooks.add(hook)
    }

    /// Finds Python — a login shell costing the better part of a second — and starts the helper
    /// with it; the connection follows once the helper listens. A bundle without the helper is
    /// known at once, and is not worth that lookup.
    func start() {
        guard !running else { return }
        running = true
        refreshConnectionBanner()
        guard let resources = bundledResourcesURL else {
            itermConnection = .helperMissing
            return
        }
        let findPython = self.findPython, config = harnessConfig, home = harnessHome
        startup = Task { [weak self] in
            let found = await BackgroundWork.run { findPython() }
            guard !Task.isCancelled else { return }
            guard let python = found else {
                self?.itermConnection = .pythonMissing
                return
            }
            guard let profile = try? await config.helperProfile(home: home),
                  !Task.isCancelled, let self, running else { return }
            self.profile = profile
            let daemonDir = resources.appendingPathComponent("daemon"), link = self
            runtime = Runtime(python: python, daemonDir: daemonDir)
            supervisor = DaemonSupervisor(python: python, daemonDir: daemonDir, socketPath: socketPath, hookEndpoint: HookEndpoint(home: home),
                                          profile: profile) { [weak link] status in
                Task { @MainActor in link?.supervisorChanged(status) }
            }
            supervisor?.start()
        }
    }

    /// Stops the daemon the app started and closes the socket. The daemon refuses to start while a
    /// live socket exists, so an orphan left behind at quit would break the next launch.
    func shutdown() {
        running = false
        connectionGraceTask?.cancel()
        startup?.cancel()
        // Close our end first — the connection disconnects its client and clears `daemon` — so the
        // daemon sees the client go away before it is asked to quit, rather than writing into a
        // socket whose reader is already gone.
        connection?.stop()
        connection = nil
        supervisor?.stop(); supervisor = nil
    }

    /// Repeated reports of one state keep its grace; a different state cancels the old wait.
    private func refreshConnectionBanner() {
        connectionGraceTask?.cancel()
        connectionBanner = itermConnection.banner(waited: false)
        switch itermConnection {
        case .starting, .helperUnreachable, .waitingForIterm:
            let state = itermConnection, grace = connectionGrace
            connectionGraceTask = Task { [weak self] in
                guard (try? await Task.sleep(for: grace)) != nil,
                      let self, self.itermConnection == state else { return }
                self.connectionBanner = state.banner(waited: true)
            }
        default: break
        }
    }

    func setDaemonClient(_ client: (any DaemonCommands)?) {
        daemon = client
        // The iTerm2 background waits for the attach snapshot: the daemon can apply it only with
        // iTerm2 connected, and says so there — or later, with `.itermConnected`.
        awaitingAttachSnapshot = client != nil
        // A new daemon holds no worktrees: the next send goes whatever this one was last sent.
        sentWorktrees = nil
        if client != nil { attachHooks() }
    }

    private func supervisorChanged(_ st: DaemonSupervisor.State) {
        guard running else { return }
        switch st {
        // A child is connected to once it listens, not when it is spawned: until then there is
        // no socket to reach.
        case .listening(let pid):
            guard let authority = supervisor?.authority(for: pid) else { return }
            if connection?.helperPID != pid {
                connection?.stop()
                let supervisor = self.supervisor
                connection = DaemonConnection(socketPath: socketPath, authority: authority,
                    isCurrent: { supervisor?.isCurrent(authority) == true }, claudeConfigDirectory: profile?.claudeDirectory,
                    onClient: { [weak self] in self?.setDaemonClient($0) },
                    onStatus: { [weak self] in self?.itermConnection = $0 },
                    onEvent: { [weak self] in self?.handle($0) })
            }
            connection?.start()
        // A single failure is a restart in progress and the backoff is about to retry: leave the
        // banner as it was rather than blanking a message that still applies. From the second
        // failure on the daemon is genuinely stuck, and the log is the only way to find out why.
        case .failed(let attempt, let msg): if attempt >= 2 { itermConnection = .helperFailing(msg) }
        case .running(let pid):
            guard supervisor?.authority(for: pid) != nil else { return }
            if connection?.helperPID != pid { connection?.stop(); connection = nil }
        case .stopped:
            connection?.stop()
            connection = nil
        case .starting: break
        }
    }

    /// Every event the connection delivers: what reaches iTerm2 is the link's, and everything goes
    /// on to the `onEvent` hooks.
    func handle(_ event: DaemonEvent) {
        switch event {
        // A daemon that already has iTerm2, reached again after the socket dropped, sends no
        // `iterm.connected`; its attach snapshot is the only time to say it.
        case .snapshot(let snapshot) where awaitingAttachSnapshot:
            awaitingAttachSnapshot = false
            if snapshot.connected { sendItermBackground() }
        case .itermConnected:
            sendItermBackground()
        default: break
        }
        eventHooks(event)
    }

    /// Settings' test of the iTerm2 connection. A fresh snapshot comes back through the event
    /// stream like any other, so `itermConnection` is updated there; a helper that cannot answer
    /// is noticed by its connection's own loop. The rest is what the helper cannot see.
    func checkIterm() async -> ItermEnvironment {
        await connection?.refresh()
        return ItermEnvironment.current()
    }

    /// Settings' switch. Only a change is applied: each send makes the daemon restyle every iTerm2
    /// window, and Save hands over the switch whether or not it moved. The send, if one was made;
    /// nil means nothing was sent — the switch did not move, or no daemon is attached, in which
    /// case the stored switch goes with the next attach.
    @discardableResult
    func setMatchItermBackground(_ enabled: Bool) -> Task<Void, Never>? {
        guard enabled != preferences.matchItermBackground else { return nil }
        preferences.matchItermBackground = enabled
        return sendItermBackground()
    }

    /// The sidebar was drawn at another size: with the look on, the terminals' text follows it. The daemon
    /// puts each window it resizes back on its frame, in turn with the re-tiling that comes with the size.
    @discardableResult
    func interfaceSizeChanged() -> Task<Void, Never>? {
        preferences.matchItermBackground ? sendItermBackground() : nil
    }

    /// The daemon owns iTerm2's API connection, so the preference is applied whenever iTerm2 is
    /// reachable: on a change, and on each connection to it.
    @discardableResult
    private func sendItermBackground() -> Task<Void, Never>? {
        guard let daemon else { return nil }
        let enabled = preferences.matchItermBackground
        let scale = Double(preferences.interfaceSize.scale.factor)
        return Task {
            do { try await daemon.setMatchItermBackground(enabled, scale: scale) }
            catch { notices.report(OperationIssue(title: "Couldn’t update the iTerm2 terminals’ look.", error: error)) }
        }
    }

    /// Each task's worktree and project, which bound its helper tabs. Sent whole on each attach and
    /// whenever it changes; an unchanged map is not sent again. A refused send is forgotten, so the next one goes.
    @discardableResult
    func sendWorktrees(_ worktrees: TaskWorktrees) -> Task<Void, Never>? {
        guard let daemon, worktrees != sentWorktrees else { return nil }
        sentWorktrees = worktrees
        return Task {
            do { try await daemon.setTaskWorktrees(worktrees) } catch {
                Log.daemon.failed("Naming the tasks' worktrees", error)
                if sentWorktrees == worktrees { sentWorktrees = nil }
            }
        }
    }

    /// Each tab's title, sent after every checkout pass. The daemon alone remembers which it has
    /// applied: it applies only what differs from what it last set, and forgets a tab's title when
    /// the tab moves and all of them when iTerm2 reconnects — events this side would only have to
    /// infer, and could miss. An unchanged list costs one local request.
    func sendTitles(_ titles: [SessionTitle]) async {
        guard let daemon, !titles.isEmpty else { return }
        await Log.daemon.attempt("Updating session titles") { try await daemon.setSessionTitles(titles) }
    }
}
