import Foundation

/// A constraint on a destructive operation, independent of the window/session number it names.
public enum TerminalOwner: Encodable, Sendable {
    case task(String)
    case terminal(projectId: String, terminalId: String)

    public var parameters: [String: String] {
        switch self {
        case .task(let id): ["taskId": id]
        case .terminal(let project, let terminal): ["projectId": project, "terminalId": terminal]
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(parameters)
    }
}

/// The requests the app makes of a connected daemon, apart from the connection's snapshots and
/// cookie answers. `DaemonClient` sends them over the socket; the app's tests record them instead.
public protocol DaemonCommands: Sendable {
    /// The tabs now, after the daemon ticks; this query yields no snapshot event.
    func sessions() async throws -> [SessionInfo]
    /// `background` opens it behind the person's work: an operator's worker windows do. Its window id, and why its agent
    /// command could not be typed, when the daemon could not type it: the window is there either way.
    func createTaskWindow(taskId: String, cwd: String, title: String, agentCommand: String?, frame: Frame, background: Bool) async throws -> Opening
    func createTerminalWindow(projectId: String, terminalId: String, cwd: String, title: String, frame: Frame) async throws -> String
    /// A tab in an existing window, carrying that window's task or project tag. `tabKey` tags it with that key, the
    /// Operator's extra worker tab's behind `worker:` (`WorkerTab.daemonKey`), and a repeat returns the tab already
    /// tagged so; `background` opens it behind the person's work.
    func createTab(windowId: String, cwd: String, agentCommand: String?, tabKey: String?, background: Bool) async throws -> Opening
    func activate(windowId: String) async throws
    /// One tab selected in its window, and that window brought forward: a task's worker tab among several, which
    /// `activate(windowId:)` would leave as its window last showed it.
    func activate(sessionId: String) async throws
    func setFrame(windowId: String, frame: Frame) async throws
    /// Closes `windowIds` when every tab in them belongs to `owner`. With `requireIdle`, the daemon aborts and
    /// returns `false` if any tab is working, asking, holding its turn, running a test, or an uncorroborated `agy`
    /// process; otherwise returns `true`.
    @discardableResult func close(windowIds: [String], owner: TerminalOwner, requireIdle: Bool) async throws -> Bool
    @discardableResult func setSessionTitles(_ titles: [SessionTitle]) async throws -> Int
    func markSeen(taskId: String) async throws -> Int
    /// Applies the look preference to every terminal window AiTerm manages: the sidebar's background,
    /// and each terminal's text at `scale`, the factor the sidebar is drawn at.
    func setMatchItermBackground(_ enabled: Bool, scale: Double) async throws
    /// Every task with a checkout and its worktree, by task id, replacing what was sent before: the only
    /// directories a task's own helper tabs may open in. The daemon keeps it in memory, so each attach sends it.
    func setTaskWorktrees(_ worktrees: [String: String]) async throws
    /// Types `text` into the session by the daemon's delivery rules; `ownership` must be the session's
    /// current generation, `wake` holds it while the person types there. `guardInput` holds any other text to the
    /// same checks of the person (typing, unsent input, no keystroke monitor), the delivery check's pass still needed:
    /// a project signal's prompt typed into a conversation that is also the person's. `requireIdle` also refuses while
    /// the session is mid-turn, holding background work, or an uncorroborated `agy` process.
    func deliver(sessionId: String, text: String, ownership: Int, wake: Bool, guardInput: Bool, requireIdle: Bool, worktree: String?) async throws -> Delivery
    func closeIdle(sessionId: String, ownership: Int, conversation: String, owner: TerminalOwner) async throws -> Delivery
    /// What the session's input holds, read and never typed into: a project signal's Archive waits while it may hold
    /// the person's unsent words.
    func inputState(sessionId: String) async throws -> InputState
    func setOwnership(sessionId: String, ownership: Int) async throws
    /// What the delivery check vouches for, per agent: whether, and at which version, its workers can be messaged.
    func deliveryPolicy() async throws -> [AgentKind: DeliveryVerdict]
    func registerOperator(operatorId: String, token: String, generation: Int) async throws
    func revokeOperator(operatorId: String, generation: Int) async throws
    func replyToOperator(requestId: String, result: JSONValue?, error: String?) async throws
}

public extension DaemonCommands {
    func close(windowIds: [String], owner: TerminalOwner) async throws {
        _ = try await close(windowIds: windowIds, owner: owner, requireIdle: false)
    }

    func close(windowId: String, owner: TerminalOwner) async throws {
        _ = try await close(windowIds: [windowId], owner: owner, requireIdle: false)
    }

    @discardableResult func close(windowId: String, owner: TerminalOwner, requireIdle: Bool) async throws -> Bool {
        try await close(windowIds: [windowId], owner: owner, requireIdle: requireIdle)
    }

    /// An unguarded delivery, as every caller but a project signal's makes it.
    func deliver(sessionId: String, text: String, ownership: Int, wake: Bool, worktree: String?) async throws -> Delivery {
        try await deliver(sessionId: sessionId, text: text, ownership: ownership, wake: wake, guardInput: false, requireIdle: false, worktree: worktree)
    }

    func deliver(sessionId: String, text: String, ownership: Int, wake: Bool, guardInput: Bool, worktree: String?) async throws -> Delivery {
        try await deliver(sessionId: sessionId, text: text, ownership: ownership, wake: wake, guardInput: guardInput, requireIdle: false, worktree: worktree)
    }

    func deliver(sessionId: String, text: String, ownership: Int, wake: Bool, requireIdle: Bool, worktree: String?) async throws -> Delivery {
        try await deliver(sessionId: sessionId, text: text, ownership: ownership, wake: wake, guardInput: false, requireIdle: requireIdle, worktree: worktree)
    }
}

/// A window or tab the daemon opened: its window or session id, and why its agent command
/// could not be typed (the daemon's `commandError`), nil when it was.
public struct Opening: Equatable, Sendable {
    public var id: String
    public var commandError: String?
    public init(id: String, commandError: String? = nil) { self.id = id; self.commandError = commandError }
}

extension DaemonClient: DaemonCommands {}
