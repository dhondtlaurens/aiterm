import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm

/// Hands out its readings in order, repeating the last, and counts the reads.
private final class ScriptedResetsReader: UsageResetsReader, @unchecked Sendable {
    private let readings: Mutex<[UsageResets?]>
    private let reads = Mutex(0)
    init(_ readings: [UsageResets?]) { self.readings = Mutex(readings) }
    var count: Int { reads.withLock { $0 } }
    func read(now: Int) -> UsageResets? {
        reads.withLock { $0 += 1 }
        return readings.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
    }
}

@MainActor
struct UsageResetsMonitorTests {
    private let start = Date(timeIntervalSince1970: 1_796_122_800)
    private func resets(_ available: Int, at date: Date) -> UsageResets {
        UsageResets(available: available, items: [], detailsKnown: false, readAt: Int(date.timeIntervalSince1970))
    }

    @Test func aFailedReadKeepsTheLastGoodOneUntilItIsTwoHoursOld() async {
        var now = start
        let reader = ScriptedResetsReader([resets(3, at: start), nil])
        let monitor = UsageResetsMonitor(readers: [.codex: reader], clock: { now })
        await monitor.read()
        #expect(monitor.byVendor[.codex]?.available == 3)
        #expect(monitor.byVendor.keys.sorted { $0.rawValue < $1.rawValue } == [.codex])
        now = start.addingTimeInterval(60 * 60)
        await monitor.read()
        #expect(monitor.byVendor[.codex]?.available == 3)
        now = start.addingTimeInterval(2 * 60 * 60)
        await monitor.read()
        #expect(monitor.byVendor[.codex] == nil)
        #expect(monitor.byVendor.isEmpty)
    }

    @Test func aGoodReadReplacesTheLastEvenWithNone() async {
        let reader = ScriptedResetsReader([resets(3, at: start), resets(0, at: start)])
        let monitor = UsageResetsMonitor(readers: [.codex: reader], clock: { [start] in start })
        await monitor.read()
        await monitor.read()
        #expect(monitor.byVendor[.codex]?.available == 0)
    }

    @Test func openingTheCardTwiceWithinHalfAMinuteReadsOnce() async {
        var now = start
        let reader = ScriptedResetsReader([resets(1, at: start)])
        let monitor = UsageResetsMonitor(readers: [.codex: reader], clock: { now })
        #expect(monitor.refresh())
        #expect(!monitor.refresh())
        now = start.addingTimeInterval(29)
        #expect(!monitor.refresh())
        now = start.addingTimeInterval(30)
        // The first read may still be running; once it is done a refresh past the window starts another.
        while reader.count < 1 || monitor.byVendor[.codex] == nil { await Task.yield() }
        #expect(monitor.refresh())
    }
}
