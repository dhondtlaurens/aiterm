import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct WorkerTabsTests {
    func tab(_ state: SessionState, _ work: [WorkItem]) -> WorkerTab {
        var session = SessionInfo.make("main", state: state)
        session.work = work
        return WorkerTab(key: nil, agent: .claude, model: "opus", session: session)
    }

    /// Only work that holds the turn keeps a worker at work; what the card shows beside it does not.
    @Test func onlyWorkThatHoldsTheTurnKeepsAWorkerAtWork() {
        let child = WorkItem(kind: .subagent, text: "Review the fix", holdsTurn: true)
        let working = tab(.working, [child])
        #expect(working.isStillAtWork && working.background == ["Review the fix"])
        let ended = tab(.done, [WorkItem(kind: .shell, text: "npm run dev", holdsTurn: true)])
        #expect(ended.isStillAtWork && ended.background == ["npm run dev"])
        let shown = tab(.done, [WorkItem(kind: .shell, text: "npm test", holdsTurn: false),
                                WorkItem(kind: .subagent, text: "explorer", holdsTurn: false)])
        #expect(!shown.isStillAtWork && shown.background.isEmpty)
    }

    @Test func aDisplayDescriptionDoesNotChangeOperatorWorkTextOrReadiness() {
        let raw = WorkItem(kind: .shell, text: "scripts/test.sh", holdsTurn: true)
        var described = raw
        described.displayLabel = "Run full validation"
        let before = tab(.done, [raw]), after = tab(.done, [described])
        #expect(after.background == before.background && after.background == ["scripts/test.sh"])
        #expect(after.isStillAtWork == before.isStillAtWork)
        described.holdsTurn = false
        #expect(!tab(.done, [described]).isStillAtWork)
    }

    /// A tab a workflow keyed itself is a helper on any task, driven or your own: a `worker:` key is an Operator extra
    /// tab, an unkeyed tab is one of the task's own, and another task's tab is none of its helpers.
    @Test(arguments: [false, true])
    func aWorkflowsKeyedTabIsAHelperOnEveryTask(driven: Bool) {
        var task = TaskItem.make(project: UUID())
        if driven { task.signalTask = .make(item: .ticket(site: "https://jira.example", key: "SHOP-1")) }
        let review = SessionInfo.make("review", tabIndex: 1, task: task.id, agent: .agy, state: .working, tabKey: "psg-review-1")
        let extra = SessionInfo.make("extra", tabIndex: 2, task: task.id, state: .working, tabKey: WorkerTab.daemonKey("check"))
        let main = SessionInfo.make("main", task: task.id, state: .idle)
        let elsewhere = SessionInfo.make("elsewhere", task: UUID(), agent: .agy, tabKey: "psg-review-2")
        #expect(task.isUnderOperator == driven)
        #expect(task.isHelper(review) && !task.isHelper(extra) && !task.isHelper(main) && !task.isHelper(elsewhere))
        #expect(TaskItem.isHelper(review) && !TaskItem.isHelper(extra) && !TaskItem.isHelper(main))
    }
}
