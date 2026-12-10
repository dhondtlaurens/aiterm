import Foundation
import Testing
@testable import AiTermCore

/// A Claude reading is one process's own copy of the account's limits, from its last API reply: an idle tab's copy
/// can carry a window that has since reset, or an older, lower percentage of the open one.
@Suite struct UsageProcessCopyTests {
    private let now = 1_796_854_000
    private let fiveHourReset = 1_796_864_400, weekReset = 1_797_177_600

    private func usage(_ fiveHour: UsageWindow?, _ sevenDay: UsageWindow? = nil, spend: UsageWindow? = nil, at: Int) -> Usage {
        Usage(fiveHour: fiveHour, sevenDay: sevenDay, spend: spend, updatedAt: at)
    }

    @Test func aCopyFromAResetWindowKeepsTheOpenOne() {
        let kept = usage(UsageWindow(usedPercent: 33, resetsAt: fiveHourReset), UsageWindow(usedPercent: 62, resetsAt: weekReset), at: now)
        let copy = usage(UsageWindow(usedPercent: 47, resetsAt: now - 7_600), UsageWindow(usedPercent: 64, resetsAt: weekReset), at: now + 30)
        #expect(kept.mergingProcessCopy(copy)
                == usage(UsageWindow(usedPercent: 33, resetsAt: fiveHourReset), UsageWindow(usedPercent: 64, resetsAt: weekReset), at: now + 30))
    }

    @Test func anOlderCopyOfTheSameWindowKeepsTheHigherPercentage() {
        let kept = usage(UsageWindow(usedPercent: 33, resetsAt: fiveHourReset), at: now)
        #expect(kept.mergingProcessCopy(usage(UsageWindow(usedPercent: 25, resetsAt: fiveHourReset), at: now + 5)).fiveHour
                == UsageWindow(usedPercent: 33, resetsAt: fiveHourReset))
        #expect(kept.mergingProcessCopy(usage(UsageWindow(usedPercent: 35, resetsAt: fiveHourReset), at: now + 5)).fiveHour
                == UsageWindow(usedPercent: 35, resetsAt: fiveHourReset))
    }

    @Test func aCopyFromANewerWindowReplacesTheKeptOne() {
        let kept = usage(UsageWindow(usedPercent: 90, resetsAt: now + 60), at: now)
        #expect(kept.mergingProcessCopy(usage(UsageWindow(usedPercent: 2, resetsAt: now + 18_060), at: now + 120)).fiveHour
                == UsageWindow(usedPercent: 2, resetsAt: now + 18_060))
    }

    @Test func aWindowWithoutAResetTimeIsTakenAsReported() {
        let kept = usage(nil, spend: UsageWindow(usedPercent: 40, resetsAt: nil), at: now)
        #expect(kept.mergingProcessCopy(usage(nil, spend: UsageWindow(usedPercent: 5, resetsAt: nil), at: now + 5)).spend
                == UsageWindow(usedPercent: 5, resetsAt: nil))
    }

    @Test func onlyClaudesReadingsAreProcessCopies() {
        #expect(AgentKind.allCases.filter { $0.harness.usageFromProcessCopies } == [.claude])
    }
}
