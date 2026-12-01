import Foundation
import AiTermCore

/// The one Operator chat: its window and Claude Code session, opened, adopted, remembered, closed
/// and renewed through `OperatorSessionKeeper`, and what the row says when the session itself is wrong.
@MainActor final class OperatorChat {
    struct Ports {
        /// Whether the Operator runs.
        var running: @MainActor () -> Bool
        /// Whether the daemon's snapshot of the tabs is current.
        var tabsKnown: @MainActor () -> Bool
        var profile: @MainActor () -> OperatorProfile
        /// Whether a wake is pending, being typed or unread (`OperatorWaker.unread`): it reopens a chat you
        /// closed, and keeps the chat from retiring or renewing.
        var wakeUnread: @MainActor () -> Bool
    }
    private let workspace: WorkspaceStore, live: LiveSessions, ports: OperatorPorts
    private let daemon: @MainActor () -> (any DaemonCommands)?
    private let frame: @MainActor () -> Frame
    private let activity: OperatorActivityTracker, log: ActivityWriter
    private let context: Ports
    /// Called when the keeper retired the chat, after its window record was dropped.
    var finished: @MainActor () -> Void = {}
    lazy var keeper: OperatorSessionKeeper = makeKeeper()
    /// Whether you chose the chat's row, for the open it asks for: that one opens without waiting for your pause.
    private var chosen = false

    init(workspace: WorkspaceStore, live: LiveSessions, ports: OperatorPorts, daemon: @escaping @MainActor () -> (any DaemonCommands)?,
         frame: @escaping @MainActor () -> Frame, activity: OperatorActivityTracker, log: ActivityWriter, context: Ports) {
        self.workspace = workspace; self.live = live; self.ports = ports; self.daemon = daemon; self.frame = frame
        self.activity = activity; self.log = log; self.context = context
    }
    private func makeKeeper() -> OperatorSessionKeeper {
        let keeper = OperatorSessionKeeper(workspace: workspace, now: ports.now, ports: .init(
            canOpen: { [weak self] in self.map { $0.context.running() && $0.context.tabsKnown() && $0.daemon() != nil && !$0.context.profile().model.isEmpty && $0.ports.installedAgents().contains(.claude) } ?? false },
            close: { [weak self] window in try await self?.closeOperator(window) },
            revoke: { [weak self] id in
                guard let self, let daemon = self.daemon(), let session = self.workspace.state.operatorSession else { throw ActionUnavailable("The helper is unavailable.") }
                try await daemon.revokeOperator(operatorId: id.uuidString, generation: session.generation)
            }, open: { [weak self] session in
                guard let self else { throw ActionUnavailable("The Operator stopped.") }
                return try await self.open(session)
            }, existingWindow: { [weak self] session in
                guard let self, let daemon = self.daemon() else { throw ActionUnavailable("The helper is unavailable.") }
                let sessions = try await daemon.sessions()
                guard self.context.running(), self.workspace.state.operatorSession?.id == session.id,
                      self.workspace.state.operatorSession?.generation == session.generation else { throw ActionUnavailable("The Operator session changed.") }
                return sessions.first { $0.taskUUID == session.id && $0.agent == .claude }?.windowId
            }, pause: ports.pause,
            wanted: { [weak self] in self?.workspace.state.operatorHasWork == true },
            start: { [work = ports.work] body in work.start(body) }))
        keeper.activity = activity
        keeper.failed = { [weak self] reason in self?.log.fail(.session, reason) }
        keeper.succeeded = { [weak self] in self?.log.succeed(.session) }
        keeper.finished = { [weak self] in self?.finished() }
        return keeper
    }
    func stop() { keeper.stop() }

    /// The Operator's chat tab in its saved window, as the daemon last listed it.
    func operatorTab() -> SessionInfo? {
        guard let session = workspace.state.operatorSession, let window = session.window else { return nil }
        return live.sessions.first { $0.taskUUID == session.id && $0.agent == .claude && $0.windowId == window }
    }
    /// Saves the chat tab's window, session and conversation.
    func remember() {
        guard let tab = operatorTab() else { return }
        workspace.mutate { state in
            state.operatorSession?.window = tab.windowId; state.operatorSession?.session = tab.sessionId
            if let conversation = tab.conversationId { state.operatorSession?.conversation = conversation }
        }
    }
    /// Keeps the chat as its workload needs it, reopening a closed one when there is a wake to type.
    func ensure() async { await keeper.ensure(reopen: context.wakeUnread()) }
    /// The one idle rule (`OperatorSession.chatIsIdle`) for the chat as it is now: its tab in its window,
    /// the tabs that window holds, the Operator's tracked acts and its unread wake.
    var isIdle: Bool {
        let window = workspace.state.operatorSession?.window
        return OperatorSession.chatIsIdle(tab: operatorTab(), tabsInWindow: window.map { window in live.sessions.filter { $0.windowId == window }.count } ?? 0,
                                          actsRunning: activity.isRunning, wakeUnread: context.wakeUnread())
    }
    /// Retires the chat when its workload ended and it is idle, or continues a retirement already saved.
    func finishIfIdle() async { await keeper.finishIfIdle(idle: isIdle) }
    /// With no work left, retires the idle chat; then opens a new generation for a match that arrived while it closed.
    func finishWhenNoWork() async {
        guard !workspace.state.operatorHasWork else { return }
        await keeper.finishIfIdle(idle: isIdle)
        // A signal may have matched while the old window was closing. Its task was saved first;
        // it now gets the new generation, with no discarded wake or old conversation.
        if workspace.state.operatorHasWork { await ensure() }
    }
    /// Starts a fresh conversation when the open chat's context is due for it and the chat is idle.
    func freshIfDue() async {
        guard let tab = operatorTab() else { return }
        await keeper.freshIfDue(contextTokens: tab.contextTokens, idle: isIdle)
    }
    /// What the row says about the session itself: the tab's stop reason, then an open chat whose window,
    /// past the opening grace, holds its tagged tab only as a shell.
    var sessionIssue: String? {
        if let stopped = operatorTab()?.stoppedOn { return "The Operator " + stopped.reason(now: ports.now()) + "." }
        if let session = workspace.state.operatorSession, case .open(let since, _) = session.lifecycle, let window = session.window,
           ports.now().timeIntervalSince(since) >= OperatorTiming.openingGrace, operatorTab() == nil,
           live.sessions.contains(where: { $0.windowId == window && $0.taskUUID == session.id && $0.agent == .shell }) {
            return "The Operator did not start in its window. Open the chat to inspect it."
        }
        return nil
    }
    /// The Operator's chat opened, even while paused, when its row is chosen without a window; with no
    /// work there is nothing to open. Throws when it is still without one, with the session's issue as
    /// the reason when there is one.
    func open() async throws {
        guard workspace.state.operatorHasWork else { return }
        chosen = true; defer { chosen = false }
        await keeper.ensure(allowPaused: true, reopen: true, chose: true)
        guard workspace.state.operatorSession?.window == nil else { return }
        throw ActionUnavailable(log.issues.current.first { $0.source == .session }?.text ?? "The Operator’s chat couldn’t open.")
    }

    private func open(_ session: OperatorSession) async throws -> String {
        guard context.running(), let daemon = daemon() else { throw ActionUnavailable("The helper is unavailable.") }
        let versions = ports.installedVersions
        let readVersion: @Sendable () -> String? = ports.operatorVersion ?? { versions([.claude])[.claude] }
        guard let text = await BackgroundWork.run(readVersion), let version = ReleaseVersion(text) else {
            throw ActionUnavailable("The Claude Code version could not be read. Retry opening the Operator.")
        }
        guard version >= ReleaseVersion(major: 2, minor: 1, patch: 295) else {
            throw ActionUnavailable("Update Claude Code to 2.1.295 or later to open the Operator with shell review protection.")
        }
        guard context.running(), !Task.isCancelled, workspace.state.operatorSession?.id == session.id,
              workspace.state.operatorSession?.generation == session.generation else { throw ActionUnavailable("The Operator session changed.") }
        let runtime = ports.clientRuntime
        let home = ports.home, config = ports.claudeConfig, profile = OperatorProfileStore.saved(ports.preferences) ?? context.profile()
        let prepared = try await BackgroundWork.run {
            guard let runtime = runtime() else { throw ActionUnavailable("AiTerm’s Python client is unavailable.") }
            return try OperatorLaunch.prepare(session: session, profile: profile, runtime: runtime, home: home,
                                              claudeConfig: config, resuming: session.conversation)
        }
        guard context.running(), workspace.state.operatorSession?.id == session.id, workspace.state.operatorSession?.generation == session.generation else { throw ActionUnavailable("The Operator session changed.") }
        try await daemon.registerOperator(operatorId: session.id.uuidString, token: prepared.token, generation: session.generation)
        let actual = try await daemon.sessions()
        guard context.running(), workspace.state.operatorSession?.generation == session.generation else { throw ActionUnavailable("The Operator session changed.") }
        let window: String
        if let existing = actual.first(where: { $0.taskUUID == session.id && $0.agent == .claude }) {
            window = existing.windowId
        } else {
            // The keeper found you paused before it prepared the chat; typing resumed since then, or while a worker's window
            // had the Operator's one window turn, holds the window too. Waiting for the turn is short: no window waits for
            // your pause while it holds it.
            let pause = ports.pause
            window = try await pause.turn.take {
                // Read in the turn: you may have chosen the chat while this open waited for it (`chosenMeanwhile`).
                guard self.chosen || self.keeper.chosenMeanwhile || pause.isQuiet else { throw OperatorOpenDeferred() }
                let opening = try await daemon.createTaskWindow(taskId: session.id.uuidString, cwd: prepared.folder.path, title: "Operator", agentCommand: prepared.command, frame: frame(), background: true)
                guard opening.commandError == nil else { throw ActionUnavailable(opening.commandError!) }
                return opening.id
            }
        }
        await ports.clientConfigurationChanged()
        return window
    }
    private func closeOperator(_ window: String) async throws {
        guard let session = workspace.state.operatorSession, let daemon = daemon(), context.running() else { throw ActionUnavailable("The helper is unavailable.") }
        guard let tab = operatorTab(), tab.windowId == window else {
            // The close may have completed before a lost reply or a restart. Confirm absence;
            // never close another window that happens to have the old number.
            let sessions = try await daemon.sessions()
            guard context.running(), workspace.state.operatorSession?.id == session.id,
                  workspace.state.operatorSession?.generation == session.generation,
                  workspace.state.operatorSession?.window == window, case .closing? = workspace.state.operatorSession?.lifecycle,
                  !sessions.contains(where: { $0.windowId == window }) else { throw ActionUnavailable("The Operator's window is not safely idle.") }
            return
        }
        guard live.sessions.filter({ $0.windowId == window }).count == 1, let conversation = tab.conversationId,
              tab.state.turnEnded else { throw SignalOperatorCloseDeferred("The Operator's window is not safely idle.") }
        try await daemon.setOwnership(sessionId: tab.sessionId, ownership: session.generation)
        let result = try await daemon.closeIdle(sessionId: tab.sessionId, ownership: session.generation, conversation: conversation, owner: .task(session.id.uuidString))
        // These codes prove no close was attempted. iTerm refusal/timeouts, a missing session,
        // unknown codes and old helpers without a code remain ambiguous and keep the chat closing.
        let beforeClose: [DeliveryCode] = [.typing, .unsentInput, .keysUnwatched, .screenUnread, .prompt, .unrecognisedScreen, .unsupported, .notChecked]
        if result.result == .refused, let code = result.code, beforeClose.contains(code) {
            throw SignalOperatorCloseDeferred(result.reason ?? "The Operator could not close safely.")
        }
        guard result.result == .delivered else { throw ActionUnavailable(result.reason ?? "The Operator could not close safely.") }
    }
}
