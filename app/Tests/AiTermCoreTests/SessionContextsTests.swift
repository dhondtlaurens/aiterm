import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

/// The context fill each row keeps per provider (`SessionContexts`), as the tabs report it. The
/// app's `LiveSessions` feeds it the helper's events; these are the same rules on the value alone.
@Suite struct SessionContextsTests {
    let project = Project.make(name: "Repo", path: "/repo")

    func tab(_ id: String, window: String, task: TaskItem? = nil, agent: SessionAgent, active: Bool, context: Int?) -> SessionInfo {
        var session = SessionInfo.make(id, window: window, task: task?.id, project: project.id, agent: agent, cwd: "/repo",
            active: active)
        session.contextPercent = context
        return session
    }

    @Test func aMalformedTaskTagBelongsToNoRow() {
        var invalid = tab("foreign", window: "w", agent: .claude, active: true, context: 75)
        invalid.taskId = "unknown"
        var contexts = SessionContexts()
        contexts.update(from: [invalid], in: .empty)
        #expect(contexts == SessionContexts())
    }

    @Test func manyTasksKeepTheirOwnActiveTabRegardlessOfOrder() {
        var state = AppState.empty
        state.append(project: project)
        state.tasks = (0..<200).map { TaskItem.make(project: project.id, windowId: "w\($0)") }
        let tabs = state.tasks.enumerated().map { index, task in
            tab("s\(index)", window: "w\(index)", task: task, agent: .claude, active: true, context: index % 100)
        }
        var contexts = SessionContexts()
        contexts.update(from: Array(tabs.reversed()), in: state)
        for (index, task) in state.tasks.enumerated() {
            #expect(contexts.shownTab(forRow: task.id) == "s\(index)")
            #expect(contexts.percents(forRow: task.id) == [.claude: index % 100])
        }
    }

    /// The row follows its shown tab: a tab change switches the value, a tab behind it changes
    /// nothing, a shown tab without a reading clears it, and a row left without tabs keeps its last
    /// values until it leaves the workspace.
    @Test func aTasksContextFollowsItsShownTab() {
        let task = TaskItem.make(project: project.id, worktreePath: "/repo/.worktrees/work", model: "sonnet", windowId: "w1")
        var state = AppState.empty
        state.append(project: project)
        state.tasks = [task]
        var first = tab("a", window: "w1", task: task, agent: .claude, active: true, context: 42)
        var second = tab("b", window: "w1", task: task, agent: .claude, active: false, context: 18)
        second.tabIndex = 1
        var contexts = SessionContexts()
        contexts.update(from: [first, second], in: state)
        #expect(contexts.percents(forRow: task.id) == [.claude: 42])

        first.active = false; second.active = true
        contexts.update(from: [first, second], in: state)
        #expect(contexts.percents(forRow: task.id) == [.claude: 18], "a tab change shows the new tab's own")

        first.contextPercent = 60
        contexts.update(from: [first, second], in: state)
        #expect(contexts.percents(forRow: task.id) == [.claude: 18], "a tab behind the shown one is not shown")

        var codex = tab("c", window: "w1", task: task, agent: .codex, active: true, context: 64)
        codex.tabIndex = 2; second.active = false
        contexts.update(from: [first, second, codex], in: state)
        #expect(contexts.percents(forRow: task.id) == [.claude: 18, .codex: 64])

        codex.contextPercent = nil
        contexts.update(from: [first, second, codex], in: state)
        #expect(contexts.percents(forRow: task.id) == [.claude: 18], "a shown tab without a reading has no context yet")

        contexts.update(from: [], in: state)
        #expect(contexts.percents(forRow: task.id) == [.claude: 18], "a closed window keeps the row's last value")

        state.tasks = []
        contexts.prune(keeping: state)
        #expect(contexts.percents(forRow: task.id).isEmpty)
        #expect(contexts == SessionContexts())
    }

    /// The footer's `ctx` is the active tab's: a busy tab behind it, or a new one in front of it
    /// that has not reported yet, never stands in for it.
    @Test func theFooterShowsTheActiveTabsContext() {
        let task = TaskItem.make(project: project.id, branch: "b", worktreePath: "/w", windowId: "w1")
        var state = AppState.empty
        state.tasks = [task]
        let first = tab("a", window: "w1", task: task, agent: .codex, active: false, context: 80)
        var second = tab("b", window: "w1", task: task, agent: .codex, active: true, context: 12)
        second.tabIndex = 1
        var contexts = SessionContexts()
        func footer(_ tabs: [SessionInfo]) -> Int? {
            contexts.update(from: tabs, in: state)
            return SidebarModel.usageTaskRow(taskId: task.id, agent: .codex, sessions: tabs,
                                             contexts: contexts.percents(forRow: task.id)).context?.percent
        }
        #expect(footer([first, second]) == 12)

        var working = first; working.contextPercent = 89
        #expect(footer([working, second]) == 12, "the busy tab behind is not the one shown")

        var fresh = tab("c", window: "w1", task: task, agent: .codex, active: true, context: nil)
        fresh.tabIndex = 2
        var behind = second; behind.active = false
        #expect(footer([working, behind, fresh]) == nil, "a tab that has not reported has no context yet")
    }

    /// A window closes tab by tab, the active one first: the tab left last, never shown, does not
    /// replace what was, and the closed row keeps it.
    @Test func aClosingWindowKeepsWhatItsActiveTabShowed() {
        let task = TaskItem.make(project: project.id, branch: "b", worktreePath: "/w", windowId: "w1")
        var state = AppState.empty
        state.tasks = [task]
        let active = tab("a", window: "w1", task: task, agent: .claude, active: true, context: 42)
        var behind = tab("b", window: "w1", task: task, agent: .claude, active: false, context: 18)
        behind.tabIndex = 1
        var contexts = SessionContexts()
        contexts.update(from: [active, behind], in: state)
        contexts.update(from: [behind], in: state)
        contexts.update(from: [], in: state)
        #expect(contexts.percents(forRow: task.id) == [.claude: 42])
    }

    /// The footer's mark and its `ctx` speak for the same tab: with a helper in front, the tab
    /// shown before, whose readings still count; with two windows each naming an active tab, the
    /// first listed.
    @Test func theFooterAndItsContextSpeakForTheSameTab() {
        let task = TaskItem.make(project: project.id, branch: "b", worktreePath: "/w", windowId: "w1")
        var state = AppState.empty
        state.tasks = [task]
        var contexts = SessionContexts()
        func footer(_ tabs: [SessionInfo]) -> UsageTaskRow {
            contexts.update(from: tabs, in: state)
            return SidebarModel.usageTaskRow(taskId: task.id, agent: .claude, sessions: tabs,
                                             contexts: contexts.percents(forRow: task.id),
                                             shown: contexts.shownTab(forRow: task.id))
        }
        let first = tab("a", window: "w1", task: task, agent: .codex, active: false, context: 80)
        var second = tab("b", window: "w1", task: task, agent: .claude, active: true, context: 12)
        second.tabIndex = 1
        #expect(footer([first, second]) == UsageTaskRow(agent: .claude, context: UsageLine(window: .context, percent: 12, reset: nil, warning: false)))

        var helper = tab("h", window: "w1", task: task, agent: .claude, active: true, context: 50)
        helper.tabKey = "review"; helper.tabIndex = 2
        second.active = false
        #expect(footer([first, second, helper]).context?.percent == 12, "a helper in front keeps the tab shown before")
        #expect(footer([first, second, helper]).agent == .claude)
        second.contextPercent = 15
        #expect(footer([first, second, helper]).context?.percent == 15, "whose readings still count")

        #expect(footer([first, helper]).agent == .codex && footer([first, helper]).context?.percent == 80,
                "the tab shown before gone, with a helper in front: the first tab, for both")
        var fresh = SessionContexts()
        swap(&contexts, &fresh)
        #expect(footer([first, helper]).context?.percent == 80, "and so on a start with the helper in front")

        var detached = tab("d", window: "w9", task: task, agent: .codex, active: true, context: 30)
        detached.tabIndex = 0
        second.active = true
        let both = footer([detached, first, second])
        #expect(both.agent == .codex && both.context?.percent == 30, "two active tabs: the first listed, for both")
    }

    @Test func theOperatorsContextBelongsToItsOwnRow() {
        let run = OperatorSession(createdAt: Date())
        let row = OperatorSession.rowID
        var state = AppState.empty
        state.operatorSession = run
        var session = tab("operator", window: "operator-window", agent: .claude, active: true, context: 42)
        session.taskId = run.id.uuidString
        var contexts = SessionContexts()
        contexts.update(from: [session], in: state)
        #expect(contexts.percents(forRow: row) == [.claude: 42])
        #expect(contexts.percents(forRow: run.id).isEmpty, "the heading's id is not the selected row's id")

        var compacted = session
        compacted.contextPercent = 12
        contexts.update(from: [compacted], in: state)
        contexts.prune(keeping: state)
        #expect(contexts.percents(forRow: row) == [.claude: 12])

        state.operatorSession = nil
        contexts.prune(keeping: state)
        #expect(contexts == SessionContexts())
    }

    /// A terminal's tabs carry no task tag, so they are matched on the window; a tab tagged with a
    /// task the workspace does not have counts for no row.
    @Test func aTerminalsContextIsMatchedOnItsWindow() {
        let terminal = TerminalItem(id: UUID(), projectId: project.id, name: "Terminal", windowId: "w2", createdAt: Date(timeIntervalSince1970: 0))
        let other = TerminalItem(id: UUID(), projectId: project.id, name: "Terminal 2", windowId: "w3", createdAt: Date(timeIntervalSince1970: 0))
        var state = AppState.empty
        state.terminals = [terminal, other]
        var contexts = SessionContexts()
        let shell = tab("t", window: "w2", agent: .shell, active: true, context: nil)
        contexts.update(from: [shell], in: state)
        #expect(contexts.percents(forRow: terminal.id).isEmpty)

        var claude = shell; claude.agent = .claude
        contexts.update(from: [claude], in: state)
        #expect(contexts.percents(forRow: terminal.id).isEmpty, "the agent has not reported yet")
        var reporting = claude; reporting.contextPercent = 12
        contexts.update(from: [reporting], in: state)
        #expect(contexts.percents(forRow: terminal.id) == [.claude: 12])
        #expect(contexts.percents(forRow: other.id).isEmpty, "another terminal's window is not this one")

        let stranger = TaskItem.make(project: project.id, title: "Gone", branch: "b", worktreePath: "/w", windowId: "w2")
        let before = contexts
        contexts.update(from: [reporting, tab("x", window: "w2", task: stranger, agent: .claude, active: true, context: 90)], in: state)
        #expect(contexts == before, "a tab tagged with a task the workspace lacks is not the terminal's")
    }
}
