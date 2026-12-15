import Foundation

/// Runtime status of automatic merging (`mergesWhenReady`) for a task's current stage, kept in memory by
/// `RequestWatch` and surfaced in `run_status` (`OperatorDigest`) and the sidebar UI (`OperatorLine` / `SignalCard`).
public struct MergeWaitStatus: Encodable, Equatable, Sendable {
    /// What currently holds the automatic merge back.
    public enum Blocker: String, Encodable, Equatable, Sendable {
        case approval, checks, threads, push, host
        case hostRead = "host_read"
        case oracleOff = "oracle_off"
        case oracleTimeout = "oracle_timeout"
        case oracleVeto = "oracle_veto"
        case oracleFailed = "oracle_failed"
        case oracleUnclear = "oracle_unclear"
        case oracleRetry = "oracle_retry"
        case mergeRefused = "merge_refused"
        case mergeWaiting = "merge_waiting"
        case mergeError = "merge_error"
        case handBackError = "hand_back_error"
        case sessionChanging = "session_changing"
        case changedBeforeMerge = "changed_before_merge"

        public init(_ gate: SignalWaitFacts.MergeBlocker) {
            switch gate {
            case .approval: self = .approval
            case .checks: self = .checks
            case .threads: self = .threads
            case .push: self = .push
            case .host: self = .host
            }
        }
    }

    /// What the latest merge-readiness or merge attempt produced.
    public enum Outcome: String, Encodable, Equatable, Sendable {
        case waitingOnGates = "waiting_on_gates"
        case oracleVetoed = "oracle_vetoed"
        case oracleUnavailable = "oracle_unavailable"
        case hostWaiting = "host_waiting"
        case hostRefused = "host_refused"
        case failed
        case deferred
    }

    /// Bounded exponential retry backoff for repeated merge/Oracle/host failures: 1m, 2m, 4m, 8m, capped at 15m.
    public static let retryBase: TimeInterval = 60
    public static let retryCap: TimeInterval = 15 * 60
    /// How long an automatic merge backs off when the Oracle is switched off (cleared immediately when settings save).
    public static let oracleOffBackOff: TimeInterval = 5 * 60

    public var stage: Int
    public var head: String?
    /// Timestamp of the last observed merge check or attempt; nil for cold-start fallbacks before any live check ran.
    public var lastAttemptAt: Date?
    /// Consecutive attempts observed for this wait state (`0` before any live attempt has run).
    public var attempts: Int
    public var outcome: Outcome
    /// Primary blocker holding back the merge right now.
    public var blocker: Blocker
    /// All missing merge-floor gates when waiting on gates (`approval`, `checks`, `threads`, `push`, `host`).
    public var blockers: [SignalWaitFacts.MergeBlocker]
    /// Concrete error, host reason, or Oracle verdict/failure detail, if any.
    public var error: String?
    /// When AiTerm will next attempt the merge / Oracle check (nil when retrying on the next normal watch pass).
    public var nextRetryAt: Date?
    /// Whether an unconfirmed merge intent (`merge.accepted == false`) is currently persisted for this head.
    public var mergePending: Bool
    /// Whether the post-merge carry-on line is still owed to the worker.
    public var handBackOwed: Bool

    public init(stage: Int, head: String?, lastAttemptAt: Date?, attempts: Int = 1, outcome: Outcome,
                blocker: Blocker, blockers: [SignalWaitFacts.MergeBlocker] = [], error: String? = nil,
                nextRetryAt: Date? = nil, mergePending: Bool = false, handBackOwed: Bool = false) {
        self.stage = stage
        self.head = head
        self.lastAttemptAt = lastAttemptAt
        self.attempts = max(0, attempts)
        self.outcome = outcome
        self.blocker = blocker
        self.blockers = blockers
        self.error = error
        self.nextRetryAt = nextRetryAt
        self.mergePending = mergePending
        self.handBackOwed = handBackOwed
    }

    /// Whether this status should surface on an idle `.working` row instead of hiding behind "worker done".
    public var surfacesWhileWorking: Bool {
        switch blocker {
        case .approval, .checks, .threads, .push, .host:
            return !blockers.isEmpty || error != nil
        case .hostRead, .oracleOff, .oracleTimeout, .oracleVeto, .oracleFailed, .oracleUnclear,
             .oracleRetry, .mergeRefused, .mergeWaiting, .mergeError, .handBackError,
             .sessionChanging, .changedBeforeMerge:
            return true
        }
    }

    /// Whether this blocker is a network/host connectivity failure whose retry backoff should clear when the Mac's
    /// network path returns (without undoing local Oracle-timeout backoff on routine Wi-Fi/VPN changes).
    public var clearsOnNetwork: Bool {
        switch blocker {
        case .hostRead, .mergeWaiting, .mergeError, .handBackError:
            return true
        case .approval, .checks, .threads, .push, .host, .oracleOff, .oracleVeto,
             .oracleTimeout, .oracleFailed, .oracleUnclear, .oracleRetry,
             .mergeRefused, .sessionChanging, .changedBeforeMerge:
            return false
        }
    }

    /// Whether this blocker is a transient failure (including an Oracle run interrupted across sleep) whose retry
    /// backoff should clear when the Mac wakes from sleep.
    public var clearsOnWake: Bool {
        switch blocker {
        case .hostRead, .oracleTimeout, .oracleFailed, .oracleUnclear, .oracleRetry,
             .mergeWaiting, .mergeError, .handBackError, .sessionChanging, .changedBeforeMerge:
            return true
        case .approval, .checks, .threads, .push, .host, .oracleOff, .oracleVeto, .mergeRefused:
            return false
        }
    }

    /// Exponential backoff interval for `attempts` (1-based), bounded at `retryCap`.
    public static func retryBackOff(forAttempts attempts: Int) -> TimeInterval {
        let exponent = min(max(0, attempts - 1), 10)
        return min(retryCap, retryBase * pow(2, Double(exponent)))
    }
}
