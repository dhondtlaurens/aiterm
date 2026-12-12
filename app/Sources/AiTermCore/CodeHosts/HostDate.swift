import Foundation
import Synchronization

/// Dates exchanged with the code hosts and Jira, using formatters constructed once.
enum HostDate {
    private struct InternetDates {
        let fractional = ISO8601DateFormatter()
        let whole = ISO8601DateFormatter()

        init() {
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        }
    }

    private static let internet = Mutex(InternetDates())
    private static let jiraFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        return formatter
    }()

    static func iso8601(_ text: String) -> Date? {
        internet.withLock { $0.fractional.date(from: text) ?? $0.whole.date(from: text) }
    }
    static func jira(_ text: String) -> Date? { jiraFormatter.date(from: text) }
    static func iso8601String(from date: Date) -> String { internet.withLock { $0.whole.string(from: date) } }
}
