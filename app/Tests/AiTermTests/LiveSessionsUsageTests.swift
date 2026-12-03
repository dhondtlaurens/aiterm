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

    @Test func anOlderReadingArrivingLateIsIgnored() {
        let live = LiveSessions(workspace: WorkspaceStore.holding(.empty))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(30, at: 200))))
        live.handle(.usageChanged(UsageSnapshot(claude: nil, codex: nil, agy: reading(12, at: 100))))
        #expect(live.usage.agy == reading(30, at: 200))
    }
}
