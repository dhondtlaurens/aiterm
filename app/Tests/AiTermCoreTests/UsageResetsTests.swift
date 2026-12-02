import Testing
import Foundation
@testable import AiTermCore

@Suite struct UsageResetsTests {
    /// Tue 1 Dec 2026 12:00 in Brussels.
    let now = 1_796_122_800
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return calendar
    }()
    var date: Date { Date(timeIntervalSince1970: TimeInterval(now)) }

    /// The shape `codex app-server` answered `account/rateLimits/read` with on 1 Dec 2026, ids shortened.
    static let liveSample = """
    {"rateLimits": {"limitId": "codex", "primary": {"usedPercent": 1, "windowDurationMins": 10080, "resetsAt": 1796767107}},
     "rateLimitResetCredits": {"availableCount": 3, "credits": [
       {"id": "c2", "resetType": "codexRateLimits", "status": "available", "grantedAt": 1794522210, "expiresAt": 1797114210,
        "title": "Full reset", "description": "Thanks for using Codex! You've been granted one free rate limit reset."},
       {"id": "c1", "resetType": "codexRateLimits", "status": "available", "grantedAt": 1795538790, "expiresAt": 1796229930,
        "title": "Full reset", "description": "Thanks for using Codex!"},
       {"id": "c3", "resetType": "codexRateLimits", "status": "available", "grantedAt": 1795673075, "expiresAt": 1798265075,
        "title": "Full reset", "description": null}]},
     "rateLimitUpsell": null}
    """

    func parse(_ json: String) -> UsageResets? { UsageResets.codex(rateLimitsRead: Data(json.utf8), readAt: now) }
    func summary(_ resets: UsageResets, at epoch: Int? = nil) -> UsageResetsSummary? {
        SidebarModel.resetsSummary(resets, vendor: .codex, now: Date(timeIntervalSince1970: TimeInterval(epoch ?? now)), calendar: calendar)
    }

    @Test func theLiveSampleReadsAsThreeFullResetsEarliestFirst() throws {
        let resets = try #require(parse(Self.liveSample))
        #expect(resets.available == 3)
        #expect(resets.detailsKnown)
        #expect(resets.items.map(\.id) == ["c1", "c2", "c3"])
        #expect(resets.items.map(\.title) == ["Full reset", "Full reset", "Full reset"])
        #expect(resets.items.map(\.expiresAt) == [1_796_229_930, 1_797_114_210, 1_798_265_075])
    }

    @Test func onlyAnAvailableCreditCountsAndARepeatedOneCountsOnce() throws {
        let resets = try #require(parse("""
        {"rateLimitResetCredits": {"availableCount": 1, "credits": [
          {"id": "a", "status": "available", "grantedAt": 1, "expiresAt": 1796229930, "title": "Full reset"},
          {"id": "a", "status": "available", "grantedAt": 1, "expiresAt": 1796229930, "title": "Full reset"},
          {"id": "b", "status": "redeeming", "grantedAt": 1, "expiresAt": 1796229930, "title": "Full reset"},
          {"id": "c", "status": "redeemed", "grantedAt": 1, "expiresAt": 1796229930, "title": "Full reset"},
          {"id": "d", "status": "unknown", "grantedAt": 1, "title": "Full reset"},
          {"status": "available", "title": "no id"}]}}
        """))
        #expect(resets.items.map(\.id) == ["a"])
        #expect(resets.available == 1)
    }

    @Test func aMissingTitleAndANeverExpiringCreditAreReadAsSuch() throws {
        let resets = try #require(parse("""
        {"rateLimitResetCredits": {"availableCount": 2, "credits": [
          {"id": "n", "status": "available", "grantedAt": 1, "expiresAt": null, "title": null},
          {"id": "e", "status": "available", "grantedAt": 1, "expiresAt": 1796229930, "title": "  "}]}}
        """))
        #expect(resets.items.map(\.id) == ["e", "n"])
        #expect(resets.items.map(\.title) == [UsageResets.untitled, UsageResets.untitled])
        #expect(resets.items.map(\.expiresAt) == [1_796_229_930, nil])
    }

    @Test func aCountWithoutDetailsAndAMalformedSummary() throws {
        let countOnly = try #require(parse(#"{"rateLimitResetCredits": {"availableCount": 3, "credits": null}}"#))
        #expect(countOnly.available == 3 && countOnly.items.isEmpty && !countOnly.detailsKnown)
        #expect(parse(#"{"rateLimitResetCredits": null}"#) == nil)
        #expect(parse(#"{"rateLimits": {}}"#) == nil)
        #expect(parse(#"{"rateLimitResetCredits": {"availableCount": true}}"#) == nil)
        #expect(parse(#"{"rateLimitResetCredits": {"availableCount": -1}}"#) == nil)
        #expect(parse(#"{"rateLimitResetCredits": {"availableCount": 1.5}}"#) == nil)
        #expect(parse("not json") == nil)
    }

    @Test func aListedResetPastItsExpiryLeavesTheCount() throws {
        let resets = try #require(parse(Self.liveSample))
        // Past the first expiry, 2 Dec 17:45.
        #expect(resets.remaining(at: 1_796_229_930).available == 2)
        #expect(resets.remaining(at: 1_796_229_930).items.map(\.id) == ["c2", "c3"])
        #expect(resets.remaining(at: 1_798_265_075).available == 0)
        #expect(summary(resets, at: 1_798_265_075)?.badge == "0 resets")
        // Capped: three held, two listed, both expired: the unlisted one is still held.
        let capped = UsageResets(available: 3, items: [UsageReset(id: "a", title: "Full reset", expiresAt: now + 10),
                                                       UsageReset(id: "b", title: "Full reset", expiresAt: now + 20)],
                                 detailsKnown: true, readAt: now)
        #expect(summary(capped, at: now + 20)?.badge == "1 reset")
        #expect(summary(capped, at: now + 20)?.note == "Expiry details unavailable")
        #expect(summary(capped, at: now + 10)?.note == "Showing 1 of 2 · the rest on the usage page")
    }

    @Test func expiriesNameTheirDateOnceTheWeekdayIsNoLongerEnough() {
        // The live sample from Tue 1 Dec: Wed 2, Sat 12 and Sat 26 Dec.
        #expect(SidebarModel.fmtExpiry(1_796_229_930, now: date, calendar: calendar) == "Wed 17:45")
        #expect(SidebarModel.fmtExpiry(1_797_114_210, now: date, calendar: calendar) == "Sat 12 Dec 23:23")
        #expect(SidebarModel.fmtExpiry(1_798_265_075, now: date, calendar: calendar) == "Sat 26 Dec 07:04")
        #expect(SidebarModel.fmtExpiry(now + 3600, now: date, calendar: calendar) == "13:00")
        // Six days on keeps the weekday alone; seven days on would repeat today's.
        #expect(SidebarModel.fmtExpiry(now + 6 * 86_400, now: date, calendar: calendar) == "Mon 12:00")
        #expect(SidebarModel.fmtExpiry(now + 7 * 86_400, now: date, calendar: calendar) == "Tue 8 Dec 12:00")
        #expect(SidebarModel.fmtExpiry(1_796_229_930, now: date, calendar: calendar, inFull: true) == "Wednesday 17:45")
        #expect(SidebarModel.fmtExpiry(1_798_265_075, now: date, calendar: calendar, inFull: true) == "Saturday 26 December 07:04")
    }

    @Test func theSummarySaysTheCountAndEachResetsExpiry() throws {
        let resets = try #require(parse(Self.liveSample))
        let card = try #require(summary(resets))
        #expect(card.badge == "3 resets")
        #expect(card.heading == "Codex usage resets")
        #expect(card.availability == "Available 3")
        #expect(card.lines.map(\.expiry) == ["expires Wed 17:45", "expires Sat 12 Dec 23:23", "expires Sat 26 Dec 07:04"])
        #expect(card.lines.map(\.soon) == [false, false, false])
        #expect(card.lines.first?.spoken == "Full reset, expires Wednesday 17:45")
        #expect(card.spoken == "3 Codex usage resets, the first expires Wednesday 17:45")
        #expect(card.note == nil)
        #expect(card.usagePage == URL(string: "https://chatgpt.com/settings/usage"))
        // Within a day of 2 Dec 17:45 the first turns amber.
        let tomorrow = try #require(summary(resets, at: 1_796_229_930 - 86_400))
        #expect(tomorrow.lines.map(\.soon) == [true, false, false])
    }

    @Test func oneResetAndACountWithoutDetails() throws {
        let one = UsageResets(available: 1, items: [UsageReset(id: "n", title: "Full reset", expiresAt: nil)], detailsKnown: true, readAt: now)
        let card = try #require(summary(one))
        #expect(card.badge == "1 reset")
        #expect(card.spoken == "1 Codex usage reset")
        #expect(card.lines.map(\.expiry) == ["no expiry"])
        let countOnly = try #require(summary(UsageResets(available: 3, items: [], detailsKnown: false, readAt: now)))
        #expect(countOnly.badge == "3 resets" && countOnly.lines.isEmpty)
        #expect(countOnly.note == "Expiry details unavailable")
        let none = try #require(summary(UsageResets(available: 0, items: [], detailsKnown: true, readAt: now)))
        #expect(none.badge == "0 resets" && none.count == 0)
        #expect(none.note == "No resets available")
        #expect(none.spoken == "No Codex usage resets")
        #expect(none.availability == "Available 0")
    }

    @Test func theVendorRowsCarryTheResetsOfTheirVendorOnly() throws {
        let resets = try #require(parse(Self.liveSample))
        let rows = SidebarModel.usageVendorRows(.empty, now: date, calendar: calendar, resets: [.codex: resets])
        #expect(rows.first { $0.vendor == .claude }?.resets == nil)
        #expect(rows.first { $0.vendor == .codex }?.resets?.badge == "3 resets")
        #expect(SidebarModel.usageVendorRows(.empty, now: date, calendar: calendar).allSatisfy { $0.resets == nil })
    }
}
