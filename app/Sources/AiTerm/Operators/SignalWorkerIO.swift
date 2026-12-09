import Foundation
import AiTermCore

/// Native worker effects. Every await is followed by the saved stage's authority check; a
/// daemon delivery independently checks the live process, prompt and ownership.
@MainActor final class SignalWorkerIO {
    /// Thrown by `launch` when a companion tab starts live work during the pause wait: `StageRunner` leaves the
    /// stage in `.launching` to retry automatically once that work finishes, rather than marking it `.blocked`.
    struct LaunchDeferred: Error {}
    let workspace: WorkspaceStore, live: LiveSessions, work: WorkInFlight, ports: OperatorPorts
    let daemon: @MainActor () -> (any DaemonCommands)?
    let frame: @MainActor () -> Frame
    let transcripts: TranscriptLocator
    /// The tasks an Operator effect runs on. `launch`, `message` and `openTab` run under their caller's claim.
    let effects: OperatorInFlight
    private(set) var replies: [UUID: [String: WorkerTranscript.Reply]] = [:]
    /// The conversation each worker tab's transcript was last read in since AiTerm started, by task and tab. `replies`
    /// starts empty at launch, so until a tab is read a missing question there says nothing (`questionUnread`).
    private var read: [UUID: [String: String]] = [:]
    /// Report IDs accepted during this running launch of AiTerm. Unsettled reports from a previous launch
    /// (AiTerm quit before turn end) are never resurrected across restart because no decision could bind them
    /// and offline turns may have completed since.
    private var liveReportIds: Set<String> = []
    /// Report IDs verified during this running launch (either accepted live via `recordReport` or validated
    /// against the on-disk transcript by `refreshTurns()`). Persisted settled reports stay unverified (`.unknown`)
    /// after restart until `refreshTurns()` checks their transcript anchor, so an obsolete decision can never
    /// become approvable on the initial `sessions.snapshot`.
    private var verifiedReportIds: Set<String> = []
    /// Monotonic per-session turn-boundary counter incremented on every observed `turnEnded -> working`
    /// edge in `handleLiveSessionsChanged()`, preventing an in-flight async `receiveReport` from attaching
    /// a prior turn's report to a new turn.
    private var sessionTurnEpoch: [String: Int] = [:]
    private var sessionWasTurnEnded: [String: Bool] = [:]
    /// Monotonic arrival/invalidation sequence per `(taskId, tabName)` incremented synchronously before
    /// awaiting background reads in `receiveReport(_:)` and whenever a report is cleared or superseded,
    /// so an older out-of-order completion can never overwrite a newer report or cleared turn.
    private var reportArrivalSequence: [UUID: [String: Int]] = [:]
    /// The tasks the last `refreshTurns` saw with live work; one that has none at the next gets a `worker_ended` wake.
    private var awaitingLiveWork: Set<UUID> = []
    /// First time this launch observed each uncorroborated `agy` session, so restart grace does not exempt a worker
    /// stuck at sign-in (or missing its status-line shim) from `failedOpening` forever.
    private var uncorroboratedSince: [String: Date] = [:]
    var enabled: @MainActor () -> Bool = { true }
    var additionalContext: @MainActor (TaskItem) async throws -> String = { _ in "" }
    var onBlocked: @MainActor (UUID) -> Void = { _ in }
    var onTurn: (UUID) -> Void = { _ in }
    /// Fired on the live session-event edge when an unsettled MCP report's turn finishes, so the
    /// controller reconciles and anchors its transcript fingerprint right away instead of waiting for the tick.
    var onReportSettled: @MainActor () -> Void = {}
    /// Runs a launch's wait for your pause (`PauseGate`) under `words`, so the Operator's row says it is waiting.
    var whilePausing: @MainActor (_ words: String, _ wait: @MainActor () async -> Void) async -> Void = { _, wait in await wait() }
    init(workspace: WorkspaceStore, live: LiveSessions, work: WorkInFlight, ports: OperatorPorts,
         daemon: @escaping @MainActor () -> (any DaemonCommands)?, frame: @escaping @MainActor () -> Frame,
         effects: OperatorInFlight = OperatorInFlight()) {
        self.workspace = workspace; self.live = live; self.work = work; self.ports = ports; self.daemon = daemon; self.frame = frame
        self.effects = effects
        transcripts = TranscriptLocator(home: ports.home, config: ports.harnessConfig)
    }
    /// Whether `id`'s workers are at work, asking, paused, stopped or owe a reply. It changes nothing.
    func busy(_ id: UUID) -> Bool {
        guard let task = workspace.state.signalItem(id: id) else { return false }
        // StageRunner saves its intent before prepare/launch. Only a sent launch can be
        // waiting for its first hook; treating the intent as live work would prevent that RPC.
        let launchNotSent = task.signalTask.map {
            $0.phase == .launching && $0.launch?.openedAt == nil && $0.pendingReplies?["main"] == nil
        } ?? false
        let tabs = task.workerTabs(in: live.sessions, now: ports.now()).map {
            launchNotSent && $0.key == nil ? $0.asListed : $0
        }
        return hasLiveWork(task) || workspace.state.currentOperatorQuestions.contains { $0.task == id }
            || workspace.state.operatorSession?.pausedWorkers?.contains { $0.task == id } == true
            || (task.signalTask?.phase.isActive == true && !(task.signalTask?.pendingReplies?.isEmpty ?? true))
            || tabs.contains { (task.signalTask?.phase.isActive == true || $0.session?.agent.agentKind != nil) && ($0.isStillAtWork || $0.status == .needsInput) }
            || (task.signalTask?.phase == .working && tabs.contains { $0.session?.stoppedOn != nil })
            || (task.signalTask?.phase == .working && tabs.contains { tab in
                guard tab.status?.turnEnded == true else { return false }
                let text = (activeReport(for: task, tab: tab.reference.name, worker: tab)
                    ?? persistedUnverifiedReport(for: task, tab: tab.reference.name, worker: tab))?.text
                    ?? replies[id]?[tab.reference.name]?.text
                return text.map { WorkerTurn.endsWithQuestion($0) } == true
            })
    }
    /// Whether a tab of `task` is at work, asking, or left work running. A person's additional tab need not have an
    /// Operator tab key: it still owns live work in this task, and must finish before a signal starts, merges or cleans
    /// up a stage. A helper (`TaskItem.isHelper`) does not.
    private func hasLiveWork(_ task: TaskItem, ignoring ignoredSessionId: String? = nil) -> Bool {
        live.sessions.contains { session in
            session.sessionId != ignoredSessionId && session.taskUUID == task.id && !task.isHelper(session)
                && (session.state == .working || session.state == .needsInput || session.holdsTurn
                    || session.isUncorroborated)
        }
    }
    /// Whether the task's main worker is listed: a live agent in its first tab, not only the placeholder
    /// `workerTab` always gives.
    func hasMainWorker(_ task: TaskItem) -> Bool { task.firstWorker(in: live.sessions) != nil }
    func question(_ id: UUID, tab: String) -> QuestionRounds.Question? {
        guard let asked = asking(id, tab: tab),
              let reply = activeReport(for: asked.task, tab: tab, worker: asked.worker).map(Self.transcriptReply)
                ?? replies[id]?[tab],
              WorkerTurn.endsWithQuestion(reply.text) else { return nil }
        return .init(session: asked.session.sessionId, tab: tab, text: WorkerTurn.question(reply.text), message: reply.text,
                     conversation: asked.worker.conversation, fingerprint: reply.fingerprint)
    }
    /// Whether `tab` may be asking a question this launch has not read yet: it stands as `question` needs, and its
    /// conversation's transcript has not been read since AiTerm started — or it is an uncorroborated restarted
    /// Antigravity worker with a saved conversation whose state is not yet known. A tab with no conversation has no
    /// transcript to wait for.
    func questionUnread(_ id: UUID, tab: String) -> Bool {
        if let task = workspace.state.task(id: id), task.signalTask?.pendingReplies?[tab] == nil,
           task.signalTask?.phase == .working,
           let worker = task.workerTab(tab, in: live.sessions),
           worker.session?.isUncorroborated == true, worker.conversation != nil {
            return true
        }
        guard let asked = asking(id, tab: tab) else { return false }
        if activeReport(for: asked.task, tab: tab, worker: asked.worker) != nil { return false }
        guard let conversation = asked.worker.conversation else { return false }
        return read[id]?[tab] != conversation
    }
    /// The worker tab `tab` names while it can ask: no reply pending, its stage working, its turn ended with nothing holding it and not stopped.
    private func asking(_ id: UUID, tab: String) -> (task: TaskItem, worker: WorkerTab, session: SessionInfo)? {
        guard let task = workspace.state.task(id: id), task.signalTask?.pendingReplies?[tab] == nil, task.signalTask?.phase == .working,
              let worker = task.workerTab(tab, in: live.sessions), worker.status?.turnEnded == true, !worker.isStillAtWork,
              let session = worker.session, session.stoppedOn == nil else { return nil }
        return (task, worker, session)
    }
    /// A message intent temporarily hides the question. It may preserve this exact question's
    /// binding while delivery awaits I/O, but never a replacement worker or a changed transcript.
    func stillAnswering(_ id: UUID, question: QuestionRounds.Question) -> Bool {
        guard let task = workspace.state.task(id: id), let worker = task.workerTab(question.tab, in: live.sessions),
              worker.session?.sessionId == question.session, worker.conversation == question.conversation else { return false }
        if let pending = task.signalTask?.pendingReplies?[question.tab] {
            let currentFingerprint = activeReport(for: task, tab: question.tab, worker: worker)?.fingerprint
                ?? replies[id]?[question.tab]?.fingerprint
            return pending.fingerprint == question.identity && currentFingerprint == question.identity
        }
        return self.question(id, tab: question.tab) == question
    }
    /// Reads the worker conversation's current transcript fingerprint off `@MainActor`, then records
    /// the validated `/worker` MCP report onto `SignalTask.workerReports` after re-checking live authority
    /// and verifying no turn boundary (`turnEnded -> working`) occurred while the read was in flight.
    @discardableResult
    func receiveReport(_ report: WorkerReport, afterBaselineRead: (@MainActor () -> Void)? = nil) async -> Bool {
        guard enabled(), workspace.canChangeWorkspace,
              let taskId = UUID(uuidString: report.taskId),
              let task = workspace.state.task(id: taskId),
              let record = task.signalTask, record.needsWorkerReads, let claim = SignalClaim(task) else { return false }
        let tabName: String
        if let tabKey = report.tabKey {
            guard let extra = WorkerTab.key(fromDaemonKey: tabKey), !extra.isEmpty else { return false }
            tabName = extra
        } else {
            tabName = WorkerTab.firstKey
        }
        guard let worker = task.workerTab(tabName, in: live.sessions),
              let session = worker.session, session.sessionId == report.sessionId,
              session.stoppedOn == nil else { return false }
        if let reported = report.conversationId, let liveConversation = session.conversationId, reported != liveConversation {
            return false
        }
        let sessionId = session.sessionId
        let startedTurnEnded = worker.status?.turnEnded == true && !worker.isStillAtWork
        if startedTurnEnded { sessionWasTurnEnded[sessionId] = true }
        let startEpoch = sessionTurnEpoch[sessionId] ?? 0
        let arrivalSeq = (reportArrivalSequence[taskId]?[tabName] ?? 0) + 1
        reportArrivalSequence[taskId, default: [:]][tabName] = arrivalSeq
        let conversation = report.conversationId ?? worker.conversation
        let baseline: String
        if let conversation {
            let locator = transcripts, agent = worker.agent
            let disk = await BackgroundWork.run { locator.lastReply(agent: agent, conversation: conversation)?.fingerprint }
            baseline = disk ?? record.pendingReplies?[tabName]?.fingerprint ?? ""
        } else {
            baseline = record.pendingReplies?[tabName]?.fingerprint ?? ""
        }
        afterBaselineRead?()
        guard reportArrivalSequence[taskId]?[tabName] == arrivalSeq,
              claim.holds(in: workspace.state),
              (sessionTurnEpoch[sessionId] ?? 0) == startEpoch,
              let latestTask = workspace.state.task(id: taskId),
              let latestWorker = latestTask.workerTab(tabName, in: live.sessions),
              !(startedTurnEnded && hasRestartedWork(latestWorker)) else { return false }
        return recordReport(report, baselineOverride: baseline)
    }
    /// Records a validated `/worker` MCP report onto `SignalTask.workerReports` and mirrors it in memory.
    /// Persisted before waking the Operator so exact fingerprints survive app and daemon restarts.
    @discardableResult
    func recordReport(_ report: WorkerReport, baselineOverride: String? = nil) -> Bool {
        guard enabled(), workspace.canChangeWorkspace,
              let taskId = UUID(uuidString: report.taskId),
              let task = workspace.state.task(id: taskId),
              let record = task.signalTask, record.needsWorkerReads, SignalClaim(task) != nil else { return false }
        let tabName: String
        if let tabKey = report.tabKey {
            guard let extra = WorkerTab.key(fromDaemonKey: tabKey), !extra.isEmpty else { return false }
            tabName = extra
        } else {
            tabName = WorkerTab.firstKey
        }
        guard let worker = task.workerTab(tabName, in: live.sessions),
              let session = worker.session, session.sessionId == report.sessionId,
              session.stoppedOn == nil else { return false }
        if let reported = report.conversationId, let liveConversation = session.conversationId, reported != liveConversation {
            return false
        }
        guard let text = Self.formattedReportText(report) else { return false }
        let conversation = report.conversationId ?? worker.conversation
        let settled = worker.status?.turnEnded == true && !worker.isStillAtWork
        let baseline = baselineOverride
            ?? conversation.flatMap { transcripts.lastReply(agent: worker.agent, conversation: $0)?.fingerprint }
            ?? record.pendingReplies?[tabName]?.fingerprint
            ?? ""
        let saved = SavedWorkerReport(
            reportId: report.reportId,
            sessionId: report.sessionId,
            conversationId: conversation,
            text: text,
            fingerprint: report.fingerprint,
            settled: settled,
            baselineTranscriptFingerprint: baseline
        )
        workspace.mutate { state in
            state.updateSignalTask(taskId) { taskRecord in
                if taskRecord.workerReports == nil { taskRecord.workerReports = [:] }
                taskRecord.workerReports?[tabName] = saved
                if let pending = taskRecord.pendingReplies?[tabName], pending.fingerprint != saved.fingerprint {
                    taskRecord.pendingReplies?.removeValue(forKey: tabName)
                    if taskRecord.pendingReplies?.isEmpty == true { taskRecord.pendingReplies = nil }
                }
            }
        }
        guard workspace.flush() else { return false }
        if baselineOverride == nil {
            reportArrivalSequence[taskId, default: [:]][tabName, default: 0] += 1
        }
        liveReportIds.insert(saved.reportId)
        verifiedReportIds.insert(saved.reportId)
        replies[taskId, default: [:]][tabName] = Self.transcriptReply(saved)
        if let conversation {
            read[taskId, default: [:]][tabName] = conversation
        }
        onTurn(taskId)
        return true
    }
    private static func formattedReportText(_ report: WorkerReport) -> String? {
        let trimmed = report.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch report.kind {
        case .summary:
            return trimmed
        case .question:
            let hasMarker = trimmed.range(of: #"^question(?:\*\*)?\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil
            var body = hasMarker ? trimmed : "Question: " + trimmed
            let choices = (report.choices ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !choices.isEmpty {
                body += "\n" + choices.map { "- \($0)" }.joined(separator: "\n")
            }
            return body
        }
    }
    private static func transcriptReply(_ saved: SavedWorkerReport) -> WorkerTranscript.Reply {
        WorkerTranscript.Reply(text: saved.text, identity: saved.fingerprint.hashValue, fingerprint: saved.fingerprint)
    }
    private func matches(_ saved: SavedWorkerReport, worker: WorkerTab) -> Bool {
        guard let session = worker.session, session.sessionId == saved.sessionId, session.stoppedOn == nil else { return false }
        if let savedConversation = saved.conversationId, let workerConversation = worker.conversation,
           savedConversation != workerConversation {
            return false
        }
        return true
    }
    private func hasRestartedWork(_ worker: WorkerTab) -> Bool {
        // Uncorroborated restarted tabs (e.g. Antigravity before its first /statusline/agy post) must wait
        // for corroboration rather than deleting a persisted report.
        worker.status == .working || !worker.background.isEmpty
    }
    /// A settled report loaded from disk whose conversation transcript has not yet been validated by
    /// `refreshTurns()` in this launch: keeps `busy()` true and lets `read()` validate it directly, while
    /// `activeReport` withholds it from `question()` so `questionUnread()` holds decisions as `.unknown`.
    private func persistedUnverifiedReport(for task: TaskItem, tab: String, worker: WorkerTab) -> SavedWorkerReport? {
        guard let saved = task.signalTask?.workerReports?[tab], matches(saved, worker: worker),
              saved.settled, !hasRestartedWork(worker), worker.conversation != nil,
              !verifiedReportIds.contains(saved.reportId) else { return nil }
        return saved
    }
    private func activeReport(for task: TaskItem, tab: String, worker: WorkerTab) -> SavedWorkerReport? {
        guard let saved = task.signalTask?.workerReports?[tab], matches(saved, worker: worker) else { return nil }
        if !saved.settled && !liveReportIds.contains(saved.reportId) { return nil }
        if saved.settled && hasRestartedWork(worker) { return nil }
        if saved.settled && worker.conversation != nil && !verifiedReportIds.contains(saved.reportId) { return nil }
        return saved
    }
    /// Drops any settled MCP report whose worker tab just resumed working (or changed session/conversation),
    /// drops unsettled reports left over from a previous launch, and notifies when an unsettled live report's
    /// turn ends so we anchor its closing transcript right away.
    @discardableResult
    func handleLiveSessionsChanged() -> Bool {
        let liveIds = Set(live.sessions.map(\.sessionId))
        sessionTurnEpoch = sessionTurnEpoch.filter { liveIds.contains($0.key) }
        sessionWasTurnEnded = sessionWasTurnEnded.filter { liveIds.contains($0.key) }
        for session in live.sessions {
            let ended = session.state.turnEnded && !session.holdsTurn && !session.isUncorroborated
            let restarted = session.state == .working || session.holdsTurn
            if sessionWasTurnEnded[session.sessionId] == true && restarted {
                sessionTurnEpoch[session.sessionId, default: 0] += 1
            }
            if ended {
                sessionWasTurnEnded[session.sessionId] = true
            } else if restarted {
                sessionWasTurnEnded[session.sessionId] = false
            }
        }
        guard enabled(), workspace.canChangeWorkspace else { return false }
        var clearedAny = false
        var settledAny = false
        for task in workspace.state.tasks where task.signalTask?.needsWorkerReads == true {
            guard let reports = task.signalTask?.workerReports, !reports.isEmpty else { continue }
            for (tab, saved) in reports {
                guard let worker = task.workerTab(tab, in: live.sessions), worker.session != nil else { continue }
                let staleUnsettled = !saved.settled && !liveReportIds.contains(saved.reportId)
                let restartedWork = saved.settled && hasRestartedWork(worker)
                if !matches(saved, worker: worker) || staleUnsettled || restartedWork {
                    clearWorkerReport(taskId: task.id, tab: tab)
                    clearedAny = true
                } else if !saved.settled && worker.status?.turnEnded == true && !worker.isStillAtWork {
                    var updated = saved
                    updated.settled = true
                    if updated.conversationId == nil, let conversation = worker.conversation {
                        updated.conversationId = conversation
                    }
                    let settledReport = updated
                    workspace.mutate { $0.updateSignalTask(task.id) { record in
                        record.workerReports?[tab] = settledReport
                    } }
                    workspace.flush()
                    onTurn(task.id)
                    settledAny = true
                }
            }
        }
        if settledAny { onReportSettled() }
        return clearedAny
    }
    private func clearWorkerReport(taskId: UUID, tab: String) {
        reportArrivalSequence[taskId, default: [:]][tab, default: 0] += 1
        let hadSaved = workspace.state.task(id: taskId)?.signalTask?.workerReports?[tab] != nil
        if hadSaved {
            workspace.mutate { $0.updateSignalTask(taskId) { record in
                record.workerReports?.removeValue(forKey: tab)
                if record.workerReports?.isEmpty == true { record.workerReports = nil }
            } }
            workspace.flush()
        }
        replies[taskId]?[tab] = nil
    }
    private func rememberConversation(_ conversation: String?, taskId: UUID, key: String, agent: AgentKind) {
        guard let conversation else { return }
        workspace.mutate { $0.updateSignalItem(taskId) { value in
            if key == WorkerTab.firstKey {
                let saved = TaskConversation(agent: agent, id: conversation)
                if !value.conversations.contains(saved) { value.conversations.insert(saved, at: 0) }
            } else if let index = value.signalTask?.extraTabs.firstIndex(where: { $0.key == key }) {
                value.signalTask?.extraTabs[index].conversation = conversation
            }
        } }
    }
    /// A saved intent may already have opened its worker before a reply was lost. A tagged tab
    /// running the planned agent is adopted without repeating its prompt.
    func recoverLaunches() {
        guard enabled(), workspace.canChangeWorkspace else { return }
        for task in workspace.state.tasks {
            guard !effects.holds(task.id), SignalClaim(task) != nil,
                  let record = task.signalTask, let launch = record.launch, launch.workerPending == true,
                  launch.openedAt == nil, record.phase == .launching || record.phase == .blocked,
                  live.sessions.contains(where: { $0.taskUUID == task.id && !task.isHelper($0) }) else { continue }
            if let worker = task.firstWorker(in: live.sessions), worker.agent.agentKind == task.agent {
                guard let adopted = try? SignalTransitions.apply(.adopted, to: record, at: ports.now()) else { continue }
                workspace.mutate { $0.updateSignalItem(task.id) { value in
                    value.windowId = worker.windowId
                    value.signalTask = adopted
                    if let conversation = worker.conversationId {
                        let saved = TaskConversation(agent: task.agent, id: conversation)
                        if !value.conversations.contains(saved) { value.conversations.insert(saved, at: 0) }
                    }
                } }
            } else if let blocked = try? SignalTransitions.apply(
                .launchFailed("A terminal is already open from an interrupted launch. Inspect it before resuming this stage."), to: record, at: ports.now()) {
                workspace.mutate { $0.updateSignalTask(task.id) { $0 = blocked } }
                onBlocked(task.id)
            }
            workspace.flush()
        }
    }
    /// The tick's worker reads. Unkeyed companion tabs have no transcript the Operator owns, but a task whose live work
    /// the last tick saw and this one does not is woken, so a stage that waited on that work moves on.
    func refreshTurns() async {
        let tasks = workspace.state.tasks.filter { $0.signalTask?.needsWorkerReads == true }
        let ids = Set(tasks.map(\.id))
        let liveWork = Set(tasks.filter { hasLiveWork($0) }.map(\.id))
        let ended = awaitingLiveWork.intersection(ids).subtracting(liveWork)
        awaitingLiveWork = liveWork
        for id in ended { onTurn(id) }
        let uncorroboratedIds = Set(live.sessions.filter(\.isUncorroborated).map(\.sessionId))
        uncorroboratedSince = uncorroboratedSince.filter { uncorroboratedIds.contains($0.key) }
        for sid in uncorroboratedIds where uncorroboratedSince[sid] == nil {
            uncorroboratedSince[sid] = ports.now()
        }
        for task in tasks {
            guard let claim = SignalClaim(task) else { continue }
            let workers = task.workerTabs(in: live.sessions)
            let failedOpening = task.signalTask?.pendingReplies?.contains { key, pending in
                guard ports.now().timeIntervalSince(pending.at) >= OperatorTiming.openingGrace else { return false }
                let worker = workers.first { $0.reference.name == key }
                // A live CLI may legitimately work longer than the opening grace period. An uncorroborated
                // restarted Antigravity tab gets one openingGrace window from when this run first observed it,
                // so a restart with an already-overdue pending launch is not falsely blocked, while a worker
                // stuck at sign-in or without a status-line shim still blocks once that window passes.
                let awaitingCorroboration = worker?.session.map { session in
                    session.isUncorroborated
                        && ports.now().timeIntervalSince(uncorroboratedSince[session.sessionId] ?? ports.now()) < OperatorTiming.openingGrace
                } ?? false
                return worker?.session?.agent.agentKind == nil || (worker?.conversation == nil && !awaitingCorroboration)
            } == true
            if failedOpening {
                workspace.mutate { $0.updateSignalTask(task.id) { record in
                    record.workerReports = nil
                    if let next = try? SignalTransitions.apply(.block("Its worker did not start after its saved launch. Inspect its window before resuming."),
                                                               to: record, at: ports.now()) {
                        record = next
                    }
                } }
                replies[task.id] = nil; read[task.id] = nil; workspace.flush(); onBlocked(task.id); continue
            }
            for worker in workers {
                let key = worker.reference.name
                if let saved = workspace.state.task(id: task.id)?.signalTask?.workerReports?[key],
                   worker.session != nil {
                    let staleUnsettled = !saved.settled && !liveReportIds.contains(saved.reportId)
                    let restartedWork = saved.settled && hasRestartedWork(worker)
                    if !matches(saved, worker: worker) || staleUnsettled || restartedWork {
                        clearWorkerReport(taskId: task.id, tab: key)
                    }
                }
                guard let session = worker.session, worker.status?.turnEnded == true, !worker.isStillAtWork else { continue }
                if let stopped = session.stoppedOn {
                    workspace.mutate { state in
                        state.updateSignalTask(task.id) { record in
                            record.workerReports = nil
                            if let next = try? SignalTransitions.apply(.block("Its worker " + stopped.reason(now: ports.now(), agent: session.agent.agentKind ?? .errorReportingDefault) + "."), to: record, at: ports.now()) {
                                record = next
                            }
                        }
                    }
                    replies[task.id] = nil; read[task.id] = nil; workspace.flush(); onBlocked(task.id); break
                }
                if var saved = workspace.state.task(id: task.id)?.signalTask?.workerReports?[key],
                   matches(saved, worker: worker) {
                    let currentTranscript: WorkerTranscript.Reply?
                    if let conversation = worker.conversation {
                        let locator = transcripts, agent = worker.agent
                        currentTranscript = await BackgroundWork.run { locator.lastReply(agent: agent, conversation: conversation) }
                        guard claim.holds(in: workspace.state),
                              let refreshed = workspace.state.task(id: task.id)?.signalTask?.workerReports?[key],
                              refreshed.reportId == saved.reportId,
                              let latest = workspace.state.task(id: task.id)?.workerTab(key, in: live.sessions),
                              matches(refreshed, worker: latest),
                              latest.status?.turnEnded == true, !latest.isStillAtWork else { continue }
                        saved = refreshed
                    } else {
                        currentTranscript = nil
                    }
                    let observedFingerprint = currentTranscript?.fingerprint ?? ""
                    let inLiveLaunch = liveReportIds.contains(saved.reportId)
                    let baseline = saved.baselineTranscriptFingerprint ?? ""
                    let isStale: Bool
                    if !saved.settled && !inLiveLaunch {
                        isStale = true
                    } else if saved.settled, let anchored = saved.transcriptFingerprint {
                        isStale = anchored != observedFingerprint
                    } else if saved.settled, !inLiveLaunch {
                        isStale = observedFingerprint != baseline
                    } else {
                        isStale = false
                    }
                    if isStale {
                        // Another turn completed (between reconcile ticks or while AiTerm was closed)
                        // without MCP reporting: drop the stale report and fall through to the transcript.
                        clearWorkerReport(taskId: task.id, tab: key)
                    } else {
                        verifiedReportIds.insert(saved.reportId)
                        var changed = false
                        let wasSettled = saved.settled
                        if !saved.settled {
                            saved.settled = true
                            changed = true
                        }
                        if saved.transcriptFingerprint == nil, worker.conversation != nil, observedFingerprint != baseline {
                            saved.transcriptFingerprint = observedFingerprint
                            changed = true
                        }
                        if saved.conversationId == nil, let conversation = worker.conversation {
                            saved.conversationId = conversation
                            changed = true
                        }
                        let pending = workspace.state.task(id: task.id)?.signalTask?.pendingReplies?[key]
                        let clearPending = pending != nil && pending?.fingerprint != saved.fingerprint
                        if changed || clearPending {
                            let updated = saved
                            workspace.mutate { $0.updateSignalTask(task.id) { record in
                                record.workerReports?[key] = updated
                                if clearPending {
                                    record.pendingReplies?.removeValue(forKey: key)
                                    if record.pendingReplies?.isEmpty == true { record.pendingReplies = nil }
                                }
                            } }
                            workspace.flush()
                        }
                        if let conversation = worker.conversation {
                            read[task.id, default: [:]][key] = conversation
                        }
                        let reply = Self.transcriptReply(saved)
                        let replyChanged = replies[task.id]?[key]?.fingerprint != reply.fingerprint
                        replies[task.id, default: [:]][key] = reply
                        if (!wasSettled || replyChanged) && !ended.contains(task.id) {
                            onTurn(task.id)
                        }
                        rememberConversation(session.conversationId, taskId: task.id, key: key, agent: worker.agent)
                        continue
                    }
                }
                guard let conversation = worker.conversation else { continue }
                let locator = transcripts, agent = worker.agent
                let reply = await BackgroundWork.run { locator.lastReply(agent: agent, conversation: conversation) }
                guard claim.holds(in: workspace.state),
                      workspace.state.task(id: task.id)?.signalTask?.workerReports?[key] == nil,
                      let latest = workspace.state.task(id: task.id)?.workerTab(key, in: live.sessions),
                      latest.conversation == conversation, latest.status?.turnEnded == true, !latest.isStillAtWork else { continue }
                let pending = workspace.state.task(id: task.id)?.signalTask?.pendingReplies?[key]
                if let pending {
                    if let reply, reply.fingerprint != pending.fingerprint {
                        workspace.mutate { $0.updateSignalTask(task.id) { $0.pendingReplies?[key] = nil } }
                    } else if ports.now().timeIntervalSince(pending.at) >= OperatorTiming.openingGrace {
                        workspace.mutate { $0.updateSignalTask(task.id) { record in
                            if let next = try? SignalTransitions.apply(.block("Its worker has not replied to the saved message. Inspect its window before resuming."),
                                                                       to: record, at: ports.now()) { record = next }
                        } }
                    } else { continue }
                }
                // Recorded with the reply, before anything this pass wakes reads the question.
                read[task.id, default: [:]][key] = conversation
                if let reply, replies[task.id]?[key]?.fingerprint != reply.fingerprint {
                    replies[task.id, default: [:]][key] = reply
                    onTurn(task.id)
                }
                rememberConversation(session.conversationId, taskId: task.id, key: key, agent: worker.agent)
            }
        }
        replies = replies.filter { ids.contains($0.key) }
        read = read.filter { ids.contains($0.key) }
    }
    /// Whether the Operator may still act on `task` as it read it: running, and its claim on the task allowed.
    func allows(_ task: TaskItem) -> Bool {
        enabled() && SignalClaim(task)?.allows(in: workspace) == true
    }
    private func require(_ task: TaskItem) throws -> SignalClaim {
        guard allows(task), let claim = SignalClaim(task) else {
            throw ActionUnavailable("The task changed hands or the Operator is paused.")
        }
        return claim
    }
    /// `saving` changes the stage in the same saved change that marks the launch's reply pending.
    func launch(_ task: TaskItem, prompt: String, saving: @escaping (inout SignalTask) -> Void = { _ in }) async throws -> String {
        _ = try require(task)
        guard let daemon = daemon(), task.hasCheckout,
              let token = work.begin(.opening, onTask: task.id) else { throw ActionUnavailable("Its worker cannot open now.") }
        defer { work.end(token) }
        try await checkDelivery(for: task, agent: task.agent)
        try await checkSessionBundle(for: task, agent: task.agent)
        let fullPrompt = prompt + (try await additionalContext(task))
        _ = try require(task)
        let previous = task.firstWorker(in: live.sessions)
        // A new window waits for your pause before the worker it replaces closes, so the task is not left without
        // one for as long as you type.
        var waited = opensWindow(task, replacing: previous) ? try await waitForPause(task) : false
        guard !hasLiveWork(task, ignoring: previous?.sessionId) else { throw LaunchDeferred() }
        var conversation = task.firstWorkerConversation?.id
        if let previous {
            guard previous.state.turnEnded, !previous.holdsTurn, let old = previous.conversationId else { throw ActionUnavailable("Wait for this worker to end its turn before continuing it.") }
            conversation = previous.agent.agentKind == task.agent ? old : nil
            try await daemon.setOwnership(sessionId: previous.sessionId, ownership: task.signalTask?.ownership ?? 0)
            _ = try require(task)
            let closed = try await daemon.closeIdle(sessionId: previous.sessionId, ownership: task.signalTask?.ownership ?? 0, conversation: old, owner: .task(task.id.uuidString))
            guard closed.result == .delivered else { throw ActionUnavailable(closed.reason ?? "The worker could not close safely.") }
            _ = try require(task)
        }
        let command = try await command(for: task, prompt: fullPrompt, slot: "main", conversation: conversation)
        _ = try require(task)
        let window = opensWindow(task, replacing: previous) ? nil : task.windowId
        let baseline = await replyBaseline(agent: task.agent, conversation: conversation)
        _ = try require(task)
        if let window {
            guard !hasLiveWork(task, ignoring: previous?.sessionId) else { throw LaunchDeferred() }
            try savePending(task, tab: "main", baseline: baseline, saving: saving)
            _ = try require(task)
            let opening = try await daemon.createTab(windowId: window, cwd: task.worktreePath, agentCommand: command, tabKey: nil, background: true)
            guard opening.commandError == nil else { throw ActionUnavailable(opening.commandError!) }
            replies[task.id]?["main"] = nil
            return window
        }
        // Again after the daemon's calls, the command and the transcript read, and once more inside the Operator's one
        // window turn (`WindowTurn`), with no await between that look and the window: typing resumed meanwhile, or while
        // another window had the turn, holds this one until your next pause. The pending reply is saved there, after the
        // waits, because one older than the opening grace blocks the task, which then counts from the open.
        let pause = ports.pause
        if try await waitForPause(task) { waited = true }
        while true {
            let restamp = waited
            let opened: String? = try await pause.turn.take {
                guard pause.isQuiet else { return nil }
                // Its turn may come after a pause of the Operator or a Take Over: nothing is saved for a launch it lost.
                _ = try require(task)
                guard !hasLiveWork(task, ignoring: previous?.sessionId) else { throw LaunchDeferred() }
                let at = ports.now()
                try savePending(task, tab: "main", baseline: baseline, saving: { record in
                    if restamp { record.launch?.requestedAt = at; record.launch?.workerPending = true }
                    saving(&record)
                })
                let opening = try await daemon.createTaskWindow(taskId: task.id.uuidString, cwd: task.worktreePath, title: task.title,
                                                                agentCommand: command, frame: frame(), background: true)
                guard opening.commandError == nil else { throw ActionUnavailable(opening.commandError!) }
                replies[task.id]?["main"] = nil
                return opening.id
            }
            if let opened { return opened }
            if try await waitForPause(task) { waited = true }
        }
    }
    /// Whether launching `task`'s worker opens a window: no live session besides the worker it replaces holds its window
    /// open for a tab. iTerm2 keeps a background tab in an open window unselected and behind; a new window it makes key.
    private func opensWindow(_ task: TaskItem, replacing previous: SessionInfo?) -> Bool {
        guard let window = task.windowId else { return true }
        return !live.sessions.contains { $0.windowId == window && $0.sessionId != previous?.sessionId }
    }
    /// Waits until you have paused (`PauseGate`), then requires the task again; whether it had to wait.
    ///
    /// The stage saved its worker as pending before the launch, for recovery to adopt a worker whose reply was lost.
    /// While it waits no worker is opening, and the one it replaces may still be open: recovery after a quit, a pause
    /// or a Take Over meanwhile would take that one for the new stage's and never send its prompt. So the wait is saved
    /// as not pending first, and the save just before the window opens marks it pending again.
    private func waitForPause(_ task: TaskItem) async throws -> Bool {
        guard !ports.pause.isQuiet else { return false }
        workspace.mutate { $0.updateSignalTask(task.id) { if $0.launch?.openedAt == nil { $0.launch?.workerPending = false } } }
        guard workspace.flush() else { throw ActionUnavailable("The launch couldn’t be saved as waiting for your pause.") }
        let pause = ports.pause
        // A task taken over, or an Operator paused, stops waiting at once: the launch holds the task until it ends.
        await whilePausing("waiting for your pause to open " + OperatorActivityTracker.name(task) + "’s worker") {
            await pause.quiet(while: { [weak self] in self?.allows(task) == true })
        }
        _ = try require(task)
        return true
    }
    private func command(for task: TaskItem, prompt: String, slot: String, conversation: String? = nil) async throws -> String {
        guard task.signalTask?.current.configuration.agents.contains(AgentChoice(agent: task.agent, model: task.model, reasoning: task.reasoning)) == true else {
            throw ActionUnavailable("This agent and model are not permitted by the task's signal.")
        }
        let git = ports.git, home = ports.home, executable = ports.workerGuardExecutable, bundles = ports.sessionBundles
        let clientRuntime = ports.clientRuntime
        let remote = workspace.state.project(id: task.projectId)?.remoteUrl
        return try await BackgroundWork.run {
            let workerMcp = clientRuntime().flatMap { runtime in
                runtime.isUsable ? WorkerMcpConfig(endpoint: HookEndpoint(home: home), runtime: runtime) : nil
            }
            return try WorkerGuardLaunch.workerCommand(task: task, prompt: prompt, resuming: conversation, slot: slot, remote: remote,
                                                       home: home, executable: executable, git: git, sessionBundles: bundles,
                                                       workerMcp: workerMcp)
        }
    }
    private func checkDelivery(for task: TaskItem, agent: AgentKind) async throws {
        guard ports.installedAgents().contains(agent), let daemon = daemon() else { throw ActionUnavailable("This worker's CLI is unavailable.") }
        let verdict = try await daemon.deliveryPolicy()[agent], versions = ports.installedVersions
        let installed = await BackgroundWork.run { versions([agent])[agent] }
        _ = try require(task)
        guard verdict?.policy == .auto, DeliveryCheck.covers(checked: verdict?.version, installed: installed) else {
            throw ActionUnavailable("\(agent.displayName) has not passed Messaging for its installed version. Run its check in Settings › Agents.")
        }
    }
    private func checkSessionBundle(for task: TaskItem, agent: AgentKind) async throws {
        let bundles = ports.sessionBundles
        let reason = await BackgroundWork.run { bundles.unreadyReason(for: agent) }
        _ = try require(task)
        if let reason {
            throw ActionUnavailable("\(agent.displayName): \(reason)")
        }
    }
    private func markPending(_ task: TaskItem, tab: String, agent: AgentKind, conversation: String?, workRequested: Bool = false,
                             saving: (inout SignalTask) -> Void = { _ in }) async throws {
        let baseline = await replyBaseline(agent: agent, conversation: conversation)
        _ = try require(task)
        try savePending(task, tab: tab, baseline: baseline, workRequested: workRequested, saving: saving)
    }
    /// The fingerprint of the conversation's last reply, which the pending reply waits to see change. `agent` is the one
    /// running in the tab: an extra tab may run another than its task's, and its transcript is found only under its own.
    private func replyBaseline(agent: AgentKind, conversation: String?) async -> String? {
        let locator = transcripts
        return await BackgroundWork.run { conversation.flatMap { locator.lastReply(agent: agent, conversation: $0)?.fingerprint } }
    }
    /// Saves the reply as pending, with no await: a launch saves it straight after its last wait for your pause.
    private func savePending(_ task: TaskItem, tab: String, baseline: String?, workRequested: Bool = false,
                             saving: (inout SignalTask) -> Void = { _ in }) throws {
        guard let current = workspace.state.task(id: task.id)?.signalTask else { throw ActionUnavailable("This task has no open worker.") }
        let next = workRequested ? try SignalTransitions.apply(.workRequested, to: current, at: ports.now()) : current
        workspace.mutate { $0.updateSignalTask(task.id) { record in
            record = next
            if record.pendingReplies == nil { record.pendingReplies = [:] }
            record.pendingReplies?[tab] = SignalWorkerReply(at: ports.now(), fingerprint: baseline)
            record.workerReports?.removeValue(forKey: tab)
            if record.workerReports?.isEmpty == true { record.workerReports = nil }
            saving(&record)
        } }
        guard workspace.flush() else { throw ActionUnavailable("The worker message intent could not be saved.") }
        reportArrivalSequence[task.id, default: [:]][tab, default: 0] += 1
    }
    /// The worker tab `tab` when it is idle, not holding its turn, and owes no reply yet.
    private func readyWorker(_ taskId: UUID, tab: String) -> (worker: WorkerTab, session: SessionInfo)? {
        guard let current = workspace.state.task(id: taskId), !(current.signalTask?.pendingReplies?.keys.contains(tab) ?? false),
              let worker = current.workerTab(tab, in: live.sessions), worker.status?.turnEnded == true, !worker.isStillAtWork,
              let session = worker.session else { return nil }
        return (worker, session)
    }
    /// `saving` changes the stage in the same saved change that marks the message's reply pending, before it is typed.
    func message(_ task: TaskItem, text: String, tab: String, allowed: @escaping @MainActor () -> Bool,
                 saving: @escaping (inout SignalTask) -> Void = { _ in }) async throws {
        _ = try require(task)
        guard allowed(), let initial = readyWorker(task.id, tab: tab), let daemon = daemon() else {
            throw ActionUnavailable("This worker is not idle and ready for a message.")
        }
        let session = initial.session
        try await daemon.setOwnership(sessionId: session.sessionId, ownership: task.signalTask?.ownership ?? 0)
        guard allowed(), let afterOwnership = readyWorker(task.id, tab: tab),
              afterOwnership.session.sessionId == session.sessionId else {
            throw ActionUnavailable("The task changed before delivery.")
        }
        let baseline = await replyBaseline(agent: afterOwnership.worker.agent, conversation: afterOwnership.worker.conversation)
        let claim = try require(task)
        guard allowed(), let beforeSave = readyWorker(task.id, tab: tab),
              beforeSave.session.sessionId == session.sessionId,
              beforeSave.worker.conversation == afterOwnership.worker.conversation else {
            throw ActionUnavailable("The task changed before delivery.")
        }
        let previousRecord = workspace.state.task(id: task.id)?.signalTask
        try savePending(task, tab: tab, baseline: baseline, workRequested: true, saving: saving)
        let savedPending = workspace.state.task(id: task.id)?.signalTask?.pendingReplies?[tab]
        let sent = try await daemon.deliver(sessionId: session.sessionId, text: text, ownership: task.signalTask?.ownership ?? 0,
                                            wake: false, requireIdle: true, worktree: task.worktreePath)
        if sent.result == .refused {
            // A clean refusal typed zero bytes: restore the pre-request stage fields, this tab's pending reply, and
            // retryable caller intent (e.g. handBackOwed) when the saved record is still ours and no concurrent
            // transition (such as a sibling block) moved the stage away from `.working`.
            if let previousRecord, claim.holds(in: workspace.state),
               workspace.state.task(id: task.id)?.signalTask?.pendingReplies?[tab] == savedPending {
                workspace.mutate { $0.updateSignalTask(task.id) { record in
                    if record.phase == .working && record.blockedReason == nil {
                        record.phase = previousRecord.phase
                        record.thenApplied = previousRecord.thenApplied
                        record.blockedReason = previousRecord.blockedReason
                    }
                    if let oldPending = previousRecord.pendingReplies?[tab] {
                        record.pendingReplies?[tab] = oldPending
                    } else {
                        record.pendingReplies?.removeValue(forKey: tab)
                        if record.pendingReplies?.isEmpty == true { record.pendingReplies = nil }
                    }
                    if let oldReport = previousRecord.workerReports?[tab] {
                        if record.workerReports == nil { record.workerReports = [:] }
                        record.workerReports?[tab] = oldReport
                    }
                    if let handBack = previousRecord.merge?.handBackOwed { record.merge?.handBackOwed = handBack }
                } }
                workspace.flush()
            }
            throw ActionUnavailable(sent.reason ?? "The message was not delivered.")
        }
        guard sent.result == .delivered else { throw ActionUnavailable(sent.reason ?? "The message was not delivered.") }
        replies[task.id]?[tab] = nil
    }
    func control(_ task: TaskItem, tab: String, text: String, resuming: Bool) async throws {
        guard enabled(), let claim = SignalClaim(task), claim.holds(in: workspace.state),
              let worker = task.workerTab(tab, in: live.sessions), worker.status != .needsInput,
              let session = worker.session, let daemon = daemon() else { throw ActionUnavailable("This worker cannot receive a note.") }
        try await daemon.setOwnership(sessionId: session.sessionId, ownership: claim.ownership)
        guard enabled(), claim.holds(in: workspace.state) else { throw ActionUnavailable("The task changed.") }
        if resuming { try await markPending(task, tab: tab, agent: worker.agent, conversation: worker.conversation) }
        let sent = try await daemon.deliver(sessionId: session.sessionId, text: text, ownership: claim.ownership, wake: false, worktree: task.worktreePath)
        guard sent.result == .delivered else { throw ActionUnavailable(sent.reason ?? "The note was not delivered.") }
        if resuming { replies[task.id]?[tab] = nil }
    }
    func read(_ task: TaskItem) async throws -> JSONValue {
        let locator = transcripts, tabs = task.workerTabs(in: live.sessions), snapshot = task
        let latestTask = workspace.state.task(id: task.id) ?? task
        var collected: [String: SavedWorkerReport] = [:]
        for tab in tabs {
            if let report = activeReport(for: latestTask, tab: tab.reference.name, worker: tab)
                ?? persistedUnverifiedReport(for: latestTask, tab: tab.reference.name, worker: tab) {
                collected[tab.reference.name] = report
            }
        }
        let reportedEntries = collected
        let liveIds = liveReportIds
        return await BackgroundWork.run {
            var workers: [JSONValue] = []
            for tab in tabs {
                let transcript = tab.conversation.flatMap { locator.lastReply(agent: tab.agent, conversation: $0) }
                let text: String?
                if let report = reportedEntries[tab.reference.name] {
                    let observed = transcript?.fingerprint ?? ""
                    let stale: Bool
                    if !report.settled && !liveIds.contains(report.reportId) {
                        stale = true
                    } else if report.settled, let anchored = report.transcriptFingerprint {
                        stale = anchored != observed
                    } else if report.settled, !liveIds.contains(report.reportId) {
                        stale = observed != (report.baselineTranscriptFingerprint ?? "")
                    } else {
                        stale = false
                    }
                    text = stale ? transcript?.text : report.text
                } else {
                    text = transcript?.text
                }
                workers.append(["tab": .string(tab.reference.name), "session": tab.session.map { .string($0.sessionId) } ?? .null,
                                "state": tab.status.map { .string($0.rawValue) } ?? .null, "lastMessage": text.map(JSONValue.string) ?? .null])
            }
            return ["workers": .array(workers), "savedPrompt": snapshot.signalTask?.current.prompt.map(JSONValue.string) ?? .null]
        }
    }
    func openTab(_ task: TaskItem, key: String, choice: AgentChoice, prompt: String, why: String,
                 allowed: @escaping @MainActor () -> Bool) async throws -> JSONValue {
        _ = try require(task)
        guard allowed(), !key.isEmpty, key != "main", let window = task.windowId, task.hasCheckout,
              let daemon = daemon() else { throw ActionUnavailable("This task has no open window for a work tab.") }
        if let old = workspace.state.task(id: task.id)?.signalTask?.extraTabs.first(where: { $0.key == key }) {
            guard old.agent == choice.agent, old.model == choice.model, old.reasoning == choice.reasoning,
                  old.brief == prompt, old.modelReason == why else { throw ActionUnavailable("That tab key names another launch.") }
            if let session = old.sessionId { return ["status": "opened", "session": .string(session), "tab": .string(key)] }
        }
        guard let token = work.begin(.reviewing, onTask: task.id) else { throw ActionUnavailable("This task is busy.") }
        defer { work.end(token) }
        if workspace.state.task(id: task.id)?.signalTask?.extraTabs.contains(where: { $0.key == key }) != true {
            let extra = ExtraTab(key: key, agent: choice.agent, model: choice.model, reasoning: choice.reasoning,
                modelReason: why, brief: prompt, launch: LaunchAttempt(number: 1, requestedAt: ports.now()))
            workspace.mutate { $0.updateSignalTask(task.id) { $0.extraTabs.append(extra) } }
            guard workspace.flush() else { throw ActionUnavailable("The work-tab intent could not be saved.") }
        }
        try await checkDelivery(for: task, agent: choice.agent)
        try await checkSessionBundle(for: task, agent: choice.agent)
        var launched = task; launched.agent = choice.agent; launched.model = choice.model; launched.reasoning = choice.reasoning
        let command = try await command(for: launched, prompt: WorkerPrompt.worktreeLine(branch: task.branch) + "\n\n" + prompt, slot: key)
        _ = try require(task)
        guard allowed() else { throw ActionUnavailable("The task changed before its work tab opened.") }
        try await markPending(launched, tab: key, agent: choice.agent, conversation: nil, workRequested: true)
        guard allowed() else { throw ActionUnavailable("The task changed before its work tab opened.") }
        let opening = try await daemon.createTab(windowId: window, cwd: task.worktreePath, agentCommand: command, tabKey: WorkerTab.daemonKey(key), background: true)
        guard opening.commandError == nil else { throw ActionUnavailable(opening.commandError!) }
        replies[task.id]?[key] = nil
        let session = opening.id
        _ = try require(task)
        workspace.mutate { $0.updateSignalTask(task.id) { record in
            if let index = record.extraTabs.firstIndex(where: { $0.key == key }) {
                record.extraTabs[index].sessionId = session; record.extraTabs[index].launch.openedAt = ports.now()
            }
        } }
        guard workspace.flush() else { throw ActionUnavailable("The work tab opened but its result could not be saved. Inspect its window.") }
        return ["status": "opened", "session": .string(session), "tab": .string(key)]
    }
}
