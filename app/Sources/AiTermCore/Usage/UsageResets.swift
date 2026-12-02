import Foundation

/// One usage-limit reset a vendor has granted the account and not yet used: "Full reset", expiring at
/// `expiresAt` (epoch seconds), or never when that is nil.
public struct UsageReset: Equatable, Sendable {
    public var id: String
    public var title: String
    public var expiresAt: Int?

    public init(id: String, title: String, expiresAt: Int?) {
        self.id = id
        self.title = title
        self.expiresAt = expiresAt
    }
}

/// The usage-limit resets a vendor holds for the account, as one read found them (1 Dec 2026). The footer
/// shows how many; its card lists each one's type and expiry; the vendor's usage page is where one is used —
/// AiTerm never uses one.
///
/// `available` is the vendor's own count and stays authoritative: the list may be shorter (the backend caps
/// it), or absent (`detailsKnown` false) when only the count came back. `items` holds the listed resets that
/// can still be used, earliest expiry first and those that never expire last.
public struct UsageResets: Equatable, Sendable {
    public var available: Int
    public var items: [UsageReset]
    public var detailsKnown: Bool
    /// When the read was made, in epoch seconds.
    public var readAt: Int

    public init(available: Int, items: [UsageReset], detailsKnown: Bool, readAt: Int) {
        self.available = available
        self.items = items
        self.detailsKnown = detailsKnown
        self.readAt = readAt
    }

    /// What is left at `epoch`: a listed reset past its expiry is gone, and so is one from the count; the
    /// unlisted part of a capped list is kept, since nothing says when it expires.
    public func remaining(at epoch: Int) -> UsageResets {
        let live = items.filter { ($0.expiresAt ?? .max) > epoch }
        var left = self
        left.available = max(0, available - (items.count - live.count))
        left.items = live
        return left
    }

    /// The `rateLimitResetCredits` summary of a `codex app-server` `account/rateLimits/read` result, the JSON
    /// object it answered with; nil when it holds none or not in the shape Codex 0.172 documents
    /// (`codex app-server generate-json-schema`, `GetAccountRateLimitsResponse`). Only `available` credits
    /// count; a credit listed twice counts once.
    public static func codex(rateLimitsRead result: Data, readAt: Int) -> UsageResets? {
        guard let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
              let summary = object["rateLimitResetCredits"] as? [String: Any],
              let count = integer(summary["availableCount"]), count >= 0 else { return nil }
        guard let credits = summary["credits"] as? [Any] else {
            return UsageResets(available: count, items: [], detailsKnown: false, readAt: readAt)
        }
        var seen = Set<String>()
        let items = credits.compactMap { entry -> UsageReset? in
            guard let credit = entry as? [String: Any], let id = credit["id"] as? String, !id.isEmpty,
                  credit["status"] as? String == "available", seen.insert(id).inserted else { return nil }
            let title = (credit["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return UsageReset(id: id, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? Self.untitled,
                              expiresAt: integer(credit["expiresAt"]))
        }
        .sorted { ($0.expiresAt ?? .max) < ($1.expiresAt ?? .max) }
        return UsageResets(available: max(count, items.count), items: items, detailsKnown: true, readAt: readAt)
    }

    /// A reset the vendor sent without a title.
    public static let untitled = "Usage reset"

    /// A whole number from JSON: `NSNumber` holds both ints and booleans, so a boolean is refused by name.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) < 1e15 else { return nil }
        return number.intValue
    }
}

/// Where a reset reading comes from. The app reads Codex's through `codex app-server`; a test, a snapshot and a
/// machine without Codex read nothing.
public protocol UsageResetsReader: Sendable {
    /// One read, blocking: nil when the vendor cannot say (no CLI, signed out, API-key auth, a failed call).
    func read(now: Int) -> UsageResets?
}

/// Reads nothing: what a test or a snapshot gets unless it passes a reader.
public struct InertUsageResetsReader: UsageResetsReader {
    public init() {}
    public func read(now: Int) -> UsageResets? { nil }
}
