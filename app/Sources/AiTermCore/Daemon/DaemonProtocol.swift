import Foundation

/// The app's half of the wire contract with the daemon (`daemon/aitermd/protocol.py`): its
/// protocol version, its frame limit, and every request, event and error code it names. Each is
/// checked against the daemon's own by `WireContractTests`, which reads the manifest the daemon's
/// test suite writes beside its golden frames in `daemon/tests/wire/`.
public enum DaemonProtocol {
    /// The version `workspace.snapshot` reports. A helper that reports another is one this app
    /// cannot speak (`DaemonError.Code.incompatible`).
    public static let version = 1
    /// The longest line either side reads: the daemon's request reader is limited to it, and a
    /// longer line from the daemon ends this app's connection.
    public static let maximumFrameBytes = 1 << 20
}

/// A request the daemon answers.
public enum DaemonMethod: String, CaseIterable, Sendable {
    case connectionAuthenticate = "connection.authenticate"
    /// Also this client's liveness check (`DaemonClient.livenessCheck`).
    case itermStatus = "iterm.status"
    case itermProvideCookie = "iterm.provideCookie"
    case workspaceSnapshot = "workspace.snapshot"
    case windowCreateTask = "window.createTask"
    case windowCreateTerminal = "window.createTerminal"
    case windowActivate = "window.activate"
    /// One tab selected in its window and that window brought forward: a worker tab among its task's.
    case sessionActivate = "session.activate"
    case windowSetFrame = "window.setFrame"
    case windowClose = "window.close"
    case tabCreate = "tab.create"
    /// The app's fresh query for the tabs, without a snapshot event.
    case sessionsList = "sessions.list"
    case sessionsSetTitles = "sessions.setTitles"
    case sessionsMarkSeen = "sessions.markSeen"
    /// Not sent by the app: `aitermd ctl`'s.
    case usageGet = "usage.get"
    case interfaceSetMatchItermBackground = "interface.setMatchItermBackground"
    /// Each task's worktree and project, which bound where a task's own helper tab may open (`helper.openTab`, which the
    /// app never sends: a workflow running in the task's tab does).
    case tasksSetWorktrees = "tasks.setWorktrees"
    /// Types text into a session by the daemon's delivery rules (bracketed paste, re-check, Enter).
    case sessionDeliver = "session.deliver"
    case sessionCloseIdle = "session.closeIdle"
    /// What a session's input holds, read without typing: what an automatic close would lose.
    case sessionInputState = "session.inputState"
    /// The ownership generation a delivery must carry to land: a takeover moves it on.
    case sessionSetOwnership = "session.setOwnership"
    /// Each harness's delivery verdict as the daemon reads it on every delivery: what the Operator is
    /// told before it plans a task on that agent.
    case deliveryPolicy = "delivery.policy"
    case operatorRegister = "operator.register"
    case operatorRevoke = "operator.revoke"
    /// AiTerm's answer to an `operator.request`.
    case operatorReply = "operator.reply"
}

/// An event the daemon broadcasts. A name not among these is a newer helper's and arrives as
/// `DaemonEvent.unknown`; one among them that cannot be read ends the connection (`DaemonClient`).
/// `iterm.auth_failed` is spelt as it always has been on the wire, unlike its camel-cased siblings.
public enum DaemonEventName: String, CaseIterable, Sendable {
    case itermConnected = "iterm.connected"
    case itermDisconnected = "iterm.disconnected"
    case itermAuthFailed = "iterm.auth_failed"
    case itermCookieRequested = "iterm.cookieRequested"
    case windowActivated = "window.activated"
    case windowClosed = "window.closed"
    case sessionOpened = "session.opened"
    case sessionChanged = "session.changed"
    case sessionClosed = "session.closed"
    case usageChanged = "usage.changed"
    /// An operator's tool call, forwarded by the daemon's `/operator` route for AiTerm to answer.
    case operatorRequest = "operator.request"
    /// An Operator chat asked for its tools on `/operator`, sent with them: a wake typed into it from now can call them.
    case operatorConnected = "operator.connected"
    /// A worker's structured question or turn summary sent over the parent-PID `/worker` MCP route.
    case workerReport = "worker.report"
}

extension DaemonError {
    /// What went wrong, by name: one of the daemon's (`daemonCodes`), which arrive in an error reply,
    /// or one of this client's own. Any other name a helper sends is kept as it came.
    public struct Code: RawRepresentable, Hashable, Sendable, Decodable, ExpressibleByStringLiteral, CustomStringConvertible {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { rawValue = value }
        public var description: String { rawValue }

        // The daemon's.
        public static let unauthorized: Code = "unauthorized"
        public static let notOwned: Code = "not_owned"
        /// A request's parameters are missing or of the wrong type.
        public static let badParams: Code = "bad_params"
        /// The thing a request named — a window, session or task — is already gone.
        public static let notFound: Code = "not_found"
        /// The daemon has no connection to iTerm2, or lost it during the request.
        public static let itermUnavailable: Code = "iterm_unavailable"
        /// A line that is not a request at all. This client also uses it for a request too long to send.
        public static let `protocol`: Code = "protocol"
        /// The handler failed in a way it did not name.
        public static let `internal`: Code = "internal"
        /// The daemon has no handler for this request name.
        public static let unknownMethod: Code = "unknown_method"
        /// Every code the daemon answers with.
        public static let daemonCodes: [Code] = [.badParams, .notFound, .itermUnavailable, .protocol, .internal, .unknownMethod, .unauthorized, .notOwned]

        // This client's own.
        /// The workspace snapshot's guard: a helper whose protocol version this app cannot speak.
        public static let incompatible: Code = "incompatible"
        /// No reply within the request's timeout; what the request asked for may still happen.
        public static let timeout: Code = "timeout"
        /// The connection closed, or was never open, before the reply came.
        public static let disconnected: Code = "disconnected"
        /// A `DaemonClient` is single-use: one that has connected once cannot connect again.
        public static let connectionUsed: Code = "connection_used"
        /// The socket could not be made, or its path is too long.
        public static let socket: Code = "socket"
        /// The daemon's socket did not accept the connection.
        public static let connect: Code = "connect"
        /// The request could not be written to the socket.
        public static let write: Code = "write"
    }
}
