import Foundation
import AiTermCore

/// The served Signal contract. Every external
/// effect receives a live authority check; an uncertain delivery is never blindly replayed.
@MainActor final class SignalOperatorToolHandler {
    struct Ports {
        var oracleEnabled: @MainActor () -> Bool
        var workerQuestion: @MainActor (UUID, String) -> Bool
        var workerQuestionStatus: @MainActor (UUID, String) -> OperatorDigest.WorkerLine.QuestionStatus? = { _, _ in nil }
        var read: @MainActor (TaskItem) async throws -> JSONValue
        var message: @MainActor (TaskItem, String, String, @escaping @MainActor () -> Bool) async throws -> Void
        var openTab: @MainActor (TaskItem, String, AgentChoice, String, String, @escaping @MainActor () -> Bool) async throws -> JSONValue
        var jiraSearch: @MainActor (String) async throws -> JSONValue
        /// An Oracle check, bound to the task's claim when there is a task.
        var consult: @MainActor (TaskItem?, OracleLaunch.Question) async -> OracleConsult.Outcome
        var actionsAllowed: @MainActor () -> Bool = { true }
        var sessions: @MainActor () -> [SessionInfo] = { [] }
        var instructions: @MainActor () -> String? = { nil }
        var usage: @MainActor () -> UsageSnapshot = { .empty }
        var installedAgents: @MainActor () -> Set<AgentKind> = { [] }
        var issues: @MainActor () -> [OperatorIssues.Issue] = { [] }
        /// Whether a wake is outstanding: only a global `run_status` reads it.
        var wakeUnread: @MainActor () -> Bool = { false }
        /// A global `run_status` read every outstanding wake.
        var acknowledgeWake: @MainActor () -> Void = {}
        /// Whether the task's branch has an open merge request on its host now (`SignalHostIO.hasOpenRequest`).
        var openRequest: @MainActor (TaskItem) async throws -> Bool = { _ in false }
        /// Runtime automatic-merge wait/error/retry status per task (`RequestWatch.mergeWaits`).
        var mergeWaits: @MainActor () -> [UUID: MergeWaitStatus] = { [:] }
    }
    let workspace: WorkspaceStore
    let stages: StageRunner
    let questions: QuestionRounds
    let choices: AgentChoiceRounds
    let journal: SignalJournal
    let now: () -> Date
    let ports: Ports
    /// The tasks an Operator effect runs on: `message_task` and `open_tab` hold theirs while they type or open.
    let effects: OperatorInFlight
    private var running: Set<String> = []
    var changed: () -> Void = {}
    var recorded: (OperatorRequest, ToolAnswer) -> Void = { _, _ in }
    init(workspace: WorkspaceStore, stages: StageRunner, questions: QuestionRounds, choices: AgentChoiceRounds, journal: SignalJournal,
         now: @escaping () -> Date, ports: Ports, effects: OperatorInFlight = OperatorInFlight()) {
        self.workspace = workspace; self.stages = stages; self.questions = questions; self.choices = choices
        self.journal = journal; self.now = now; self.ports = ports; self.effects = effects
    }
    func respond(_ request: OperatorRequest) async -> ToolAnswer {
        let answer: ToolAnswer
        do { answer = .result(try await perform(request)) }
        catch let refusal as ToolRefusal { answer = .error(refusal.message) }
        catch { answer = .error(OperationIssue.reason(of: error)) }
        recorded(request, answer)
        return answer
    }
    private func perform(_ request: OperatorRequest) async throws -> JSONValue {
        guard let tool = OperatorTool(rawValue: request.tool) else { throw ToolRefusal("Unknown Operator tool: \(request.tool).") }
        try requireSession(request, mutating: tool.mutating)
        let call = ToolCall(tool: request.tool, arguments: request.arguments)
        // A wake may coalesce several tasks, so only a global read can acknowledge it.
        if tool == .runStatus, call.optionalString("task") != nil, ports.wakeUnread() {
            throw ToolRefusal("A wake may include updates for other tasks. Call run_status without task first.")
        }
        let key = tool.requiresKey ? try call.string("key") : nil
        let ledgerKey = key.map { "tool:\(tool.rawValue):" + $0 }
        let arguments = try request.arguments.canonicalJSON()
        if let ledgerKey, let old = workspace.state.operatorSession?.ledger.first(where: { $0.key == ledgerKey && now().timeIntervalSince($0.at) <= 7 * 86400 }) {
            guard old.arguments == arguments else { throw ToolRefusal("This key already names a different call. Use the original arguments to retry.") }
            if running.contains(ledgerKey) { return ["status": "pending"] }
            if old.result["status"] != "pending" {
                if old.result["status"] == "uncertain", let decision = pendingDecision(tool: tool, arguments: request.arguments) {
                    var reply = OperatorUserDecisions.Check(allowed: false, decision: decision).reply
                    reply["next"] = "The earlier call is uncertain. Inspect it and read global run_status. This native decision remains pending; use a fresh key for a matching retry after approval. The uncertain key never reexecutes."
                    return reply
                }
                var replay: JSONValue?
                workspace.mutate { replay = $0.operatorSession?.cached(key: ledgerKey, at: now()) }
                guard workspace.flush() else { throw ToolRefusal("The retry result couldn’t be saved.") }
                return replay ?? old.result
            }
        }
        if let ledgerKey, running.contains(ledgerKey) { return ["status": "pending"] }
        let task: TaskItem?
        if let name = call.optionalString("task") {
            guard let id = UUID(uuidString: name), let value = workspace.state.signalItem(id: id), let claim = SignalClaim(value) else {
                throw ToolRefusal("This task is no longer the Operator’s.")
            }
            if tool != .runStatus {
                guard request.arguments["stage"]?.intValue == claim.stage, request.arguments["ownership"]?.intValue == claim.ownership else {
                    throw ToolRefusal("The task's stage or ownership changed. Read run_status again.")
                }
            }
            if tool.mutating, !claim.allows(in: workspace) { throw ToolRefusal("Its signal is switched off or this task cannot be acted on.") }
            task = value
        } else {
            guard !tool.taskRequired else { throw ToolRefusal("\(tool.rawValue) needs `task`.") }
            task = nil
        }
        let claim = task.flatMap(SignalClaim.init)
        let allowed: @MainActor () -> Bool = { [weak self] in
            guard let self, (try? self.requireSession(request, mutating: tool.mutating)) != nil, !Task.isCancelled else { return false }
            if tool == .messageTask, let task, self.ports.workerQuestion(task.id, call.optionalString("tab") ?? "main") { return false }
            return claim.map { tool.mutating ? $0.allows(in: self.workspace) : $0.holds(in: self.workspace.state) } ?? true
        }
        if let ledgerKey { running.insert(ledgerKey) }
        defer { if let ledgerKey { running.remove(ledgerKey) } }
        // These effects may have happened when a connection drops. Record uncertainty first;
        // the same key then asks for inspection instead of typing/opening a duplicate.
        if let ledgerKey, [.messageTask, .openTab, .askOracle, .resumeTask, .finishStage, .chooseAgent].contains(tool) {
            try remember(["status": "uncertain", "next": "Inspect run_status and read_task before another action."], key: ledgerKey, arguments: arguments)
        }
        let result = try await execute(tool, call: call, task: task, key: key, allowed: allowed)
        // Stage owners intentionally advance authority. They check their own effects after every await.
        try requireSession(request, mutating: tool.mutating)
        let advancesStage: Set<OperatorTool> = [.resumeTask, .finishStage, .chooseAgent]
        if advancesStage.contains(tool), let task, workspace.state.signalItem(id: task.id).flatMap(SignalClaim.init) == nil {
            throw ToolRefusal("The task is no longer the Operator’s.")
        }
        if !advancesStage.contains(tool), let claim, !claim.holds(in: workspace.state) {
            throw ToolRefusal("The task changed while this call ran.")
        }
        if let ledgerKey { try remember(result, key: ledgerKey, arguments: arguments) }
        if tool == .runStatus, task == nil { questions.decisions.acknowledge(); ports.acknowledgeWake() }
        if tool.mutating { changed() }
        return result
    }
    /// An interrupted ledger write must not hide a saved referral. Reporting it is safe; an
    /// uncertain key is never reexecuted, even if a later native approval becomes available.
    private func pendingDecision(tool: OperatorTool, arguments: JSONValue) -> OperatorUserDecision? {
        guard tool == .answerWorker || tool == .finishStage, let task = arguments["task"]?.stringValue else { return nil }
        return questions.decisions.decisions.last { decision in
            guard decision.state != .consumed, decision.task?.uuidString == task,
                  let data = decision.action.data(using: .utf8), let action = try? JSONDecoder().decode(JSONValue.self, from: data) else { return false }
            return tool == .answerWorker
                ? decision.kind == .worker && decision.tab == (arguments["tab"]?.stringValue ?? "main") && action["reply"] == arguments["proposal"]
                : decision.kind == .completion && arguments["outcome"] == "done" && action["evidence"] == arguments["evidence"]
        }
    }
    func requireSession(_ request: OperatorRequest, mutating: Bool) throws {
        guard let session = workspace.state.operatorSession, session.id.uuidString == request.operatorId,
              session.generation == request.generation, !session.lifecycle.isChanging else { throw ToolRefusal("This Operator session is no longer current.") }
        if mutating {
            guard workspace.canChangeWorkspace, !session.paused, !Task.isCancelled else { throw ToolRefusal("The Operator is paused or the workspace is unavailable.") }
            guard ports.actionsAllowed() else {
                let minimum = session.agent.harness.operatorMinimumVersion?.description ?? "a supported version"
                throw ToolRefusal("The Operator's launch authority is unavailable. Check its session issue: \(session.agent.displayName) \(minimum) or newer and a renewed approval gate are required.")
            }
        }
    }
    private func remember(_ result: JSONValue, key: String, arguments: String) throws {
        workspace.mutate { $0.operatorSession?.remember(key: key, result: result, at: now(), arguments: arguments) }
        guard workspace.flush() else { throw ToolRefusal("The tool result couldn’t be saved.") }
    }
}
