import Foundation
import Testing
@testable import AiTermCore

/// The last usage readings, kept on disk so a restart does not empty the footer until a status line ticks.
struct UsageCacheTests {
    private func scratchURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("usage-cache-\(UUID().uuidString)/usage.json")
    }

    private func reading(_ percent: Int, at updatedAt: Int) -> Usage {
        Usage(fiveHour: UsageWindow(usedPercent: percent / 2, resetsAt: nil),
              sevenDay: UsageWindow(usedPercent: percent, resetsAt: 2_000_000), spend: nil, updatedAt: updatedAt)
    }

    @Test func aSnapshotSurvivesASaveAndALoad() throws {
        let url = scratchURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let snapshot = UsageSnapshot([.claude: reading(40, at: 100), .agy: reading(12, at: 200)])
        UsageCache.file(url).save(snapshot)
        #expect(UsageCache.file(url).load() == snapshot)
    }

    /// A failed retrieval belongs to the run that had it, not to the next launch.
    @Test func aRetrievalFailureIsNotSaved() throws {
        let url = scratchURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var failing = reading(30, at: 100)
        failing.retrievalFailure = UsageRetrievalFailure(message: "rollout unreadable", at: 120)
        UsageCache.file(url).save(UsageSnapshot([.codex: failing]))
        #expect(UsageCache.file(url).load()[.codex] == reading(30, at: 100))
    }

    @Test func aMissingFileLoadsAsEmpty() {
        #expect(UsageCache.file(scratchURL()).load() == .empty)
    }

    /// The file is a cache: one this build cannot read is no reading, and the next save replaces it.
    @Test func anUnreadableFileLoadsAsEmptyAndIsReplaced() throws {
        let url = scratchURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
        #expect(UsageCache.file(url).load() == .empty)
        let snapshot = UsageSnapshot([.claude: reading(40, at: 100)])
        UsageCache.file(url).save(snapshot)
        #expect(UsageCache.file(url).load() == snapshot)
    }

    /// A vendor or key another build added is not a reason to lose the readings this build knows.
    @Test func anUnknownVendorAndKeyAreIgnored() throws {
        let url = scratchURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"readings":[{"vendor":"claude","usage":{"sevenDay":{"usedPercent":40,"resetsAt":2000000},"updatedAt":100}},{"vendor":"future-agent","usage":{"updatedAt":5}}],"extra":1}"#.utf8)
            .write(to: url)
        let loaded = UsageCache.file(url).load()
        #expect(loaded[.claude] == Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 40, resetsAt: 2_000_000), spend: nil, updatedAt: 100))
        #expect(loaded[.codex] == nil)
    }

    @Test func noneKeepsNothing() {
        UsageCache.none.save(UsageSnapshot([.claude: reading(40, at: 100)]))
        #expect(UsageCache.none.load() == .empty)
    }

    @Test func theFileLivesInAiTermsSupportFolder() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(AiTermPaths.usageCacheURL(home: home).path == "/Users/someone/Library/Application Support/AiTerm/usage.json")
    }
}
