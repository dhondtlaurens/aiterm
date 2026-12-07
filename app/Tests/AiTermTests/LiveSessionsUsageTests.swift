import Foundation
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
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(12, at: 100))))
        #expect(live.usage.agy == reading(12, at: 100))
        #expect(!live.usageUnavailable.contains(.agy))
    }

    /// A reconnected helper that has heard nothing from Antigravity yet keeps the last reading, and says the feed is gone.
    @Test func aReconnectWithoutAReadingKeepsTheLastOne() {
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(12, at: 100))))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: nil)))
        #expect(live.usage.agy == reading(12, at: 100))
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

    /// The restart: what one run received is what the next one starts from, before any status line ticks.
    @Test func aReadingSurvivesARestart() {
        let kept = Kept()
        let first = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        first.handle(.usageChanged(UsageSnapshot(claude: reading(40, at: 90), codex: nil, agy: reading(12, at: 100))))
        let next = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        #expect(next.usage == UsageSnapshot(claude: reading(40, at: 90), codex: nil, agy: reading(12, at: 100)))
    }

    /// After the restart the helper starts empty, then hears from the agents: a newer reading replaces the kept one, an
    /// older one (a Codex rollout written before the restart) does not.
    @Test func theHelpersReadingsAreMergedOverAKeptOne() {
        let kept = Kept()
        kept.snapshot = UsageSnapshot(claude: nil, codex: reading(50, at: 200), agy: reading(12, at: 100))
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        live.handle(.usageChanged(.empty))
        #expect(live.usage.agy == reading(12, at: 100))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: reading(45, at: 150), agy: reading(20, at: 300))))
        #expect(live.usage.codex == reading(50, at: 200))
        #expect(live.usage.agy == reading(20, at: 300))
        #expect(kept.snapshot.agy == reading(20, at: 300))
    }

    /// Only the helper's readings are kept: a snapshot that sets `usage` itself writes nothing, and a reading that
    /// changes nothing is not written again.
    @Test func onlyANewReadingIsSaved() {
        let kept = Kept()
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty), usageCache: kept.cache)
        live.usage = UsageSnapshot(claude: reading(40, at: 90), codex: nil)
        #expect(kept.saves == 0)
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(12, at: 100))))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(12, at: 100))))
        #expect(kept.saves == 1)
    }

    @Test func anOlderReadingArrivingLateIsIgnored() {
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(30, at: 200))))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(12, at: 100))))
        #expect(live.usage.agy == reading(30, at: 200))
    }
}
