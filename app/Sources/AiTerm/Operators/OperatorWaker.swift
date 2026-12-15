import Foundation
import AiTermCore

/// Wakes the Operator's chat: one wake line at a time, typed only into an idle tab of the open chat,
/// saved on the open chat (`OperatorSession.Lifecycle.Wake`) until a global `run_status` reads it.
/// A wake goes out as soon as the chat can take it (`deliverSoon`, uncounted); the reconcile tick retries it and
/// counts its failures toward the Operator's issue.
///
/// A chat AiTerm just launched takes no wake until its tools connected (`operator.connected`): Claude takes a turn
/// before its MCP servers connect, and takes none when they do, so a wake typed earlier finds no `run_status`. After
/// `OperatorTiming.toolsConnectWait` without that event the wake is typed anyway.
@MainActor final class OperatorWaker {
    /// The wake under way. The first event wins while one is pending or being typed.
    enum State: Equatable { case none, pending(OperatorWakeEvent, UUID), delivering(OperatorWakeEvent, UUID) }
    private let workspace: WorkspaceStore
    private let daemon: @MainActor () -> (any DaemonCommands)?
    private let activity: OperatorActivityTracker, log: ActivityWriter
    /// The chat's tab, as `OperatorChat.operatorTab()` finds it.
    private let tab: @MainActor () -> SessionInfo?
    /// Whether the Operator runs.
    private let running: @MainActor () -> Bool
    private let now: () -> Date
    private(set) var state = State.none
    /// The same event and subject can arrive again after run_status acknowledged an earlier attempt.
    private var attempt: UUID?
    /// Consecutive counting-tick refusals for `.unsentInput` when AiTerm did not leave an uncertain paste:
    /// a single pass lets the person finish composing, while persistent refusals (such as an unverified Codex
    /// input box) surface an Operator issue instead of silently stalling wakes indefinitely.
    private var unsentInputStreak = 0
    /// The generation whose just-launched chat has not listed its tools yet, and when it was launched. In memory only:
    /// a chat that outlived a restart of the app connected long ago.
    private(set) var awaitingTools: (generation: Int, since: Date)?
    /// Asked on every wake left pending: one delivery attempt now, if the chat can take it.
    var deliverSoon: @MainActor () -> Void = {}

    init(workspace: WorkspaceStore, daemon: @escaping @MainActor () -> (any DaemonCommands)?, activity: OperatorActivityTracker,
         log: ActivityWriter, tab: @escaping @MainActor () -> SessionInfo?, running: @escaping @MainActor () -> Bool,
         now: @escaping () -> Date = Date.init) {
        self.workspace = workspace; self.daemon = daemon; self.activity = activity; self.log = log; self.tab = tab; self.running = running
        self.now = now
    }

    /// The chat's window is about to open for `generation`, fresh or resumed: its wakes wait for its tools. A fresh chat's
    /// first message is the `chat_opened` wake, unless a wake already pending says to call run_status first.
    func launching(generation: Int, fresh: Bool) {
        awaitingTools = (generation, now())
        if fresh, let id = workspace.state.operatorSession?.id { wake(.chatOpened, id: id) }
    }
    /// The helper saw `generation`'s chat list its tools: a wake typed now can call them.
    func toolsConnected(generation: Int) {
        guard awaitingTools?.generation == generation else { return }
        awaitingTools = nil
        if case .pending = state { deliverSoon() }
    }
    /// Whether the open chat was just launched and its tools have not connected, within `OperatorTiming.toolsConnectWait`.
    var waitsForTools: Bool {
        guard let awaiting = awaitingTools, awaiting.generation == workspace.state.operatorSession?.generation else { return false }
        return now().timeIntervalSince(awaiting.since) < OperatorTiming.toolsConnectWait
    }

    /// A wake is pending or being typed, or the open chat holds one not yet read.
    var unread: Bool { state != .none || saved != nil }
    private var saved: OperatorSession.Lifecycle.Wake? { workspace.state.operatorSession?.lifecycle.wake }

    func wake(_ event: OperatorWakeEvent, id: UUID) {
        guard workspace.state.operatorHasWork else { return }
        // A task waking it marches up its stretch of the status line, once.
        if event == .workerEnded || event == .taskBlocked { activity.woke(task: id) }
        activity.pulse()
        if state == .none { state = .pending(event, id) }
        if case .pending = state { deliverSoon() }
    }
    /// A blocked stage or one waiting for its agent choice is the Operator's to act on.
    func wakeIfWaiting(_ id: UUID) {
        switch workspace.state.signalItem(id: id)?.signalTask?.phase {
        case .blocked: wake(.taskBlocked, id: id)
        case .choosing: wake(.agentChoice, id: id)
        default: break
        }
    }
    /// At start: an unread wake of the open chat may sit pasted in it from before the relaunch, and a
    /// recovery wake is pending.
    func restore() {
        guard let session = workspace.state.operatorSession else { return }
        if saved == nil {
            if session.latestUserDecisions.contains(where: { $0.keepsOperator && workspace.state.isCurrentOperatorQuestion($0.question) }) {
                state = .pending(.questionWaiting, session.id)
            }
            return
        }
        save(.maybeUnsent); workspace.flush()
        state = .pending(.sessionRecovered, session.id)
    }
    /// With no work and nothing unread, the pending wake is dropped.
    func dropWhenNoWork() {
        if !workspace.state.operatorHasWork, case .pending = state, saved == nil { state = .none }
    }
    /// A global `run_status` read every wake, including one the person sent by pressing Enter.
    func acknowledge() {
        attempt = nil
        unsentInputStreak = 0
        state = .none; save(nil); workspace.flush()
        log.succeed(.wake)
    }

    /// `counting` false: an attempt between ticks, whose failure keeps the wake pending (and an uncertain paste saved)
    /// but is not counted toward the Operator's issue; only the tick's attempts are.
    func deliver(counting: Bool = true) async {
        guard case .pending(let event, let id) = state, let session = workspace.state.operatorSession,
              session.lifecycle.isOpen, !session.paused, !waitsForTools, let tab = tab(), tab.state.turnEnded, let daemon = daemon() else { return }
        let token = UUID()
        attempt = token
        state = .delivering(event, id)
        let delivered = await activity.during("waking its session") {
            await send(event, id: id, session: session, tab: tab, daemon: daemon, counting: counting, token: token)
        }
        guard attempt == token else { return }
        attempt = nil
        state = delivered ? .none : .pending(event, id)
    }
    /// Whether the line was sent. Anything else keeps the wake pending.
    private func send(_ event: OperatorWakeEvent, id: UUID, session: OperatorSession, tab: SessionInfo, daemon: any DaemonCommands,
                      counting: Bool, token: UUID) async -> Bool {
        func current() -> Bool {
            guard attempt == token, running(), let live = workspace.state.operatorSession else { return false }
            return live.id == session.id && live.generation == session.generation && live.lifecycle.isOpen
        }
        func fail(_ text: String) { if counting { log.fail(.wake, text) } }
        var typing = false
        do {
            try await daemon.setOwnership(sessionId: tab.sessionId, ownership: session.generation)
            guard current(), !Task.isCancelled, workspace.canChangeWorkspace, workspace.state.operatorSession?.paused == false,
                  !waitsForTools, let target = self.tab(), target.sessionId == tab.sessionId, target.state.turnEnded else { return false }
            if saved != .maybeUnsent { save(.sent) }
            guard workspace.flush() else { return false }
            typing = true
            let result = try await daemon.deliver(sessionId: tab.sessionId, text: event.line(id),
                ownership: session.generation, wake: true, worktree: nil)
            guard current() else { return false }
            switch result.result {
            case .delivered:
                unsentInputStreak = 0
                if saved != nil { save(.sent); workspace.flush() }
                log.succeed(.wake)
                return true
            case .partial:
                unsentInputStreak = 0
                save(.maybeUnsent); workspace.flush()
                fail("A wake line was pasted into the Operator's chat but not sent. Press Enter there.")
            case .refused:
                // This attempt typed nothing. Without a previous uncertain paste there is no
                // unread wake to keep a finished workload's chat alive.
                let unsent = saved == .maybeUnsent
                if !unsent { save(nil); workspace.flush() }
                switch result.code {
                case .typing?, .prompt?:
                    unsentInputStreak = 0
                    break // Not now: the person is typing, or a prompt the session already shows is open.
                case .unsentInput? where !unsent:
                    if counting {
                        unsentInputStreak += 1
                        if unsentInputStreak >= 2 {
                            fail("The Operator's chat may have unsent input, so it cannot be woken. Send or clear any text there (or press Ctrl-U if empty).")
                        }
                    }
                case .unsentInput?:
                    unsentInputStreak = 0
                    fail("Text waits unsent in the Operator's chat, so it cannot be woken. Send or clear it there.")
                default:
                    unsentInputStreak = 0
                    fail("The helper refused the wake: " + (result.reason ?? result.code?.rawValue ?? "no reason given"))
                }
            }
        } catch {
            guard current() else { return false }
            // The reply may be what was lost (a timeout after the paste): the line may sit unsent in the chat.
            if typing { save(.maybeUnsent); workspace.flush() }
            fail("The wake could not be sent: " + OperationIssue.reason(of: error))
        }
        return false
    }
    /// Saves the open chat's unread wake; nothing while the chat is not open.
    private func save(_ wake: OperatorSession.Lifecycle.Wake?) {
        workspace.mutate { state in
            guard case .open(let since, _)? = state.operatorSession?.lifecycle else { return }
            state.operatorSession?.lifecycle = .open(since: since, wake: wake)
        }
    }
}
