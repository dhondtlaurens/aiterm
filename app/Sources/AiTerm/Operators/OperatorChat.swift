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
        /// The chat's window is about to open for this generation, fresh (no conversation to resume) or resumed.
        var launching: @MainActor (_ generation: Int, _ fresh: Bool) -> Void = { _, _ in }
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
    private(set) var versionCompatible = false

    init(workspace: WorkspaceStore, live: LiveSessions, ports: OperatorPorts, daemon: @escaping @MainActor () -> (any DaemonCommands)?,
         frame: @escaping @MainActor () -> Frame, activity: OperatorActivityTracker, log: ActivityWriter, context: Ports) {
        self.workspace = workspace; self.live = live; self.ports = ports; self.daemon = daemon; self.frame = frame
        self.activity = activity; self.log = log; self.context = context
    }
    private func makeKeeper() -> OperatorSessionKeeper {
        let keeper = OperatorSessionKeeper(workspace: workspace, now: ports.now, ports: .init(
            // Closing/revoking must remain possible without a usable CLI or model. The actual
            // open below checks those requirements before preparing or registering a new client.
            canOpen: { [weak self] in
                guard let self, self.context.running(), self.context.tabsKnown(), self.daemon() != nil else { return false }
                let lifecycle = self.workspace.state.operatorSession?.lifecycle
                let cleaning = lifecycle?.isChanging == true && lifecycle != .opening
                let targetAgent = self.context.profile().agent
                return cleaning || (!self.context.profile().model.isEmpty && self.ports.installedAgents().contains(targetAgent))
            },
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
                return sessions.first { $0.taskUUID == session.id && $0.agent == session.agent.session }?.windowId
            }, pause: ports.pause,
            wanted: { [weak self] in self?.workspace.state.operatorHasWork == true },
            start: { [work = ports.work] body in work.start(body) },
            sessionAgent: { [weak self] in self?.context.profile().agent ?? AgentKind.operatorAgent }))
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
        return live.sessions.first { $0.taskUUID == session.id && $0.agent == session.agent.session && $0.windowId == window }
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
    var needsLegacyRenewal: Bool {
        guard let session = workspace.state.operatorSession else { return false }
        return session.launchPolicy != OperatorLaunch.userDecisionPolicy
            && (session.lifecycle.isOpen || (session.lifecycle.isChanging && session.lifecycle != .opening))
    }
    func ensure() async {
        guard await prepareSecurity() else { return }
        let lifecycle = workspace.state.operatorSession?.lifecycle
        let cleaning = lifecycle?.isChanging == true && lifecycle != .opening
        if cleaning, !workspace.state.operatorHasWork {
            // Obsolete wakes cannot keep an unsafe legacy chat alive. The close port still
            // refuses busy input and unrelated tabs; a completed retirement opens no empty chat.
            await keeper.finishIfIdle(idle: true)
            if workspace.state.operatorHasWork { await ensure() }
            return
        }
        await keeper.ensure(allowPaused: cleaning, reopen: context.wakeUnread())
    }
    private func checkedVersion(for operatorAgent: AgentKind, retryFailures: Bool = false) async throws {
        let versions = ports.installedVersions
        let cached: @Sendable () -> String? = { versions([operatorAgent])[operatorAgent] }
        let retryRead: (@Sendable () -> String?)? = ports.operatorVersionFor.map { reader in { reader(operatorAgent) } }
            ?? (operatorAgent == .operatorAgent ? ports.operatorVersion : nil)
        let freshRead: (@Sendable () -> String?)? = ports.freshOperatorVersionFor.map { reader in { reader(operatorAgent) } }
            ?? (operatorAgent == .operatorAgent ? ports.freshOperatorVersion : nil)
        let read = retryFailures ? (retryRead ?? cached) : cached
        var version = await BackgroundWork.run(read)
        // An upgrade behind a version manager's shim leaves the stamp the cache is keyed on as it
        // was, so a launch reads a version below the requirement once more, past the cache, rather
        // than refusing the Operator until AiTerm restarts. A failed re-read keeps the old answer.
        if retryFailures, let old = version, ReleaseVersion(old) != nil,
           !OperatorLaunch.supportsUserDecisionGate(old, for: operatorAgent),
           let fresh = freshRead {
            version = await BackgroundWork.run(fresh) ?? old
        }
        let operatorName = operatorAgent.displayName
        let minimum = operatorAgent.harness.operatorMinimumVersion?.description ?? "a supported version"
        guard let version, ReleaseVersion(version) != nil else {
            versionCompatible = false
            throw ActionUnavailable("The \(operatorName) version could not be read. The Operator needs \(minimum) or newer. Retry opening the Operator.")
        }
        versionCompatible = OperatorLaunch.supportsUserDecisionGate(version, for: operatorAgent)
        guard versionCompatible else {
            throw ActionUnavailable("The Operator needs \(operatorName) \(minimum) or newer with a readable version. Update it or retry the version check.")
        }
    }
    /// A legacy window (or one running a different agent than Settings › Operator now picks) cannot
    /// become current merely because preparation rewrote its files.
    private func prepareSecurity(retryFailures: Bool = false) async -> Bool {
        guard context.running(), workspace.canChangeWorkspace else { return false }
        do {
            let desiredAgent = context.profile().agent
            if let session = workspace.state.operatorSession,
               (session.launchPolicy != OperatorLaunch.userDecisionPolicy && session.lifecycle.isOpen)
                   || (session.agent != desiredAgent && (session.lifecycle.isOpen || session.lifecycle == .opening)) {
                guard let daemon = daemon() else { return false }
                let actual = try await daemon.sessions()
                guard workspace.state.operatorSession?.id == session.id, workspace.state.operatorSession?.generation == session.generation else { return false }
                let window = session.window ?? actual.first { $0.taskUUID == session.id && $0.agent == session.agent.session }?.windowId
                workspace.mutate { state in
                    state.operatorSession?.window = window
                    state.operatorSession?.lifecycle = .closing(then: .renew)
                }
                guard workspace.flush() else { return false }
            }
            // Cleanup uses the running legacy/previous session, never the replacement CLI. Let the keeper
            // close and revoke first; its opening port checks version support before any new launch.
            if let lifecycle = workspace.state.operatorSession?.lifecycle, lifecycle.isChanging, lifecycle != .opening { return true }
            let activeAgent = workspace.state.operatorSession.flatMap { $0.lifecycle.isOpen ? $0.agent : nil } ?? desiredAgent
            try await checkedVersion(for: activeAgent, retryFailures: retryFailures || workspace.state.operatorSession?.lifecycle.isOpen != true)
            guard context.running() else { return false }
            return true
        } catch { log.fail(.session, OperationIssue.reason(of: error)); return false }
    }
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
        if let session = workspace.state.operatorSession, session.launchPolicy != OperatorLaunch.userDecisionPolicy,
           session.window != nil {
            let minimum = session.agent.harness.operatorMinimumVersion?.description ?? "a supported version"
            return "The previous Operator must close before its approval gate is safe. Finish unsent input and close that window; reopen with \(session.agent.displayName) \(minimum) or newer."
        }
        if let tab = operatorTab(), let stopped = tab.stoppedOn {
            return "The Operator " + stopped.reason(now: ports.now(), agent: tab.agent.agentKind ?? workspace.state.operatorSession?.agent ?? .operatorAgent) + "."
        }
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
        guard await prepareSecurity(retryFailures: true) else { throw ActionUnavailable("The Operator’s version or security policy could not be checked. Retry after correcting its session issue.") }
        chosen = true; defer { chosen = false }
        await keeper.ensure(allowPaused: true, reopen: true, chose: true)
        guard workspace.state.operatorSession?.window == nil else { return }
        throw ActionUnavailable(log.issues.current.first { $0.source == .session }?.text ?? "The Operator’s chat couldn’t open.")
    }

    private func open(_ session: OperatorSession) async throws -> String {
        guard context.running(), let daemon = daemon() else { throw ActionUnavailable("The helper is unavailable.") }
        let agent = session.agent
        let minimum = agent.harness.operatorMinimumVersion?.description ?? "a supported version"
        guard !context.profile().model.isEmpty, ports.installedAgents().contains(agent) else {
            versionCompatible = false
            throw ActionUnavailable("Opening the Operator needs a configured model and \(agent.displayName) \(minimum) or newer.")
        }
        try await checkedVersion(for: agent, retryFailures: true)
        guard context.running(), !Task.isCancelled, workspace.state.operatorSession?.id == session.id,
              workspace.state.operatorSession?.generation == session.generation else { throw ActionUnavailable("The Operator session changed.") }
        let runtime = ports.clientRuntime, operatorResources = ports.operatorResources
        let home = ports.home, config = ports.harnessConfig, profile = OperatorProfileStore.saved(ports.preferences) ?? context.profile()
        let prepared = try await BackgroundWork.run {
            guard let runtime = runtime() else { throw ActionUnavailable("AiTerm’s Python client is unavailable.") }
            return try OperatorLaunch.prepare(session: session, profile: profile, runtime: runtime, home: home,
                                              config: config, resources: operatorResources(), resuming: session.conversation, agent: agent)
        }
        guard context.running(), workspace.state.operatorSession?.id == session.id, workspace.state.operatorSession?.generation == session.generation else { throw ActionUnavailable("The Operator session changed.") }
        try await daemon.registerOperator(operatorId: session.id.uuidString, token: prepared.token, generation: session.generation)
        let actual = try await daemon.sessions()
        guard context.running(), workspace.state.operatorSession?.generation == session.generation else { throw ActionUnavailable("The Operator session changed.") }
        let window: String
        if let existing = actual.first(where: { $0.taskUUID == session.id && $0.agent == agent.session }) {
            guard session.launchPolicy == OperatorLaunch.userDecisionPolicy else {
                workspace.mutate { $0.operatorSession?.window = existing.windowId; $0.operatorSession?.lifecycle = .closing(then: .renew) }
                workspace.flush()
                throw ActionUnavailable("The existing Operator was not launched with the current approval gate. Its session must renew.")
            }
            window = existing.windowId
        } else {
            // The keeper found you paused before it prepared the chat; typing resumed since then, or while a worker's window
            // had the Operator's one window turn, holds the window too. Waiting for the turn is short: no window waits for
            // your pause while it holds it.
            let pause = ports.pause
            window = try await pause.turn.take {
                // Read in the turn: you may have chosen the chat while this open waited for it (`chosenMeanwhile`).
                guard self.chosen || self.keeper.chosenMeanwhile || pause.isQuiet else { throw OperatorOpenDeferred() }
                self.context.launching(session.generation, session.conversation == nil)
                let opening = try await daemon.createTaskWindow(taskId: session.id.uuidString, cwd: prepared.folder.path, title: "Operator", agentCommand: prepared.command, frame: frame(), background: true)
                guard opening.commandError == nil else { throw ActionUnavailable(opening.commandError!) }
                guard self.workspace.state.operatorSession?.id == session.id, self.workspace.state.operatorSession?.generation == session.generation else {
                    throw ActionUnavailable("The Operator session changed while its window opened.")
                }
                self.workspace.mutate { $0.operatorSession?.launchPolicy = OperatorLaunch.userDecisionPolicy }
                guard self.workspace.flush() else { throw ActionUnavailable("The Operator’s launch policy could not be saved.") }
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
