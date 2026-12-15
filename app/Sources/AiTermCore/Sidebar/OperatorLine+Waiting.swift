import Foundation

// MARK: - A driven task that waits

public extension OperatorLine {
    /// A working task whose every worker ended its turn while the Operator does nothing of its own: the turn is the
    /// Operator's to read. Drawn with the waiting ring (`TaskStatus.waiting`), never as `working`.
    static let workerDone = OperatorLine("worker done · Operator to review",
                                         tooltip: "Every worker ended its turn. The Operator reads what it did and decides what follows.")

    /// What a task watching its Done trigger waits for: the trigger's description when it has one, else its query, cut
    /// to `maxLength` characters, the tooltip the whole of it. While merge when ready holds the task (`facts` or
    /// `mergeWait`), what the merge lacks — including prolonged waits, errors, last attempt and next retry.
    static func waiting(for done: SignalTrigger, facts: SignalWaitFacts?, request: String? = nil,
                        mergeWait: MergeWaitStatus? = nil, calendar: Calendar = .autoupdatingCurrent) -> OperatorLine {
        if let mergeWait, mergeWait.surfacesWhileWorking {
            return mergingStatus(request ?? "the request", mergeWait, calendar: calendar)
        }
        if let blockers = facts?.mergeBlockers { return merging(request ?? "the request", blockers) }
        if let mergeWait, !mergeWait.blockers.isEmpty { return merging(request ?? "the request", mergeWait.blockers) }
        let description = done.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = description.isEmpty ? done.query.trimmingCharacters(in: .whitespacesAndNewlines) : description
        return OperatorLine(fitted(words), tooltip: doneTriggerTooltip + words)
    }

    /// How a line waiting on its Done trigger's own words starts its tooltip: those words are the person's, or a query,
    /// so whoever shows them never recases them.
    static let doneTriggerTooltip = "Waiting for its Done trigger: "

    /// A prolonged or non-gate merge wait: concise row text (`waiting to merge · Oracle timed out`) with the full
    /// blocker, concrete error, last attempt time/count and next retry time in its tooltip.
    private static func mergingStatus(_ request: String, _ wait: MergeWaitStatus, calendar: Calendar) -> OperatorLine {
        let label: String
        let summary: String
        switch wait.blocker {
        case .oracleTimeout:
            label = "waiting to merge · Oracle timed out"; summary = "Oracle timed out"
        case .oracleOff:
            label = "waiting to merge · Oracle off"; summary = "Oracle is off"
        case .oracleVeto:
            label = "waiting to merge · Oracle vetoed"; summary = "Oracle vetoed the merge"
        case .oracleFailed:
            label = "waiting to merge · Oracle failed"; summary = "Oracle failed"
        case .oracleUnclear:
            label = "waiting to merge · Oracle unclear"; summary = "Oracle gave no clear answer"
        case .oracleRetry:
            label = "waiting to merge · Oracle retrying"; summary = "Oracle settings changed"
        case .hostRead:
            label = "waiting to merge · host read failed"; summary = "host read failed"
        case .mergeRefused:
            label = "waiting to merge · merge refused"; summary = "host refused the merge"
        case .mergeWaiting:
            label = "waiting to merge · host merging"; summary = "waiting for host merge confirmation"
        case .mergeError:
            label = "waiting to merge · merge error"; summary = "merge failed"
        case .handBackError:
            if wait.handBackOwed {
                label = "merged · hand-back retrying"; summary = "merged, but handing back to worker failed"
            } else {
                label = "merged · check worker"; summary = "merged, but hand-back delivery was uncertain"
            }
        case .sessionChanging:
            label = "waiting to merge · session renewing"; summary = "Operator session is renewing"
        case .changedBeforeMerge:
            label = "waiting to merge · head changed"; summary = "request changed during check"
        case .host:
            label = "waiting to merge · host check"; summary = "host is holding the merge"
        case .approval, .checks, .threads, .push:
            let base = merging(request, wait.blockers)
            var parts = [base.tooltip]
            if let error = wait.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
                let trimmed = ".!?…".contains(error.last ?? " ") ? error : error + "."
                parts.append("Host reports: \(trimmed)")
            }
            if let last = wait.lastAttemptAt {
                parts.append("Last checked at \(clockTime(last, reference: last, calendar: calendar)).")
            }
            return OperatorLine(base.text, tooltip: parts.joined(separator: " "))
        }
        let subject = request.prefix(1).uppercased() + request.dropFirst()
        var parts: [String] = []
        if let error = wait.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            let trimmed = ".!?…".contains(error.last ?? " ") ? error : error + "."
            parts.append("\(subject) (\(summary)): \(trimmed)")
        } else {
            parts.append("\(subject): \(summary).")
        }
        if let last = wait.lastAttemptAt {
            let lastTime = clockTime(last, reference: last, calendar: calendar)
            if wait.attempts > 1 {
                parts.append("Last attempt at \(lastTime) (attempt \(wait.attempts)).")
            } else {
                parts.append("Last attempt at \(lastTime).")
            }
            if let retryAt = wait.nextRetryAt {
                parts.append(SignalReadIssues.retry(at: retryAt, from: last, calendar: calendar))
            } else if wait.blocker == .handBackError && !wait.handBackOwed {
                parts.append("Check the worker tab; AiTerm won’t re-send it automatically.")
            } else {
                parts.append("Retrying on the next check.")
            }
        } else if let retryAt = wait.nextRetryAt {
            parts.append(SignalReadIssues.retry(at: retryAt, from: retryAt, calendar: calendar))
        } else if wait.blocker == .handBackError && !wait.handBackOwed {
            parts.append("Check the worker tab; AiTerm won’t re-send it automatically.")
        } else {
            parts.append("Retrying on the next check.")
        }
        return OperatorLine(fitted(label), tooltip: parts.joined(separator: " "))
    }

    private static func clockTime(_ date: Date, reference: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: reference) ? "HH:mm" : "EEEE HH:mm"
        return formatter.string(from: date)
    }

    /// Merge when ready holds the task: `waiting to merge · checks`, naming what the merge still lacks.
    private static func merging(_ request: String, _ blockers: [SignalWaitFacts.MergeBlocker]) -> OperatorLine {
        guard !blockers.isEmpty else {
            return OperatorLine("waiting to merge", tooltip: "Waiting for \(request) to merge.")
        }
        let wanted = blockers.map { blocker in
            switch blocker {
            case .approval: "an approval"
            case .checks: "green checks"
            case .threads: "every thread resolved"
            case .push: "its local commits pushed"
            case .host: "the host’s go-ahead (no conflicts, nothing else it waits on)"
            }
        }
        let names = blockers.map { $0 == .host ? "host check" : $0.rawValue }
        let list = wanted.count == 1 ? wanted[0] : wanted.dropLast().joined(separator: ", ") + " and " + wanted[wanted.count - 1]
        return OperatorLine(fitted("waiting to merge · " + names.joined(separator: ", ")),
                            tooltip: "\(request.prefix(1).uppercased() + request.dropFirst()) merges once it has \(list).")
    }

    /// `text` cut to `maxLength` characters, its last one an ellipsis when anything was cut.
    static func fitted(_ text: String) -> String {
        text.count <= maxLength ? text : String(text.prefix(maxLength - 1)) + "…"
    }
}
