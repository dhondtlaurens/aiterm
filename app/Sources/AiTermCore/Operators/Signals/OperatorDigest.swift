import Foundation

/// AiTerm-built session context. Descriptions are deliberately absent: read_task supplies quoted
/// host text on demand. Our decisions and explicitly quoted steering survive fresh sessions.
public struct OperatorDigest: Encodable, Equatable, Sendable {
    public struct UserDecisionLine: Encodable, Equatable, Sendable {
        public var id: String
        public var task: UUID?
        public var kind: OperatorUserDecision.Kind
        public var title: String, text: String, action: String, state: String, next: String
        public var details: [OperatorUserDecision.Detail]
        init(_ value: OperatorUserDecision, available: Bool) {
            id = value.id; task = value.task; kind = value.kind; title = value.title; text = value.text
            action = value.action; state = available ? "approved_once" : value.state.rawValue; details = value.details
            if available {
                next = value.kind == .shell ? "Retry this exact command and directory once."
                    : "Retry the exact action with this id as fromQuestion and a fresh key."
            } else if value.state == .declined {
                next = "The person declined. Only they may reconsider in AiTerm’s Review Decisions…. " + (value.kind == .shell
                    ? "After settings change, check the exact command and directory once; that keeps the decline closed and refreshes the panel."
                    : "After authority changes, refresh the exact proposal once with this id as fromQuestion and a fresh key; that keeps the decline closed and updates the panel.")
            } else if value.state == .invalidated {
                next = "Re-propose the current action for a fresh native decision; the old approval is unavailable."
            } else {
                next = "No approval is available. If this action is still needed, propose it and wait for a native decision in AiTerm’s Review Decisions…."
            }
        }
    }
    public struct WorkerLine: Encodable, Equatable, Sendable {
        /// App-owned question status for an idle worker tab, without carrying untrusted worker text in `run_status`.
        public enum QuestionStatus: String, Encodable, Equatable, Sendable {
            /// A confirmed actionable worker question awaiting `answer_worker`.
            case waiting
            /// An uncertain question-like turn ending; inspect with `read_task`.
            case suspected
        }
        public var task: UUID
        public var session: String
        public var tab: String
        public var agent: SessionAgent
        public var state: SessionState
        public var conversation: String?
        public var contextTokens: Int?
        public var contextPercent: Int?
        public var backgroundJobs: Int
        public var questionStatus: QuestionStatus?
    }
    public struct ProjectLine: Encodable, Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var path: String
    }
    public struct PendingLine: Encodable, Equatable, Sendable {
        public var signal: UUID
        public var item: ItemRef
        public var matchedAt: Date
    }
    public struct TabLine: Encodable, Equatable, Sendable {
        public var key: String
        public var agent: AgentKind
        public var model: String
        public var reasoning: String?
        public var session: String?
        public var conversation: String?
        /// Why the Operator chose this tab's row.
        public var reason: String?
    }
    /// A trigger as the stage runs it: its source and query, and for an Operator Done the person's description of done,
    /// which is guidance for the Operator and the Oracle.
    public struct TriggerLine: Encodable, Equatable, Sendable {
        public var source: SignalTrigger.Source
        public var query: String
        public var doneLooksLike: String?
        init(_ trigger: SignalTrigger) {
            source = trigger.source; query = trigger.query
            if trigger.source == .operator { doneLooksLike = trigger.description.isEmpty ? "The prompt's work is complete." : trigger.description }
        }
    }
    public struct TaskLine: Encodable, Equatable, Sendable {
        public var id: UUID
        public var project: UUID
        public var ownership: Int
        public var candidates: [UUID]?
        public var permittedAgents: [AgentChoice]
        /// While choosing: the rows choose_agent accepts, in the person's order.
        public var choosableRows: [AgentChoice]?
        /// The row (and project) this stage was given, its reason and how it was decided.
        public var choice: AgentChoiceRecord?
        public var blockedReason: String?
        public var tabs: [TabLine]
        public var signal: UUID
        public var item: ItemRef
        public var agent: AgentKind
        public var model: String
        public var reasoning: String?
        public var prompt: String?
        /// The stage's own triggers and finish, as its signal was when the stage matched.
        public var start: TriggerLine
        public var done: TriggerLine
        public var finish: SignalFinish
        public var request: SignalRequestRef?
        public var merge: SignalMerge? = nil
        public var mergeWait: MergeWaitStatus? = nil
        public var branch: String
        public var stage: Int
        public var phase: TaskPhase
        public var pending: [PendingLine]
        public var journal: [TaskJournal.Entry]
        public var pendingReplies: [String: SignalWorkerReply] = [:]
    }
    public var weeklyUsage: [String: Int]
    /// The agents installed on this Mac that the Operator can start.
    public var installedAgents: [AgentKind]
    /// What is going wrong between AiTerm and the Operator now, per source; `needsYou` says whether
    /// the Operator row shows it to the person.
    public var appIssues: [OperatorIssues.Issue]
    public var oracleRounds: [OracleRound]
    public var skipped: [SignalSeen]
    public var sourceFailures: [String: String]
    public var workers: [WorkerLine]
    public var generation: Int?
    public var paused: Bool
    public var standingInstructions: String?
    public var schema = 1
    public var generatedAt: Date
    public var oracleOn: Bool
    public var projects: [ProjectLine]
    public var signals: [Signal]
    /// Each runnable scheduled signal's next run, by signal id; absent when there is none.
    public var nextRuns: [String: Date]?
    public var tasks: [TaskLine]
    public var questions: [OperatorSession.Question]
    public var userDecisions: [UserDecisionLine]
    public var waitingOnYou: Int
    public init(state: AppState, at: Date, oracleOn: Bool, task: UUID? = nil,
                sessions: [SessionInfo] = [], instructions: String? = nil, usage: UsageSnapshot = .empty, installed: Set<AgentKind> = [],
                issues: [OperatorIssues.Issue] = [], availableUserDecisions: Set<String> = [],
                mergeWaits: [UUID: MergeWaitStatus] = [:],
                workerQuestionStatus: (UUID, String) -> WorkerLine.QuestionStatus? = { _, _ in nil }) {
        installedAgents = AgentCommand.workerAgents.filter(installed.contains); appIssues = issues
        weeklyUsage = Dictionary(uniqueKeysWithValues: SidebarModel.weeklyUsage(usage, now: at).map { ($0.key.rawValue, $0.value) })
        oracleRounds = state.operatorSession?.oracleRounds ?? []
        // The Operator is told only of its own signals: a project signal's items, skips and runs are the person's.
        skipped = state.signalSeen.filter { $0.disposition == .skipped && $0.isMatching && state.signal(id: $0.signal)?.isProject == false }
        sourceFailures = state.operatorSession?.sourceFailures ?? [:]
        generation = state.operatorSession?.generation; paused = state.operatorSession?.paused == true
        standingInstructions = instructions
        let driven = Dictionary(state.allSignalTasks.filter { task == nil || $0.id == task }.map { ($0.id, $0) }) { first, _ in first }
        workers = sessions.compactMap { session in
            guard let id = session.taskUUID, let owner = driven[id], !owner.isHelper(session) else { return nil }
            // An extra tab by the name the Operator gave it, never the daemon's key (`WorkerTab.daemonKey`).
            let tab = session.tabKey.flatMap(WorkerTab.key(fromDaemonKey:)) ?? WorkerTab.firstKey
            // Only attach questionStatus to the actual resolved worker tab (not an unkeyed companion tab sharing "main").
            let isResolvedTab = session.tabKey != nil || owner.firstWorker(in: sessions)?.sessionId == session.sessionId
            return WorkerLine(task: id, session: session.sessionId, tab: tab, agent: session.agent, state: session.state,
                              conversation: session.conversationId, contextTokens: session.contextTokens, contextPercent: session.contextPercent,
                              backgroundJobs: session.work.filter(\.holdsTurn).count,
                              questionStatus: isResolvedTab ? workerQuestionStatus(id, tab) : nil)
        }
        let operatorSignals = state.signals.filter { !$0.isProject }
        generatedAt = at; self.oracleOn = oracleOn; signals = operatorSignals
        let runs = operatorSignals.filter { $0.isScheduled && $0.isRunnable }.reduce(into: [String: Date]()) { runs, signal in
            runs[signal.id.uuidString] = ScheduleDecision.nextRun(of: signal, cursor: state.scheduleCursors[signal.id], now: at,
                                                                  calendar: .autoupdatingCurrent)
        }
        nextRuns = runs.isEmpty ? nil : runs
        projects = state.projects.map { ProjectLine(id: $0.id, name: $0.name, path: $0.path) }
        tasks = state.allSignalTasks.compactMap { value in
            guard task == nil || task == value.id, let record = value.signalTask else { return nil }
            let configuration = record.current.configuration
            let tabs = [TabLine(key: "main", agent: value.agent, model: value.model, reasoning: value.reasoning, session: nil, conversation: value.firstWorkerConversation?.id)] + record.extraTabs.map {
                TabLine(key: $0.key, agent: $0.agent, model: $0.model, reasoning: $0.reasoning, session: $0.sessionId, conversation: $0.conversation, reason: $0.modelReason)
            }
            let pending = record.pendingStages.map { PendingLine(signal: $0.signal, item: $0.item, matchedAt: $0.matchedAt) }
            let journal = record.journal.filter {
                switch $0.text {
                case .ours: true
                case .quoted(let quote): quote.source == "operator instruction"
                }
            }
            var line = TaskLine(id: value.id, project: value.projectId, ownership: record.ownership,
                            candidates: record.candidateProjects, permittedAgents: configuration.agents,
                            choosableRows: record.choosableRows, choice: record.choice,
                            blockedReason: record.blockedReason, tabs: tabs,
                            signal: record.current.signal, item: record.current.item, agent: value.agent, model: value.model,
                            reasoning: value.reasoning, prompt: task == nil ? nil : configuration.work.prompt,
                            start: TriggerLine(configuration.start), done: TriggerLine(configuration.done), finish: configuration.finish,
                            request: record.watchedRequest, merge: record.merge,
                            mergeWait: Self.mergeWait(for: value, record: record, live: mergeWaits[value.id]),
                            branch: value.branch, stage: record.stage,
                            phase: record.phase, pending: pending, journal: Array(journal.suffix(task == nil ? 1 : TaskJournal.stateLimit)))
            line.pendingReplies = record.pendingReplies ?? [:]
            return line
        }
        let native = state.operatorSession?.userDecisions ?? []
        let current = (state.operatorSession?.latestUserDecisions ?? []).filter { state.isCurrentOperatorQuestion($0.question) }
        userDecisions = current.filter { task == nil || task == $0.task }.map { UserDecisionLine($0, available: availableUserDecisions.contains($0.id)) }
        let represented = Set(native.flatMap { [$0.id, $0.chatQuestion].compactMap { $0 } })
        questions = (state.operatorSession?.questions ?? []).filter { $0.isPending && !represented.contains($0.id) && (task == nil || task == $0.task) }
            + current.filter { $0.needsYou && (task == nil || task == $0.task) }.map(\.question)
        waitingOnYou = questions.filter { $0.resolvedAt == nil }.count
    }

    /// The merge wait status for `value`, preferring live `RequestWatch` telemetry and falling back to persisted
    /// `waitingOn` / pending `merge` facts (without fabricating an attempt time or count) when no live check has run yet.
    private static func mergeWait(for task: TaskItem, record: SignalTask, live: MergeWaitStatus?) -> MergeWaitStatus? {
        guard record.current.configuration.finish.mergesWhenReady, task.kind != .review,
              record.phase == .working || record.phase == .watching else { return nil }
        if let live, live.stage == record.stage { return live }
        if let merge = record.merge, merge.handBackOwed {
            return MergeWaitStatus(
                stage: record.stage,
                head: merge.head,
                lastAttemptAt: nil,
                attempts: 0,
                outcome: .hostWaiting,
                blocker: .mergeWaiting,
                blockers: record.waitingOn?.mergeBlockers ?? [],
                error: merge.accepted
                    ? "Merge was accepted by the host; waiting to hand back to the worker."
                    : "Merge request was sent; waiting for host confirmation.",
                nextRetryAt: nil,
                mergePending: !merge.accepted,
                handBackOwed: true
            )
        }
        guard let blockers = record.waitingOn?.mergeBlockers, !blockers.isEmpty else { return nil }
        return MergeWaitStatus(
            stage: record.stage,
            head: nil,
            lastAttemptAt: nil,
            attempts: 0,
            outcome: .waitingOnGates,
            blocker: MergeWaitStatus.Blocker(blockers[0]),
            blockers: blockers,
            error: nil,
            nextRetryAt: nil,
            mergePending: false,
            handBackOwed: false
        )
    }

    /// An item as the Oracle's checks name it: a ticket's key, a merge request's number, a run's scheduled time.
    public static func itemName(_ item: ItemRef) -> String {
        switch item {
        case .ticket(let ticket): ticket.key
        case .mergeRequest(let request): "!" + String(request.number)
        case .run(let run): "the scheduled run due " + run.at.formatted(.iso8601)
        }
    }
}
