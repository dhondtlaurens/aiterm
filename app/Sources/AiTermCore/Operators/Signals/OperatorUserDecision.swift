import Foundation

/// A pending action referred to the person. Saved state records the obligation and its use,
/// never an authenticated approval: only the app's native presentation can produce that.
public struct OperatorUserDecision: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case shell, worker, completion }
    public enum State: String, Codable, Sendable { case pending, dismissed, declined, withdrawn, consumed, invalidated }
    public struct Detail: Codable, Equatable, Sendable {
        public var label: String, text: String
        public var code: Bool
        public init(_ label: String, _ text: String, code: Bool = false) { self.label = label; self.text = text; self.code = code }
    }
    public var id: String, scope: String
    public var kind: Kind
    public var task: UUID?
    public var stage: Int?, ownership: Int?
    public var tab: String?
    public var workerBinding: String?
    public var action: String, authority: String
    public var title: String, text: String
    public var details: [Detail]
    public var reason: String
    public var state: State
    public var openedAt: Date, updatedAt: Date
    public var reported: Bool
    public var chatQuestion: String?
    public var candidateAnswer: String?
    public var withdrawalReason: String?

    public init(id: String, scope: String, kind: Kind, action: String, authority: String,
                title: String, text: String, details: [Detail], reason: String, at: Date,
                task: UUID? = nil, stage: Int? = nil, ownership: Int? = nil, tab: String? = nil,
                workerBinding: String? = nil, chatQuestion: String? = nil) {
        self.id = id; self.scope = scope; self.kind = kind; self.action = action; self.authority = authority
        self.title = title; self.text = text; self.details = details; self.reason = reason
        self.openedAt = at; self.updatedAt = at; self.state = .pending; self.reported = true
        self.task = task; self.stage = stage; self.ownership = ownership; self.tab = tab
        self.workerBinding = workerBinding; self.chatQuestion = chatQuestion
    }
    public var needsYou: Bool { [.pending, .dismissed, .invalidated].contains(state) }
    public var keepsOperator: Bool { needsYou || !reported }
    public var question: OperatorSession.Question {
        var question = OperatorSession.Question(id: id, task: task, text: text, openedAt: openedAt)
        question.stage = stage; question.ownership = ownership; question.tab = tab
        return question
    }
}
