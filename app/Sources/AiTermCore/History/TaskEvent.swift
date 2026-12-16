import Foundation

/// One line of a task's history: something that happened to the task, its tabs, their turns or their jobs. A later line
/// with the same `kind` and `id` amends an earlier one (a waiting text that arrived late, what began a turn).
public struct TaskEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Recording began on a task that existed already: nothing that ended before it is here.
        case recordingBegan
        /// AiTerm was closed while something of the task was going on.
        case recordingPaused
        /// Recording went on after AiTerm was closed: what happened in between is not known.
        case recordingResumed
        /// Earlier events were dropped to keep the file small (`TaskHistoryFile.trimmed`).
        case earlierDropped
        case taskOpened
        /// A tab of the task. `found`: it was there when recording began, or opened in the part that was dropped.
        case tabOpened, tabClosed
        /// A turn began (`by`: what began it, nil while unknown), ended (`outcome`), or was taken up again after its end.
        case turnBegan, turnEnded, turnResumed
        /// The agent asked for input, and the wait ended. Not an answer: a cancelled question ends it too.
        case inputAsked, waitOver
        /// A job's start, and each state after it (`state`).
        case jobStarted, jobChanged
        /// A signal's stage began, or went on after its end, and ended; and you took the task over.
        case stageBegan, stageEnded, takenOver
        /// A worker's confirmed question, and the reply that reached it (`person`: you approved it).
        case questionAsked, answered
        /// The Operator asked you, and what came of it (`outcome`).
        case decisionAsked, decided
    }
    public var kind: Kind
    /// When it happened, in seconds since 1970.
    public var at: Double
    /// The iTerm2 tab it happened in.
    public var tab: String?
    /// The own id of the turn, the wait, the job run, the stage, the question or the decision.
    public var id: String?
    /// The prompt, the question, the job's command or the task's words.
    public var text: String?
    public var label: String?
    public var agent: SessionAgent?
    /// The tab is a helper's, such as a reviewer's (`TaskItem.isHelper`).
    public var helper: Bool?
    public var found: Bool?
    /// The turn began with a message AiTerm typed for the Operator, not with a prompt of yours.
    public var driven: Bool?
    public var by: TurnInfo.Origin?
    /// The turn this one turned out to be: one opened on the tab's state alone, before the agent's own post named it.
    public var replaces: String?
    /// The error that cut a turn short; nil for one that ended well.
    public var error: String?
    /// The original agent run in this tab, for a shell it owns or a confirmed wake.
    public var owner: String?
    public var job: BackgroundJob.Kind?
    public var state: JobRun.State?
    /// When the job began, which can be before recording did.
    public var startedAt: Double?
    public var port: Int?
    public var person: Bool?
    public var outcome: DrivenFacts.Decision.Outcome?

    public init(_ kind: Kind, at: Double, tab: String? = nil, id: String? = nil, text: String? = nil) {
        self.kind = kind; self.at = at; self.tab = tab; self.id = id; self.text = text
    }
}
