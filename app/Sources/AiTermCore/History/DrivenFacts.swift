import Foundation

/// What the Operator's side of a task shows at one moment: its stage, its workers' latest replies, and what was asked of
/// you. The recorder compares it with the history as it compares the tabs; nothing here decides or sends anything.
public struct DrivenFacts: Equatable, Sendable {
    public struct Stage: Equatable, Sendable {
        public var id: String, name: String, startedAt: Double, ended: Bool
        public init(id: String, name: String, startedAt: Double = .infinity, ended: Bool = false) {
            self.id = id; self.name = name; self.startedAt = startedAt; self.ended = ended
        }
    }
    public struct Question: Equatable, Sendable {
        public var id: String, text: String
        /// `text` without the marker a worker is told to put before it: the line it goes on says it asked.
        public init(id: String, text: String) {
            self.id = id
            self.text = text.replacing(/^[\s*_]*question[\s*_]*:[\s*_]*/.ignoresCase(), with: "").historyLine
        }
    }
    public struct Worker: Equatable, Sendable {
        public var tab: String, session: String?, conversation: String?
        /// The message its next reply answers, and the last reply before that message was typed.
        public var pending: SignalWorkerReply?
        /// Its conversation's last reply, "" when it has none; nil until AiTerm has read it in this launch.
        public var reply: String?
        /// The question that reply asks, once confirmed.
        public var question: Question?
        public init(tab: String, session: String?, conversation: String?, pending: SignalWorkerReply? = nil, reply: String? = nil,
                    question: Question? = nil) {
            self.tab = tab; self.session = session; self.conversation = conversation
            self.pending = pending; self.reply = reply; self.question = question
        }
    }
    public struct Decision: Equatable, Sendable {
        public enum Outcome: String, Codable, Sendable { case approved, declined, answered, withdrawn }
        public var id: String, text: String, askedAt: Double, outcome: Outcome?
        public init(id: String, text: String, askedAt: Double, outcome: Outcome?) {
            self.id = id; self.text = text.historyLine; self.askedAt = askedAt; self.outcome = outcome
        }
    }
    /// Nil once the task is yours.
    public var stage: Stage?
    public var takenOver: Bool
    public var workers: [Worker], decisions: [Decision]
    public init(stage: Stage?, takenOver: Bool = false, workers: [Worker] = [], decisions: [Decision] = []) {
        self.stage = stage; self.takenOver = takenOver; self.workers = workers; self.decisions = decisions
    }

    /// The saved part of it: the stage, and everything asked of you about `task`. `approved` are the decisions you
    /// approved whose action has not run yet, which only memory knows.
    public init(_ task: TaskItem, session: OperatorSession?, approved: Set<String>, workers: [Worker]) {
        let stage = task.signalTask.map { record in
            Stage(id: "\(Int(record.startedAt.timeIntervalSince1970))-\(record.stage)", name: record.current.configuration.name,
                  startedAt: record.current.matchedAt.timeIntervalSince1970, ended: record.phase == .done || record.phase == .archived)
        }
        let natives = (session?.userDecisions ?? []).filter { $0.task == task.id }.map { decision in
            let outcome: Decision.Outcome? = switch decision.state {
            case .consumed: .approved
            case .declined: .declined
            case .withdrawn: .withdrawn
            case .pending, .dismissed, .invalidated: approved.contains(decision.id) ? .approved : nil
            }
            return Decision(id: decision.id, text: decision.text, askedAt: decision.openedAt.timeIntervalSince1970, outcome: outcome)
        }
        let asked = (session?.questions ?? []).filter { $0.task == task.id }.map { question in
            Decision(id: question.id, text: question.text, askedAt: question.openedAt.timeIntervalSince1970,
                     outcome: question.withdrawn != nil ? .withdrawn : question.resolvedAt != nil ? .answered : nil)
        }
        self.init(stage: stage, takenOver: task.takenOver, workers: workers, decisions: natives + asked)
    }
}

private extension String {
    /// On one line, and no longer than a line can show.
    var historyLine: String { String(split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)) }
}
