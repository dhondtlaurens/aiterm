import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// What the app keeps of the helper's usage readings, Antigravity's among them.
@MainActor
struct LiveSessionsUsageTests {
    private func reading(_ percent: Int, at updatedAt: Int) -> Usage {
        Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: percent, resetsAt: 2_000_000), spend: nil, updatedAt: updatedAt)
    }

    @Test func antigravitysReadingIsKept() {
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty))
        live.handle(.usageChanged(UsageSnapshot([.agy: reading(12, at: 100)])))
        #expect(live.usage[.agy] == reading(12, at: 100))
        #expect(!live.usageUnavailable.contains(.agy))
    }

    /// A reconnected helper that has heard nothing from Antigravity yet keeps the last reading, and says the feed is gone.
    @Test func aReconnectWithoutAReadingKeepsTheLastOne() {
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty))
        live.handle(.usageChanged(UsageSnapshot([.agy: reading(12, at: 100)])))
        live.handle(.usageChanged(.empty))
        #expect(live.usage[.agy] == reading(12, at: 100))
        #expect(live.usageUnavailable.contains(.agy))
    }

    /// A cache in memory, standing in for `usage.json` across two app runs.
    private final class Kept: @unchecked Sendable {
        var snapshot = UsageSnapshot.empty
        var saves = 0
        var cache: UsageCache {
            UsageCache(load: { self.snapshot }, save: { self.snapshot = $0; self.saves += 1 })
        }
    }

    @Test(.blocking) func shutdownDrainsTheLatestReadingBehindABlockedWrite() async throws {
        let folder = try ScratchFolder.make("usage-shutdown-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = UsageCache.file(folder.appendingPathComponent("usage.json"))
        let entered = TestLatch(), release = DispatchSemaphore(value: 0)
        let writes = Mutex<[Int]>([])
        let cache = UsageCache(load: file.load, save: { snapshot in
            #expect(!Thread.isMainThread)
            let stamp = snapshot[.codex]?.updatedAt ?? 0
            writes.withLock { $0.append(stamp) }
            if stamp == 1 {
                entered.signal()
                #expect(release.wait(timeout: .now() + TestDeadline.seconds) == .success)
            }
            file.save(snapshot)
        })
        let controller = AppController(preferences: .scratch(), usageCache: cache)
        func send(_ stamp: Int) {
            controller.live.handle(.usageChanged(UsageSnapshot([.codex: reading(stamp, at: stamp)])))
        }
        send(1)
        await entered.wait()
        send(2)
        send(3)
        release.signal()
        controller.shutdown()
        #expect(writes.withLock { $0 } == [1, 3])
        #expect(file.load()[.codex] == reading(3, at: 3))
    }

    /// The restart: what one run received is what the next one starts from, before any status line ticks.
    @Test func aReadingSurvivesARestart() {
        let kept = Kept()
        let first = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        first.handle(.usageChanged(UsageSnapshot([.claude: reading(40, at: 90), .agy: reading(12, at: 100)])))
        let next = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        #expect(next.usage == UsageSnapshot([.claude: reading(40, at: 90), .agy: reading(12, at: 100)]))
    }

    /// After the restart the helper starts empty, then hears from the agents: a newer reading replaces the kept one, an
    /// older one (a Codex rollout written before the restart) does not.
    @Test func theHelpersReadingsAreMergedOverAKeptOne() {
        let kept = Kept()
        kept.snapshot = UsageSnapshot([.codex: reading(50, at: 200), .agy: reading(12, at: 100)])
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        live.handle(.usageChanged(.empty))
        #expect(live.usage[.agy] == reading(12, at: 100))
        live.handle(.usageChanged(UsageSnapshot([.codex: reading(45, at: 150), .agy: reading(20, at: 300)])))
        #expect(live.usage[.codex] == reading(50, at: 200))
        #expect(live.usage[.agy] == reading(20, at: 300))
        #expect(kept.snapshot[.agy] == reading(20, at: 300))
    }

    /// A restarted helper starts with no reading, so an idle Claude tab's copy from a 5h window that has since reset
    /// is its first, dated on arrival. It cannot replace the open window the app kept, in memory or in `usage.json`.
    @Test func aRestartedHelpersStaleClaudeCopyKeepsTheOpenWindow() {
        let kept = Kept()
        let open = UsageWindow(usedPercent: 33, resetsAt: 10_000)
        kept.snapshot = UsageSnapshot([.claude: Usage(fiveHour: open, sevenDay: UsageWindow(usedPercent: 62, resetsAt: 90_000),
                                                      spend: nil, updatedAt: 1_000)])
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        live.handle(.usageChanged(UsageSnapshot([.claude: Usage(fiveHour: UsageWindow(usedPercent: 47, resetsAt: 900),
                                                                sevenDay: UsageWindow(usedPercent: 58, resetsAt: 90_000),
                                                                spend: nil, updatedAt: 1_200)])))
        #expect(live.usage[.claude]?.fiveHour == open)
        #expect(live.usage[.claude]?.sevenDay == UsageWindow(usedPercent: 62, resetsAt: 90_000))
        #expect(kept.snapshot[.claude]?.fiveHour == open)
    }

    /// Codex's readings are not process copies: a usage reset lowers its window's percentage, and that is taken.
    @Test func aLowerCodexPercentageInTheSameWindowIsTaken() {
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty))
        live.handle(.usageChanged(UsageSnapshot([.codex: reading(80, at: 100)])))
        live.handle(.usageChanged(UsageSnapshot([.codex: reading(0, at: 200)])))
        #expect(live.usage[.codex] == reading(0, at: 200))
    }

    /// Only the helper's readings are kept: a snapshot that sets `usage` itself writes nothing, and a reading that
    /// changes nothing is not written again.
    @Test func onlyANewReadingIsSaved() {
        let kept = Kept()
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        live.usage = UsageSnapshot([.claude: reading(40, at: 90)])
        #expect(kept.saves == 0)
        live.handle(.usageChanged(UsageSnapshot([.agy: reading(12, at: 100)])))
        live.handle(.usageChanged(UsageSnapshot([.agy: reading(12, at: 100)])))
        #expect(kept.saves == 1)
    }

    @Test func anOlderReadingArrivingLateIsIgnored() {
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty))
        live.handle(.usageChanged(UsageSnapshot([.agy: reading(30, at: 200)])))
        live.handle(.usageChanged(UsageSnapshot([.agy: reading(12, at: 100)])))
        #expect(live.usage[.agy] == reading(30, at: 200))
    }
}
