import Foundation
import CryptoKit
import AiTermCore

/// The Operator proposes; the Oracle agrees or critiques, at most three times. Only ask_you
/// records a question asked in the Operator's chat. No menu or worker turn is blocked.
@MainActor final class QuestionRounds {
    struct Question: Equatable, Sendable {
        var session: String, tab: String, text: String, message: String
        var conversation: String? = nil
        var fingerprint: String? = nil
        var identity: String {
            fingerprint ?? SHA256.hash(data: Data(message.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }
    struct Ports {
        var question: @MainActor (UUID, String) -> Question?
        var deliver: @MainActor (TaskItem, Question, String) async throws -> Void
    }
    static let tool = "answer_worker"
    private let workspace: WorkspaceStore
    private let journal: SignalJournal
    private let now: () -> Date
    private let oracle: OracleConsult
    private let ports: Ports
    private let effects: OperatorInFlight
    /// Where a round shows as its task's act.
    private let activity: OperatorActivityTracker
    let decisions: OperatorUserDecisions
    var changed: () -> Void = {}
    /// A reply reached its worker, and whether you approved it: for the task's history alone.
    var answered: (_ task: UUID, _ question: Question, _ reply: String, _ person: Bool) -> Void = { _, _, _, _ in }
    init(workspace: WorkspaceStore, journal: SignalJournal, now: @escaping () -> Date, oracle: OracleConsult, ports: Ports,
         effects: OperatorInFlight = OperatorInFlight(), activity: OperatorActivityTracker = OperatorActivityTracker(),
         decisions: OperatorUserDecisions? = nil) {
        self.workspace = workspace; self.journal = journal; self.now = now; self.oracle = oracle; self.ports = ports; self.effects = effects
        self.activity = activity
        self.decisions = decisions ?? OperatorUserDecisions(workspace: workspace, now: now, workerBinding: { id, tab in
            guard let record = workspace.state.task(id: id)?.signalTask, let question = ports.question(id, tab) else { return nil }
            return Self.binding(task: id, stage: record.stage, ownership: record.ownership, question: question)
        })
    }
    static func binding(task: UUID, stage: Int, ownership: Int, question: Question) -> String {
        try! Self.json(["task": .string(task.uuidString), "stage": .int(stage), "ownership": .int(ownership),
            "session": .string(question.session), "conversation": question.conversation.map(JSONValue.string) ?? .null,
            "tab": .string(question.tab), "fingerprint": .string(question.identity)])
    }
    /// One `answer_worker` call. The tool handler makes it idempotent by its key; this owner saves
    /// only the Oracle rounds and the agreed round that makes a restart ask the person.
    func answer(task id: UUID, proposal: String, tab: String = "main", challenge: String? = nil,
                fromQuestion: String? = nil, person: Bool = false) async throws -> JSONValue {
        guard workspace.canChangeWorkspace, !proposal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              workspace.state.operatorSession?.lifecycle.isChanging == false else { throw ActionUnavailable("The Operator cannot answer right now.") }
        let operatorID = workspace.state.operatorSession?.id, operatorGeneration = workspace.state.operatorSession?.generation
        guard let task = workspace.state.task(id: id), let claim = SignalClaim(task), claim.allows(in: workspace), task.signalTask?.phase == .working,
              let question = ports.question(id, tab) else { throw ActionUnavailable("This worker has no current unanswered question.") }
        let binding = Self.binding(task: id, stage: claim.stage, ownership: claim.ownership, question: question)
        func stillAsks() -> Bool {
            claim.allows(in: workspace)
                && ports.question(id, tab) == question && workspace.state.operatorSession?.lifecycle.isChanging == false
                && workspace.state.operatorSession?.id == operatorID && workspace.state.operatorSession?.generation == operatorGeneration
        }
        // The round holds the task from its start through delivering the agreed answer.
        guard effects.claim(id) else { return ["status": "pending"] }
        defer { effects.release(id) }
        var humanAnswer = false, chatQuestion: String?
        if let fromQuestion {
            if let native = workspace.state.operatorSession?.userDecisions.first(where: { $0.id == fromQuestion }) {
                guard native.task == id, native.stage == claim.stage, native.ownership == claim.ownership, native.workerBinding == binding else {
                    throw ActionUnavailable("That recorded answer does not belong to this worker's current question.")
                }
            } else {
                guard let asked = workspace.state.operatorSession?.questions.first(where: { $0.id == fromQuestion }),
                  asked.resolvedAt != nil, asked.task == id, asked.stage == claim.stage, asked.ownership == claim.ownership,
                  asked.workerBinding == binding, asked.tab == tab, asked.answer == proposal, asked.deliveredAt == nil, asked.withdrawn == nil else {
                    throw ActionUnavailable("That recorded answer does not belong to this worker's current question.")
                }
                chatQuestion = fromQuestion
            }
        }
        let candidate = OperatorUserDecisions.Candidate.worker(task: task, question: question, binding: binding, proposal: proposal,
                                                               reason: "", chatQuestion: chatQuestion)
        func askNative(_ reason: String) throws -> JSONValue {
            var value = candidate; value.reason = reason
            return try decisions.check(value, fromQuestion: fromQuestion, consume: false).reply
        }
        if fromQuestion != nil || decisions.hasReferral(candidate.scope) {
            let check = try decisions.check(candidate, fromQuestion: fromQuestion, consume: false)
            guard check.allowed else { return check.reply }
            humanAnswer = true
        }
        let round = OracleConsult.Binding.Round(key: binding, proposal: proposal)
        func markPerson(_ reason: String, replacing: OracleRound? = nil) {
            oracle.markPerson(tool: Self.tool, key: binding, reason: reason, replacing: replacing)
        }
        var previous: OracleRound?
        if !humanAnswer {
            if let asked = workspace.state.operatorSession?.questions.first(where: {
                $0.task == id && $0.stage == claim.stage && $0.ownership == claim.ownership && $0.tab == tab
                    && $0.workerBinding == binding
            }) {
                return try askNative("The Operator referred this worker question to you. " + asked.text)
            }
            if let open = oracle.saved(tool: Self.tool, key: binding) {
                if open.stage == .unanswered {
                    return try askNative(open.unansweredReason ?? "The Operator and Oracle still disagree after three rounds.")
                }
                if open.stage == .ready {
                    markPerson("The earlier attempt was interrupted; check the worker before answering again.", replacing: open)
                    return try askNative("The earlier attempt was interrupted; check the worker before answering again.")
                }
                guard challenge == open.id else {
                    return ["status": "challenged", "challengeId": .string(open.id), "round": .int(open.round ?? 1),
                            "critique": .string(open.critique ?? "Reply to this Oracle round before starting another.")]
                }
                previous = open
            } else if challenge != nil { throw ActionUnavailable("That Oracle round does not belong to this worker's current question.") }
            if person || !oracle.isOn {
                let reason = person ? "The Operator says this is your decision." : "The Oracle is off."
                markPerson(reason, replacing: previous)
                return try askNative(reason)
            }
        }
        if previous == nil, let challenge { oracle.clear(challenge) }
        return try await activity.acting(task: id, act: humanAnswer ? "answering its worker" : "consulting the Oracle") {
            try await journal.append(.quoted(SignalQuote(source: "worker", text: question.text)), task: id)
            guard stillAsks() else { throw ActionUnavailable("The task or its question changed.") }
            let outcome: OracleConsult.Outcome
            if humanAnswer { outcome = .agreed("The person approved the reply in AiTerm.", round: 0) }
            else {
                outcome = await oracle.consult(.workerAnswer(question: question.text, workerMessage: question.message, proposal: proposal,
                                                             brief: task.signalTask?.current.prompt ?? ""),
                                               binding: .init(claim: claim, round: round), continuing: previous)
            }
            guard stillAsks() else {
                if case .critique(_, _, let saved?) = outcome { oracle.clear(saved) }
                throw ActionUnavailable("The task or its question changed while the Oracle read it.")
            }
            switch outcome {
            case .agreed(_, let number):
                // A crash after this marker may have delivered. A restart asks the person instead of
                // typing the same answer twice into a worker that may already be at work again.
                let readyID = oracle.saveReady(tool: Self.tool, binding: round, round: number)
                guard workspace.flush() else { throw ActionUnavailable("The answer intent couldn’t be saved.") }
                return try await activity.acting(task: id, act: "answering its worker") {
                    try await journal.append(.ours("Proposed worker answer: " + proposal), task: id)
                    guard stillAsks(), let current = workspace.state.task(id: id) else { oracle.clear(readyID); throw ActionUnavailable("The task or question changed.") }
                    if humanAnswer {
                        let final = try decisions.check(candidate, fromQuestion: fromQuestion)
                        guard final.allowed else { oracle.clear(readyID); return final.reply }
                    }
                    defer { if humanAnswer { decisions.finishEffect(scope: candidate.scope) } }
                    try await ports.deliver(current, question, proposal)
                    answered(id, question, proposal, humanAnswer)
                    guard claim.allows(in: workspace), workspace.state.operatorSession?.id == operatorID,
                          workspace.state.operatorSession?.generation == operatorGeneration else { oracle.clear(readyID); throw ActionUnavailable("The task changed while its answer was delivered.") }
                    if let fromQuestion {
                        workspace.mutate { state in
                            if let index = state.operatorSession?.questions.firstIndex(where: { $0.id == fromQuestion }) {
                                state.operatorSession?.questions[index].deliveredAt = now()
                            }
                        }
                    }
                    oracle.clear(readyID)
                    return ["status": "answered"]
                }
            case .critique(let text, let number, let challengeID?):
                return ["status": "challenged", "challengeId": .string(challengeID), "round": .int(number), "critique": .string(text)]
            case .critique(let text, _, nil):
                let reason = "The Operator and Oracle still disagree after three rounds. " + text
                markPerson(reason)
                return try askNative(reason)
            case .person(let reason), .unavailable(.failed(let reason)), .unavailable(.unclear(let reason)):
                markPerson(reason)
                return try askNative(reason)
            case .unavailable(.off):
                markPerson("The Oracle is off.")
                return try askNative("The Oracle is off.")
            case .retry:
                return ["status": "retry", "next": "The Oracle's settings or the standing instructions changed during its check. Call run_status and propose again without challengeId, with a new key."]
            }
        }
    }
    /// What `finish_stage(done)` on a stage whose Done the Operator decides comes to: finish it, decided by the Oracle's
    /// agreement or a consumed native decision, or a reply for the Operator.
    enum Completion: Equatable { case finish(String), reply(JSONValue) }
    static let finishTool = OperatorTool.finishStage.rawValue

    /// One Operator-Done `finish_stage(done)`: the Oracle checks the Operator's evidence, up to three rounds per stage, as
    /// `answer_worker` does. Its yes finishes; a critique comes back with a `challengeId` to answer; three disagreeing
    /// rounds, its call for the person, or an Oracle that is off or cannot answer send the Operator to the person, whose
    /// explicit native approval then permits one matching completion request.
    func complete(task id: UUID, evidence: String, workerTurn: String?, challenge: String? = nil,
                  fromQuestion: String? = nil) async throws -> Completion {
        guard workspace.canChangeWorkspace, !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ActionUnavailable("A finished stage needs its evidence.")
        }
        guard let task = workspace.state.task(id: id), let claim = SignalClaim(task), claim.allows(in: workspace),
              let record = task.signalTask, record.phase == .working || record.phase == .watching,
              record.current.configuration.done.source == .operator else {
            throw ActionUnavailable("Only a working stage whose Done the Operator decides finishes this way.")
        }
        let binding = try Self.json(["task": .string(id.uuidString), "stage": .int(claim.stage), "ownership": .int(claim.ownership),
                                      "done": "operator"])
        let operatorID = workspace.state.operatorSession?.id, operatorGeneration = workspace.state.operatorSession?.generation
        let candidate = OperatorUserDecisions.Candidate.completion(task: task, binding: binding, evidence: evidence,
                                                                   workerTurn: workerTurn, reason: "")
        func key(of marker: OracleRound) -> String { "done-" + marker.id }
        func ask(_ reason: String) throws -> Completion {
            var value = candidate; value.reason = reason
            return .reply(try decisions.check(value, consume: false).reply)
        }
        func markPerson(_ reason: String, replacing: OracleRound? = nil) {
            oracle.markPerson(tool: Self.finishTool, key: binding, reason: reason, replacing: replacing)
        }
        if let fromQuestion {
            if let native = workspace.state.operatorSession?.userDecisions.first(where: { $0.id == fromQuestion }) {
                guard native.scope == candidate.scope, native.kind == .completion else {
                    throw ActionUnavailable("That recorded answer is not the person's answer to whether this stage is done.")
                }
            } else {
                guard let sent = oracle.saved(tool: Self.finishTool, key: binding), sent.stage == .unanswered, fromQuestion == key(of: sent),
                  let asked = workspace.state.operatorSession?.questions.first(where: { $0.id == fromQuestion }),
                  asked.openedAt >= sent.askedAt,
                  asked.resolvedAt != nil, asked.withdrawn == nil, asked.task == id, asked.stage == claim.stage,
                  asked.ownership == claim.ownership, asked.deliveredAt == nil else {
                    throw ActionUnavailable("That recorded answer is not the person's answer to whether this stage is done.")
                }
                var legacy = candidate; legacy.chatQuestion = fromQuestion
                let check = try decisions.check(legacy, fromQuestion: fromQuestion)
                return check.allowed ? .finish("The person approved completion in AiTerm.") : .reply(check.reply)
            }
        }
        if fromQuestion != nil || decisions.hasReferral(candidate.scope) {
            let check = try decisions.check(candidate, fromQuestion: fromQuestion)
            return check.allowed ? .finish("The person approved completion in AiTerm.") : .reply(check.reply)
        }
        var previous: OracleRound?
        if let open = oracle.saved(tool: Self.finishTool, key: binding) {
            if open.stage == .unanswered {
                return try ask(open.unansweredReason ?? "The Operator and Oracle still disagree after three rounds.")
            }
            guard challenge == open.id else {
                return .reply(["status": "challenged", "challengeId": .string(open.id), "round": .int(open.round ?? 1),
                               "critique": .string(open.critique ?? "Reply to this Oracle round before starting another.")])
            }
            previous = open
        } else if challenge != nil { throw ActionUnavailable("That Oracle round does not belong to this stage.") }
        if !oracle.isOn {
            markPerson("The Oracle is off.", replacing: previous)
            return try ask("The Oracle is off.")
        }
        let check = OracleLaunch.CompletionCheck(item: OperatorDigest.itemName(record.current.item), title: task.title,
                                                 brief: record.current.prompt ?? record.current.configuration.work.prompt,
                                                 doneLooksLike: record.current.configuration.done.description,
                                                 evidence: evidence, workerTurn: workerTurn)
        let outcome = await activity.acting(task: id, act: "consulting the Oracle") {
            await oracle.consult(.completion(check), binding: .init(claim: claim, round: .init(key: binding, proposal: evidence)),
                                 continuing: previous)
        }
        guard claim.allows(in: workspace), workspace.state.operatorSession?.id == operatorID,
              workspace.state.operatorSession?.generation == operatorGeneration else {
            if case .critique(_, _, let saved?) = outcome { oracle.clear(saved) }
            throw ActionUnavailable("The task changed while the Oracle read it.")
        }
        switch outcome {
        case .agreed(let text, _): return .finish("The Oracle agreed: " + text)
        case .critique(let text, let number, let challengeID?):
            return .reply(["status": "challenged", "challengeId": .string(challengeID), "round": .int(number), "critique": .string(text),
                           "next": "Have the worker finish what is missing, or answer the critique, then call finish_stage with challengeId."])
        case .critique(let text, _, nil):
            let reason = "The Operator and Oracle still disagree after three rounds. " + text
            markPerson(reason); return try ask(reason)
        case .person(let reason), .unavailable(.failed(let reason)), .unavailable(.unclear(let reason)):
            markPerson(reason); return try ask(reason)
        case .unavailable(.off):
            markPerson("The Oracle is off."); return try ask("The Oracle is off.")
        case .retry:
            return .reply(["status": "retry", "next": "The Oracle's settings or the standing instructions changed during its check. Call run_status and finish again without challengeId, with a new key."])
        }
    }
    func askYou(key: String, task: UUID? = nil, text: String, tab: String = "main") throws {
        guard workspace.canChangeWorkspace, workspace.state.operatorSession != nil, !key.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ActionUnavailable("A question needs a key and text.") }
        if let native = workspace.state.operatorSession?.userDecisions.first(where: { $0.id == key }) {
            guard native.task == task else { throw ActionUnavailable("That decision belongs to another task.") }
            return
        }
        if let old = workspace.state.operatorSession?.questions.first(where: { $0.id == key }) {
            guard old.task == task && old.text == text else { throw ActionUnavailable("That question key is already in use.") }
            return
        }
        let record = task.flatMap { workspace.state.task(id: $0)?.signalTask }
        if task != nil, record == nil { throw ActionUnavailable("This task is no longer the Operator’s.") }
        var question = OperatorSession.Question(id: key, task: task, text: text, openedAt: now())
        question.stage = record?.stage; question.ownership = record?.ownership; question.tab = tab
        question.workerQuestion = task.flatMap { ports.question($0, tab)?.text }
        let binding: String?
        if let task, let current = workspace.state.task(id: task), let claim = SignalClaim(current), let worker = ports.question(task, tab) {
            binding = Self.binding(task: task, stage: claim.stage, ownership: claim.ownership, question: worker)
        } else { binding = nil }
        question.workerBinding = binding
        workspace.mutate { state in
            state.operatorSession?.questions.append(question)
            state.operatorSession?.prune(at: now())
        }
        guard workspace.flush() else { throw ActionUnavailable("The question couldn’t be saved.") }
        changed()
    }
    func resolveQuestion(key: String, answer: String) throws {
        if decisions.contains(key) { try decisions.recordAnswer(key: key, answer: answer); return }
        guard workspace.canChangeWorkspace, let index = workspace.state.operatorSession?.questions.firstIndex(where: { $0.id == key }) else {
            throw ActionUnavailable("No recorded question has that key.")
        }
        if let old = workspace.state.operatorSession?.questions[index], old.resolvedAt != nil {
            guard old.withdrawn == nil else { throw ActionUnavailable("This question was withdrawn. Ask again if it still matters.") }
            guard old.answer == answer else { throw ActionUnavailable("This question already has a different answer.") }; return
        }
        workspace.mutate { state in
            state.operatorSession?.questions[index].resolvedAt = now()
            state.operatorSession?.questions[index].answer = answer
            state.operatorSession?.prune(at: now())
        }
        guard workspace.flush() else { throw ActionUnavailable("The answer couldn’t be saved.") }
        changed()
    }
    /// The Operator closes its own open question that nobody needs answered any more. It records no
    /// answer, so it is never consent; a gated command asks again.
    func withdrawQuestion(key: String, reason: String) throws {
        if decisions.contains(key) { try decisions.withdraw(key: key, reason: reason); return }
        guard workspace.canChangeWorkspace, let index = workspace.state.operatorSession?.questions.firstIndex(where: { $0.id == key }) else {
            throw ActionUnavailable("No recorded question has that key.")
        }
        if let old = workspace.state.operatorSession?.questions[index], old.resolvedAt != nil {
            guard old.withdrawn == reason else { throw ActionUnavailable("This question is already closed.") }; return
        }
        workspace.mutate { state in
            state.operatorSession?.questions[index].resolvedAt = now()
            state.operatorSession?.questions[index].withdrawn = reason
            state.operatorSession?.prune(at: now())
        }
        guard workspace.flush() else { throw ActionUnavailable("The withdrawal couldn’t be saved.") }
        changed()
    }
    nonisolated private static func json(_ value: JSONValue) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
