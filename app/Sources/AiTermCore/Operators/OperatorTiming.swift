import Foundation

/// The operator surface's timings. Those the daemon acts on too are spelled again in its
/// `aitermd/delivery.py`, and the two must agree (`OperatorTimingTests` pins both the values and
/// their names in the Python file).
public enum OperatorTiming {
    /// Sessions and branches are reconciled this often, and on every reconnect.
    public static let reconcileInterval: TimeInterval = 60
    /// An Oracle that takes longer is abandoned and its round stays unanswered.
    public static let oracleTimeout: TimeInterval = 180
    /// The gate's deadline, including forwarding: an unanswered shell check denies this invocation.
    public static let gateTimeout: TimeInterval = 200
    /// A second opinion includes the Oracle run, forwarding and saving the result.
    public static let askOracleTimeout: TimeInterval = 200
    /// How long the daemon waits for the app's reply to other forwarded tool calls.
    public static let operatorRequestTimeout: TimeInterval = 30
    /// App only: seconds `jira_search` waits for Jira before it answers that Jira didn't, inside `operatorRequestTimeout`. The
    /// app's Jira client ends each request by then too (`JiraClient.resourceDeadline`).
    public static let jiraSearchBudget: TimeInterval = 20
    /// App only: how long AiTerm waits for an opened window, a launched worker or a delivered message to show its agent or
    /// reply before it treats the launch or delivery as failed. Until then a first worker that has named no conversation
    /// yet still counts as opening (`TaskItem.workerTabs(in:now:)`): Codex reads idle until its first hook, half a minute in.
    public static let openingGrace: TimeInterval = 180
    /// App only: seconds without a key or a click, while iTerm2 or AiTerm is in front, before the Operator opens a
    /// window on its own (`PauseGate`): one opened while you type takes your keys.
    public static let pauseBeforeOpening: TimeInterval = 5
    /// App only: how long a just-launched Operator chat's wakes wait for its tools to connect (`operator.connected`)
    /// before they are typed anyway: Claude takes a turn before its MCP servers connect. Claude's own MCP startup timeout.
    public static let toolsConnectWait: TimeInterval = 30
    /// How long `read_task` keeps a task's source descriptions.
    public static let hostReadCache: TimeInterval = 30
}
