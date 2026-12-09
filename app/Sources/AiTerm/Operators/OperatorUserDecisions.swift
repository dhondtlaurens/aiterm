import Foundation
import Observation
import AiTermCore

/// Owns the referral independently of chat bookkeeping. Native receipts and presentation
/// capabilities stay in memory; consumption is saved before the caller may make an effect.
@Observable @MainActor final class OperatorUserDecisions {
    struct Candidate {
        var scope: String
        var kind: OperatorUserDecision.Kind
        var action: String
        var title: String, text: String, details: [OperatorUserDecision.Detail], reason: String
        var task: UUID? = nil
        var stage: Int? = nil, ownership: Int? = nil
        var tab: String? = nil, workerBinding: String? = nil, chatQuestion: String? = nil

        static func shell(command: String, directory: String, reason: String) -> Self {
            let action = Self.key(["command": .string(command), "directory": .string(directory)])
            return Self(scope: "shell:" + action, kind: .shell, action: action, title: "Run command",
                text: "Run this command once?", details: [.init("Command", command, code: true), .init("Directory", directory, code: true)], reason: reason)
        }
        static func worker(task: TaskItem, question: QuestionRounds.Question, binding: String, proposal: String,
                           reason: String, chatQuestion: String? = nil) -> Self {
            let action = key(["binding": .string(binding), "reply": .string(proposal)])
            return Self(scope: "worker:" + binding, kind: .worker, action: action, title: "Answer worker", text: "Send this reply to the worker?",
                details: [.init("Task", task.title), .init("Current worker question", question.text), .init("Reply proposed by the Operator", proposal)],
                reason: reason, task: task.id, stage: task.signalTask?.stage, ownership: task.signalTask?.ownership,
                tab: question.tab, workerBinding: binding, chatQuestion: chatQuestion)
        }
        static func completion(task: TaskItem, binding: String, evidence: String, workerTurn: String?, reason: String,
                               chatQuestion: String? = nil) -> Self {
            let criteria = task.signalTask?.current.configuration.done.description ?? ""
            let action = key(["binding": .string(binding), "criteria": .string(criteria), "evidence": .string(evidence),
                              "workerTurn": workerTurn.map(JSONValue.string) ?? .null])
            var details: [OperatorUserDecision.Detail] = [.init("Task", task.title),
                .init("Configured Done criteria", criteria.isEmpty ? "The prompt’s work is complete." : criteria),
                .init("Stage prompt", task.signalTask?.current.prompt ?? task.signalTask?.current.configuration.work.prompt ?? ""),
                                                          .init("Evidence reported by the Operator", evidence)]
            if let workerTurn { details.append(.init("Current worker report", workerTurn)) }
            return Self(scope: "completion:" + binding, kind: .completion, action: action, title: "Finish stage", text: "Mark this stage done?",
                details: details, reason: reason, task: task.id, stage: task.signalTask?.stage, ownership: task.signalTask?.ownership,
                chatQuestion: chatQuestion)
        }
        static func key(_ value: JSONValue) -> String { try! value.canonicalJSON() }
    }
    struct Check {
        let allowed: Bool
        let decision: OperatorUserDecision
        var reply: JSONValue {
            ["status": .string(decision.state == .declined ? "declined" : "pending"), "questionKey": .string(decision.id), "reason": .string(decision.reason),
             "next": .string(decision.state == .declined
                 ? "The person declined. Only they may reconsider in AiTerm’s Review Decisions…. After authority changes, refresh the exact proposal once with this fromQuestion and a fresh key; that keeps the decline closed and updates the panel."
                 : "A native decision is required in AiTerm’s Review Decisions…. Wait for its question_waiting wake, read global run_status, then retry the exact action with this fromQuestion and a fresh key. A reported chat answer is not approval.")]
        }
    }
    enum Choice { case approve, decline, dismiss }
    /// What a worker decision's binding reads as now. `unknown` while AiTerm cannot tell yet: before iTerm2's tabs are
    /// known, or before this launch has read the worker's transcript. Only a known binding can say the question changed.
    enum WorkerBinding: Equatable { case unknown, absent, bound(String) }
    /// Only the native view receives this callback. It is not Codable and never crosses a tool boundary.
    struct Presentation {
        let decision: OperatorUserDecision
        let canApprove: Bool
        let respond: @MainActor (Choice) -> Void
    }
    private let workspace: WorkspaceStore
    private let now: () -> Date
    @ObservationIgnored private let context: () -> String
    @ObservationIgnored var workerBinding: (UUID, String) -> WorkerBinding
    @ObservationIgnored private var hook: WorkspaceStore.Hook?
    @ObservationIgnored private var receipts: [String: String] = [:]
    @ObservationIgnored private var tokens: [String: UUID] = [:]
    @ObservationIgnored private var activeEffects: [String: String] = [:]
    @ObservationIgnored private var refreshing = false
    private(set) var available: Set<String> = []
    /// The decisions the last refresh left unjudged because their worker binding is unknown. Presentation reads it, so
    /// the panel's Approve Once comes back once the binding is read.
    private(set) var unread: Set<String> = []
    var selected: String?
    var showing = false
    /// A decision changed: redraw and notify. The Operator's own calls end here, since their reply told it already.
    var changed: () -> Void = {}
    /// The person decided (Approve Once, Decline), or AiTerm withdrew or invalidated a decision itself: wake the
    /// Operator. Called in place of `changed`, so it redraws too.
    var decided: () -> Void = {}

    init(workspace: WorkspaceStore, now: @escaping () -> Date, context: @escaping () -> String = { "" },
         binding: @escaping (UUID, String) -> WorkerBinding) {
        self.workspace = workspace; self.now = now; self.context = context; self.workerBinding = binding
        hook = workspace.onChange { [weak self] in self?.refresh() }
    }
    /// A lookup that always knows: no question is an absent binding.
    convenience init(workspace: WorkspaceStore, now: @escaping () -> Date, context: @escaping () -> String = { "" },
                     workerBinding: @escaping (UUID, String) -> String? = { _, _ in nil }) {
        self.init(workspace: workspace, now: now, context: context, binding: { workerBinding($0, $1).map(WorkerBinding.bound) ?? .absent })
    }
    isolated deinit { if let hook { workspace.removeHook(hook) } }

    var decisions: [OperatorUserDecision] {
        (workspace.state.operatorSession?.latestUserDecisions ?? []).filter { workspace.state.isCurrentOperatorQuestion($0.question) }
    }
    var reviewable: [OperatorUserDecision] { decisions.filter { $0.needsYou || $0.state == .declined } }
    func label(_ decision: OperatorUserDecision) -> String {
        let subject = decision.task.flatMap { workspace.state.task(id: $0)?.title }
            ?? decision.details.first(where: { $0.label == "Directory" }).map { URL(fileURLWithPath: $0.text).lastPathComponent }
        let display = OperatorDecisionText([decision.title, subject].compactMap { $0 }.joined(separator: " · "))
        return display.text + (display.escaped ? " (escaped)" : "")
    }
    func hasReferral(_ scope: String) -> Bool { decisions.contains { $0.scope == scope } }
    func contains(_ key: String) -> Bool { workspace.state.operatorSession?.userDecisions.contains { $0.id == key } == true }

    func check(_ candidate: Candidate, fromQuestion: String? = nil, consume: Bool = true) throws -> Check {
        var proposed = make(candidate)
        guard let authority = authority(for: proposed) else { throw ActionUnavailable("The decision’s action or authority is no longer current.") }
        proposed.authority = authority
        var current = decisions.last { $0.scope == candidate.scope }
        if proposed.reason.isEmpty, let current { proposed.reason = current.reason }
        if proposed.chatQuestion == nil { proposed.chatQuestion = current?.chatQuestion }
        if let key = fromQuestion, let old = current, key != old.id && key != candidate.chatQuestion && key != old.chatQuestion {
            throw ActionUnavailable("That question does not belong to this pending decision.")
        }
        if current == nil || !sameBytes(current?.action, proposed.action) || !sameBytes(current?.authority, authority)
            || current?.state == .invalidated || current?.state == .consumed || current?.state == .withdrawn {
            if current?.state == .declined { proposed.state = .declined }
            if let old = current { discard(old.id) }
            workspace.mutate { state in
                if let old = current, let index = state.operatorSession?.userDecisions.firstIndex(where: { $0.id == old.id }),
                   state.operatorSession?.userDecisions[index].needsYou == true {
                    state.operatorSession?.userDecisions[index].state = .withdrawn
                    state.operatorSession?.userDecisions[index].reported = true
                }
                state.operatorSession?.userDecisions.append(proposed)
            }
            guard workspace.flush() else { throw ActionUnavailable("The pending decision couldn’t be saved.") }
            // refresh() closes a panel whose selected record was superseded. Only a user reopens it.
            if selected == current?.id { selected = proposed.id }
            current = proposed
            changed()
        }
        guard let decision = current else { throw ActionUnavailable("The pending decision is unavailable.") }
        guard sameBytes(receipts[decision.id], authority), sameBytes(decision.action, candidate.action),
              decision.state == .pending || decision.state == .dismissed else { return Check(allowed: false, decision: decision) }
        if !consume { return Check(allowed: true, decision: decision) }
        discard(decision.id)
        var consumed = decision; consumed.state = .consumed; consumed.updatedAt = now(); consumed.reported = true
        replace(consumed)
        guard workspace.flush() else { throw ActionUnavailable("The decision’s consumption couldn’t be saved.") }
        activeEffects[decision.id] = authority
        changed()
        return Check(allowed: true, decision: consumed)
    }

    func presentation(for id: String) -> Presentation? {
        guard let decision = decisions.first(where: { $0.id == id }), decision.state != .withdrawn, decision.state != .consumed else { return nil }
        let token = tokens[id] ?? UUID(); tokens[id] = token
        let valid = !unread.contains(id) && sameBytes(authority(for: decision), decision.authority) && decision.state != .invalidated
        return Presentation(decision: decision, canApprove: valid && !available.contains(id), respond: { [weak self] choice in
            self?.respond(choice, to: decision, token: token)
        })
    }
    func review() { refresh(); selected = reviewable.first(where: \.needsYou)?.id ?? reviewable.first?.id; showing = true }
    func dismiss() {
        if let selected, let display = presentation(for: selected) { display.respond(.dismiss) }
        showing = false
    }
    func recordAnswer(key: String, answer: String) throws {
        guard workspace.canChangeWorkspace, var decision = workspace.state.operatorSession?.userDecisions.first(where: { $0.id == key }),
              decision.state != .withdrawn else { throw ActionUnavailable("This decision was withdrawn or is no longer available.") }
        if let old = decision.candidateAnswer, old != answer { throw ActionUnavailable("This question already has a different reported answer.") }
        decision.candidateAnswer = answer; replace(decision)
        guard workspace.flush() else { throw ActionUnavailable("The reported answer couldn’t be saved.") }
        changed()
    }
    func withdraw(key: String, reason: String) throws {
        guard workspace.canChangeWorkspace, var decision = workspace.state.operatorSession?.userDecisions.first(where: { $0.id == key }) else {
            throw ActionUnavailable("No pending decision has that key.")
        }
        if decision.state == .withdrawn {
            guard decision.withdrawalReason == reason else { throw ActionUnavailable("This question is already closed.") }; return
        }
        // The person already closed this attempt. Agent bookkeeping cannot undo their decline.
        if decision.state == .declined {
            discard(key)
            if selected == key { showing = false }
            return
        }
        guard decision.state != .consumed else { throw ActionUnavailable("This decision has already been used.") }
        // The Operator's own call: its reply reports the withdrawal, so no unreported record keeps the chat open.
        discard(key); decision.state = .withdrawn; decision.withdrawalReason = reason; decision.updatedAt = now(); decision.reported = true
        replace(decision)
        guard workspace.flush() else { throw ActionUnavailable("The withdrawal couldn’t be saved.") }
        if selected == key { showing = false }
        changed()
    }
    func acknowledge() {
        workspace.mutate { state in
            for index in state.operatorSession?.userDecisions.indices ?? 0..<0 {
                state.operatorSession?.userDecisions[index].reported = true
            }
        }
    }
    /// A settings save: its caller wakes the Operator with `settings_changed`. The refresh each write would run is held
    /// off, or it could invalidate the rest first and wake with `question_waiting`.
    func invalidate() {
        activeEffects.removeAll()
        let held = refreshing; refreshing = true
        for var decision in decisions where decision.needsYou || available.contains(decision.id) {
            discard(decision.id); decision.state = .invalidated; replace(decision)
        }
        refreshing = held
        changed()
    }
    /// Shutdown revokes capabilities without changing the saved pending obligation after the quit save.
    func stop() {
        receipts.removeAll(); tokens.removeAll(); activeEffects.removeAll(); available.removeAll()
        showing = false
    }
    func refresh() {
        guard !refreshing else { return }; refreshing = true; defer { refreshing = false }
        var invalidated = false
        for (id, stamp) in activeEffects {
            guard let decision = workspace.state.operatorSession?.userDecisions.first(where: { $0.id == id }),
                  sameBytes(authority(for: decision, validateWorker: false), stamp) else { activeEffects[id] = nil; continue }
        }
        var waiting: Set<String> = []
        for var decision in decisions {
            let binding = decision.kind == .worker ? decision.task.map { workerBinding($0, decision.tab ?? "main") } : nil
            if case .bound(let current)? = binding,
               current != decision.workerBinding, decision.state != .consumed, decision.state != .withdrawn {
                discard(decision.id); decision.state = .withdrawn
                decision.withdrawalReason = "The worker now has a different question."; decision.reported = false
                replace(decision); invalidated = true
                continue
            }
            if decision.state == .withdrawn || decision.state == .declined || decision.state == .consumed { discard(decision.id); continue }
            // After a relaunch the worker's replies are read only by the first tick, after the first snapshot's refresh.
            // An unknown binding is no changed one: the rest of the authority is judged now, the binding once it is read.
            let unknown = binding == .unknown
            if !sameBytes(authority(for: decision, validateWorker: !unknown), decision.authority) {
                discard(decision.id)
                if decision.state != .invalidated { decision.state = .invalidated; decision.reported = false; replace(decision); invalidated = true }
            } else if unknown { waiting.insert(decision.id) }
        }
        if waiting != unread { unread = waiting }
        let live = Set(decisions.map(\.id))
        for id in Array(receipts.keys) where !live.contains(id) { discard(id) }
        if showing, let selected, !reviewable.contains(where: { $0.id == selected }) { showing = false }
        if invalidated { decided() }
    }
    func effectIsCurrent(scope: String) -> Bool {
        guard let decision = decisions.last(where: { $0.scope == scope }), let stamp = activeEffects[decision.id] else { return false }
        return sameBytes(authority(for: decision, validateWorker: false), stamp)
    }
    func finishEffect(scope: String) {
        for value in workspace.state.operatorSession?.userDecisions ?? [] where value.scope == scope { activeEffects[value.id] = nil }
    }

    private func respond(_ choice: Choice, to snapshot: OperatorUserDecision, token: UUID) {
        guard tokens[snapshot.id] == token, var current = decisions.first(where: { $0.id == snapshot.id }),
              sameBytes(current.action, snapshot.action), sameBytes(current.authority, snapshot.authority) else { return }
        switch choice {
        case .approve:
            guard workspace.canChangeWorkspace, sameBytes(authority(for: current), current.authority),
                  current.state != .invalidated && current.state != .consumed && current.state != .withdrawn else { return }
            current.state = .pending; current.reported = false; replace(current)
            receipts[current.id] = current.authority; available.insert(current.id)
        case .decline:
            discard(current.id); current.state = .declined; current.reported = false; current.updatedAt = now(); replace(current)
        case .dismiss:
            tokens[current.id] = nil
            if current.state == .pending { current.state = .dismissed; replace(current) }
        }
        showing = false
        if !workspace.flush() {
            discard(current.id)
            if case .approve = choice { current.state = .invalidated; current.reported = false; replace(current) }
        }
        if case .dismiss = choice { return }
        decided()
    }
    // Swift String equality folds canonically equivalent spellings; an approval binds bytes.
    private func sameBytes(_ value: String?, _ expected: String) -> Bool { value?.utf8.elementsEqual(expected.utf8) == true }
    private func discard(_ id: String) { receipts[id] = nil; tokens[id] = nil; available.remove(id) }
    private func replace(_ value: OperatorUserDecision) {
        workspace.mutate { state in
            if let index = state.operatorSession?.userDecisions.firstIndex(where: { $0.id == value.id }) { state.operatorSession?.userDecisions[index] = value }
        }
    }
    private func make(_ value: Candidate) -> OperatorUserDecision {
        OperatorUserDecision(id: "decision-" + UUID().uuidString, scope: value.scope, kind: value.kind, action: value.action, authority: "",
            title: value.title, text: value.text, details: value.details, reason: value.reason, at: now(), task: value.task,
            stage: value.stage, ownership: value.ownership, tab: value.tab, workerBinding: value.workerBinding, chatQuestion: value.chatQuestion)
    }
    private func authority(for decision: OperatorUserDecision, validateWorker: Bool = true) -> String? {
        guard !Task.isCancelled, workspace.canChangeWorkspace, let session = workspace.state.operatorSession,
              !session.paused, !session.lifecycle.isChanging else { return nil }
        var value: JSONValue = ["operator": .string(session.id.uuidString), "generation": .int(session.generation),
            "conversation": session.conversation.map(JSONValue.string) ?? .null,
            "session": session.session.map(JSONValue.string) ?? .null, "settings": .string(context())]
        if let id = decision.task {
            guard let task = workspace.state.task(id: id), let claim = SignalClaim(task), claim.allows(in: workspace),
                  decision.stage == claim.stage, decision.ownership == claim.ownership, let record = task.signalTask else { return nil }
            value["task"] = .string(id.uuidString); value["stage"] = .int(claim.stage); value["ownership"] = .int(claim.ownership)
            value["configuration"] = try? JSONValue(encoding: record.current.configuration)
            value["phase"] = try? JSONValue(encoding: record.phase)
            value["conversations"] = try? JSONValue(encoding: task.conversations)
            value["window"] = task.windowId.map(JSONValue.string) ?? .null
            if validateWorker, decision.kind == .worker {
                guard case .bound(let current) = workerBinding(id, decision.tab ?? "main"), current == decision.workerBinding else { return nil }
            }
        }
        return try? value.canonicalJSON()
    }
}
