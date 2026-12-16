import Testing
import Foundation
import Synchronization
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct SidebarModelTests {
    func session(_ id: String, task: String?, agent: SessionAgent, state: SessionState, tab: Int, window: String = "w1", project: UUID? = nil,
                 cwd: String = "", agentCwd: String? = nil, active: Bool = false, context: Int? = nil) -> SessionInfo {
        var session = SessionInfo.make(id, window: window, tabIndex: tab, project: project, agent: agent, state: state, cwd: cwd, active: active)
        session.taskId = task
        session.agentCwd = agentCwd
        session.contextPercent = context
        return session
    }

    @Test func waitingReasonBelongsToTheChosenAskingAgent() {
        let task = TaskItem.make(project: UUID())
        var first = SessionInfo.make("first", tabIndex: 1, task: task.id, state: .needsInput)
        first.statusDetail = "First"
        var split = first
        split.sessionId = "split"; split.statusDetail = "Split"
        var later = SessionInfo.make("later", tabIndex: 2, task: task.id, agent: .codex, state: .needsInput)
        var helper = SessionInfo.make("helper", tabIndex: 0, task: task.id, state: .needsInput, tabKey: "review")
        helper.statusDetail = "Helper"
        func reason() -> WaitReason? { ownRow(task, [helper, later, first, split]).waitReason }
        #expect(reason() == WaitReason(agent: .claude, text: "First"))
        later.active = true
        #expect(reason() == nil)
        later.statusDetail = "Later"
        #expect(reason() == WaitReason(agent: .codex, text: "Later"))
        later.state = .working
        first.agent = .shell
        #expect(reason()?.text == "Split")
        split.state = .done
        #expect(reason() == nil)
    }

    @Test func testAggregateWorstWins() {
        #expect(SidebarModel.aggregate([.idle, .done, .working]) == .working)
        #expect(SidebarModel.aggregate([.working, .needsInput]) == .needsInput)
        #expect(SidebarModel.aggregate([.idle, .done]) == .done)
        #expect(SidebarModel.aggregate([]) == .idle)
    }

    /// A turn that ended with work still running is `background` (proposal Background work on your own tasks B):
    /// seen or not, above done, below working and needs input, and only for the tabs whose turn ended.
    @Test func aTurnThatEndedWithWorkStillRunningIsInTheBackground() {
        let tests = BackgroundJob(kind: .shell, text: "scripts/test.sh all"), ci = BackgroundJob(kind: .monitor, text: "CI on !45")
        var ended = session("s1", task: "t", agent: .claude, state: .done, tab: 1)
        ended.work = [WorkItem(kind: .shell, text: tests.text, holdsTurn: true)]
        #expect(SidebarModel.aggregate(tabs: [ended]) == .background)
        var seen = ended
        seen.state = .idle
        #expect(SidebarModel.aggregate(tabs: [seen]) == .background, "looking at it does not end the work")
        #expect(SidebarModel.aggregate(tabs: [ended, session("s2", task: "t", agent: .codex, state: .done, tab: 0)]) == .background)
        #expect(SidebarModel.aggregate(tabs: [ended, session("s2", task: "t", agent: .codex, state: .working, tab: 0)]) == .working)
        #expect(SidebarModel.aggregate(tabs: [ended, session("s2", task: "t", agent: .codex, state: .needsInput, tab: 0)]) == .needsInput)
        #expect(SidebarModel.aggregate(tabs: [session("s2", task: "t", agent: .codex, state: .done, tab: 0)]) == .done)

        var other = session("s0", task: "t", agent: .claude, state: .done, tab: 0)
        other.work = [WorkItem(kind: .monitor, text: ci.text, holdsTurn: true),
                      WorkItem(kind: .shell, text: "npm run lint", holdsTurn: false)]
        #expect(SidebarModel.backgroundJobs(of: [ended, other]) == [ci, tests], "in tab order, only what holds the turn")
        var restarted = ended
        restarted.state = .working
        #expect(SidebarModel.backgroundJobs(of: [restarted]).isEmpty, "a turn under way waits on nothing yet")
    }

    /// The daemon names each job's kind; one this app does not know reads as a task, described.
    @Test func aBackgroundJobOfAKindNotKnownReadsAsATask() throws {
        let json = #"[{"kind": "shell", "text": "npm run dev", "holdsTurn": true}, {"kind": "teammate", "text": "Reviewer", "holdsTurn": false}]"#
        let items = try JSONDecoder().decode([WorkItem].self, from: Data(json.utf8))
        #expect(items.map(\.job) == [BackgroundJob(kind: .shell, text: "npm run dev"), BackgroundJob(kind: .task, text: "Reviewer")])
    }

    /// The card draws the tabs' whole work lists in tab order; an item that holds no turn never makes a row background.
    @Test func theCardIsEveryTabsWorkAndOnlyWhatHoldsATurnDecidesStatus() {
        let shell = BackgroundJob(kind: .shell, text: "npm test")
        let child = BackgroundJob(kind: .subagent, text: "Review the fix")
        let monitor = BackgroundJob(kind: .monitor, text: "Watch CI")
        var first = session("s1", task: "t", agent: .claude, state: .done, tab: 0)
        first.work = [WorkItem(kind: .shell, text: shell.text, holdsTurn: false)]
        var second = session("s2", task: "t", agent: .claude, state: .working, tab: 1)
        second.work = [WorkItem(kind: .subagent, text: child.text, holdsTurn: true),
                       WorkItem(kind: .monitor, text: monitor.text, holdsTurn: false)]
        // The card names each job's vendor from its tab; status and the Operator never read it.
        #expect(SidebarModel.displayJobs(of: [second, first]) == [shell, child, monitor].map { vendored($0, .claude) })
        #expect(SidebarModel.aggregate(tabs: [first]) == .done, "a shell no Stop listed wakes nothing")
        #expect(SidebarModel.backgroundJobs(of: [first]).isEmpty)
        #expect(SidebarModel.aggregate(tabs: [second, first]) == .working)
        second.state = .done
        #expect(SidebarModel.aggregate(tabs: [second, first]) == .background)
        #expect(SidebarModel.backgroundJobs(of: [second, first]) == [child])
    }

    @Test func displayTestsRequireEndedTurnsAndKeepTheirExistingSuffix() {
        var active = session("active", task: "t", agent: .codex, state: .working, tab: 0)
        active.testActivity = TestActivity(runId: "running", suite: "swift", state: .running)
        #expect(SidebarModel.displayJobs(of: [active]).isEmpty, "a runner lock does not prove background execution")
        var ended = session("ended", task: "t", agent: .claude, state: .done, tab: 1)
        ended.work = [WorkItem(kind: .shell, text: "scripts/test.sh", holdsTurn: true)]
        ended.testActivity = TestActivity(runId: "queued", suite: "daemon", state: .queued)
        #expect(SidebarModel.displayJobs(of: [active, ended]) == ended.work.map { vendored($0.job, .claude) }
                + [BackgroundJob(kind: .shell, text: ended.testActivity!.detail)])
        active.state = .done
        #expect(SidebarModel.displayJobs(of: [active, ended]).map { vendored($0, nil) }
                == SidebarModel.backgroundJobs(of: [active, ended]))
    }

    private func vendored(_ job: BackgroundJob, _ agent: SessionAgent?) -> BackgroundJob {
        var job = job
        job.agent = agent
        return job
    }

    @Test func displayDescriptionsPreserveTabOrderAndRawBackgroundObligations() {
        var first = SessionInfo.make("first", tabIndex: 0, state: .done)
        first.work = [WorkItem(kind: .shell, text: "scripts/test.sh", holdsTurn: true, displayLabel: "Run validation")]
        var second = SessionInfo.make("second", tabIndex: 1, state: .working)
        second.work = [WorkItem(kind: .subagent, text: "default", holdsTurn: false, displayLabel: "Inspect fixture")]
        let display = SidebarModel.displayJobs(of: [second, first])
        #expect(display.map(\.label) == ["Run validation", "Inspect fixture"])
        #expect(display.map(\.text) == ["scripts/test.sh", "default"])
        #expect(SidebarModel.backgroundJobs(of: [second, first]) == [BackgroundJob(kind: .shell, text: "scripts/test.sh")])
        #expect(SidebarModel.aggregate(tabs: [second, first]) == .working)
        second.state = .done
        #expect(SidebarModel.aggregate(tabs: [second, first]) == .background)
    }

    /// A helper tab joins the job that opened it, by that job's id and start; helpers whose job is gone share one line;
    /// one whose job is not known stays a "Background task".
    @Test func aHelperJoinsTheJobThatOpenedIt() {
        let task = TaskItem.make(project: UUID(), title: "Work", windowId: "w")
        var main = SessionInfo.make("main", window: "w", task: task.id, state: .done)
        main.work = [WorkItem(kind: .shell, text: "review", holdsTurn: true, id: "b1", startedAt: 100),
                     WorkItem(kind: .shell, text: "serve", holdsTurn: false, id: "b2", startedAt: 90, port: 3000),
                     WorkItem(kind: .subagent, text: "Build", holdsTurn: false, idle: true, id: "t1", startedAt: 10, idleSince: 60)]
        func helper(_ name: String, _ agent: SessionAgent, _ index: Int, parent: ParentJob?) -> SessionInfo {
            var tab = SessionInfo.make(name, window: "w", task: task.id, agent: agent, state: .working)
            tab.tabIndex = index; tab.tabKey = "psg-review-\(name)"; tab.parentJob = parent
            return tab
        }
        let tabs = [main, helper("a", .codex, 1, parent: ParentJob(id: "b1", startedAt: 100, live: true)),
                    helper("b", .agy, 2, parent: ParentJob(id: "b1", startedAt: 100, live: true)),
                    helper("c", .codex, 3, parent: ParentJob(id: "b1", startedAt: 40, live: false)),
                    helper("d", .agy, 4, parent: ParentJob(id: nil, startedAt: nil, live: true))]
        let jobs = SidebarModel.displayJobs(of: tabs, task: task)
        #expect(jobs.map(\.text) == ["review", "serve", "Build", "Background task", "Reviewer of a stopped round"])
        #expect(jobs.map(\.reviewers) == [[.codex, .agy], [], [], [], [.codex]])
        #expect(jobs.map(\.port) == [nil, 3000, nil, nil, nil] && jobs[2].idleSince == 60)
        #expect(jobs[4].isStoppedRound && jobs[4].startedAt == 40)
        #expect(SidebarModel.backgroundJobs(of: tabs) == [BackgroundJob(kind: .shell, text: "review")], "status reads none of it")
    }

    @Test(arguments: [(0.0, "now"), (59, "now"), (60, "1m"), (3540, "59m"), (3600, "1h"), (6540, "1h 49m"), (86_400, "1d"), (97_200, "1d 3h"), (-5, "now")])
    func aDurationSaysItsTwoLargestParts(seconds: Double, text: String) { #expect(SidebarModel.elapsed(seconds) == text) }

    /// A review a task of your own runs in a tab of its own (the psg script's `psg-review-…` key) is a helper, as on a
    /// driven task: whatever state the reviewer's tab reports, the row follows its main tab, so a turn that ended on the
    /// review's shell is in the background, and the card lists that shell and one "Background task" with the reviewer's
    /// mark. The helper is not one of the row's avatars.
    @Test func anOwnTasksReviewTabIsBackgroundWorkNotTheTaskWorking() {
        let task = TaskItem.make(project: UUID())
        var main = SessionInfo.make("main", tabIndex: 0, task: task.id, state: .idle)
        main.work = [WorkItem(kind: .shell, text: "node adversarial-review.mjs change", holdsTurn: true)]
        let review = SessionInfo.make("review", tabIndex: 1, task: task.id, agent: .agy, state: .working, tabKey: "psg-review-1")
        let row = ownRow(task, [main, review])
        #expect(!task.isUnderOperator)
        #expect(row.status == .background && row.mark == .status(.background) && !row.needsYou)
        #expect(row.background == [BackgroundJob(kind: .shell, text: "node adversarial-review.mjs change", agent: .claude),
                                   BackgroundJob(kind: .agent, text: "Background task", agent: .agy)])
        #expect(row.avatars.marks == [.claude] && row.avatars.overflow == 0)

        var finished = review
        finished.state = .done
        #expect(ownRow(task, [main, finished]).status == .background, "the shell still holds the turn once the review ends")

        main.work = []
        #expect(ownRow(task, [main, review]).status == .idle, "no work listed: the row is what its main tab shows")
        main.state = .done
        let done = ownRow(task, [main, review])
        #expect(done.status == .done && done.background.map(\.label) == ["Background task"])
    }

    /// An Operator extra tab's `worker:` key never makes a helper: on a task of your own (one taken over), it is one of
    /// the row's tabs, so it working is the row working, and its work is listed as itself.
    @Test func anOwnTasksWorkerKeyedTabStillCountsAsTheTaskWorking() {
        let task = TaskItem.make(project: UUID())
        let main = SessionInfo.make("main", tabIndex: 0, task: task.id, state: .done)
        var extra = SessionInfo.make("extra", tabIndex: 1, task: task.id, agent: .codex, state: .working,
                                     tabKey: WorkerTab.daemonKey("check"))
        extra.work = [WorkItem(kind: .subagent, text: "Inspect fixture", holdsTurn: true)]
        let row = ownRow(task, [main, extra])
        #expect(row.status == .working)
        #expect(row.background == [BackgroundJob(kind: .subagent, text: "Inspect fixture", agent: .codex)])
    }

    /// The reviewers a task's helper tabs run show beside its status mark, in tab order, as their own group: the row's
    /// avatars stay its own agents, and its status the main tab's. One per tab, whatever the tab reports: a Codex
    /// reviewer runs with its hooks off and stays idle.
    @Test func aTasksHelperTabsAreItsTrailingGroupNotItsAvatars() {
        let task = TaskItem.make(project: UUID(), worktreePath: "/repo/.worktrees/task")
        let reviewed = "/repo/.worktrees/review"
        var main = SessionInfo.make("main", tabIndex: 0, task: task.id, state: .idle)
        main.work = [WorkItem(kind: .shell, text: "node adversarial-review.mjs change", holdsTurn: true)]
        let codex = SessionInfo.make("codex", tabIndex: 1, task: task.id, agent: .codex, state: .idle, cwd: reviewed, tabKey: "psg-review-1")
        let agy = SessionInfo.make("agy", tabIndex: 2, task: task.id, agent: .agy, state: .working, cwd: reviewed, tabKey: "psg-review-2")
        let row = ownRow(task, [agy, main, codex])
        #expect(row.helperAvatars == AvatarGroup(marks: [.codex, .agy], overflow: 0))
        #expect(row.background.filter { $0.kind == .agent }.map(\.agent) == [.codex, .agy])
        #expect(row.avatars == AvatarGroup(marks: [.claude], overflow: 0))
        #expect(row.status == .background)

        main.work = []
        main.state = .done
        let ended = ownRow(task, [main, agy])
        #expect(ended.status == .done && ended.helperAvatars.marks == [.agy], "the reviewer stays while its tab does")

        let claude = SessionInfo.make("claude", tabIndex: 3, task: task.id, agent: .claude, state: .working, tabKey: "psg-review-3")
        #expect(ownRow(task, [main, codex, agy, claude]).helperAvatars == AvatarGroup(marks: [.codex], overflow: 2),
                "two slots, the last becoming +n")
    }

    /// A `worker:` tab is one of the row's own tabs, and a task without keyed tabs has no trailing group.
    @Test func onlyHelperTabsJoinTheTrailingGroup() {
        let task = TaskItem.make(project: UUID())
        let main = SessionInfo.make("main", tabIndex: 0, task: task.id, state: .done)
        let extra = SessionInfo.make("extra", tabIndex: 1, task: task.id, agent: .codex, state: .working,
                                     tabKey: WorkerTab.daemonKey("check"))
        let row = ownRow(task, [main, extra])
        #expect(row.helperAvatars.marks.isEmpty && row.helperAvatars.overflow == 0)
        #expect(row.avatars.marks == [.claude, .codex])
        #expect(ownRow(task, [main]).helperAvatars.marks.isEmpty)
    }

    /// The helper rule holds on every task, so a driven task's helper joins its trailing group too.
    @Test func aDrivenTasksHelperTabJoinsItsTrailingGroup() {
        var task = TaskItem.make(project: UUID())
        task.signalTask = .make(item: .ticket(site: "https://jira.example", key: "SHOP-1"))
        let main = SessionInfo.make("main", tabIndex: 0, task: task.id, state: .working)
        let review = SessionInfo.make("review", tabIndex: 1, task: task.id, agent: .agy, state: .working, tabKey: "psg-review-1")
        let row = ownRow(task, [main, review])
        #expect(task.isUnderOperator)
        #expect(row.helperAvatars.marks == [.agy] && row.avatars.marks == [.claude])
    }

    private func ownRow(_ task: TaskItem, _ sessions: [SessionInfo]) -> TaskRow {
        SidebarModel.taskRow(task, tabs: SidebarModel.Tabs(sessions), branchByCwd: [:], diffByTask: [:])
    }

    /// The agent takes its turn up again by itself: nothing for Focus View or the Dock badge, and a collapsed
    /// header counts it with working.
    @Test func aRowInTheBackgroundIsNotWaitingOnYou() {
        #expect(!TaskStatus.background.needsAttention)
        #expect(SidebarModel.statusCounts(tasks: [taskRow(.background), taskRow(.working)], terminals: [terminalRow(.background)])
                == [StatusCount(status: .working, count: 3)])
        #expect(SidebarModel.statusCounts([.background, .done, .working, .idle])
                == [StatusCount(status: .idle, count: 1), StatusCount(status: .working, count: 2), StatusCount(status: .done, count: 1)],
                "bare statuses, as a folded section counts its rows, in the same order")
    }

    /// A driven task that waits on the Operator or a person: not yours to act on, not working, and its own chip
    /// between working and needs-input when its section is folded.
    @Test func aWaitingRowIsCountedOnItsOwnAndNeverAsWorking() {
        #expect(!TaskStatus.waiting.needsAttention)
        let counts = SidebarModel.statusCounts(tasks: [taskRow(.waiting), taskRow(.needsInput), taskRow(.working), taskRow(.waiting)])
        #expect(counts == [StatusCount(status: .working, count: 1), StatusCount(status: .waiting, count: 2),
                           StatusCount(status: .needsInput, count: 1)])
        #expect(SidebarModel.statusCountsLabel(counts) == "1 working, 2 waiting, 1 needs input")
    }

    /// A row of your own as `SidebarModel` makes it: it needs you when done or needing input.
    func taskRow(_ status: TaskStatus) -> TaskRow {
        TaskRow(id: UUID(), title: "t", jiraKey: nil, jiraUrl: nil, mr: nil, branch: .none, avatars: AvatarGroup(marks: [], overflow: 0), status: status,
                mark: .status(status), needsYou: status.needsAttention)
    }

    func terminalRow(_ status: TaskStatus) -> TerminalRow {
        TerminalRow(id: UUID(), name: "Terminal", branch: .none, avatars: AvatarGroup(marks: [], overflow: 0), status: status,
                    needsYou: status.needsAttention)
    }

    @Test func testStatusCountsOrderTheLifecycleAndDropEmptyOnes() {
        let rows = [taskRow(.done), taskRow(.needsInput), taskRow(.idle), taskRow(.needsInput), taskRow(.idle), taskRow(.idle)]
        #expect(SidebarModel.statusCounts(tasks: rows) == [StatusCount(status: .idle, count: 3),
                                                    StatusCount(status: .needsInput, count: 2),
                                                    StatusCount(status: .done, count: 1)])
        #expect(SidebarModel.statusCounts(tasks: [taskRow(.working)]) == [StatusCount(status: .working, count: 1)])
        #expect(SidebarModel.statusCounts(tasks: []) == [])
    }

    @Test func testCollapsedStatusCountsIncludeTasksAndTerminals() {
        let counts = SidebarModel.statusCounts(tasks: [taskRow(.done), taskRow(.idle)],
                                               terminals: [terminalRow(.working), terminalRow(.needsInput), terminalRow(.idle)])
        #expect(counts == [StatusCount(status: .idle, count: 2),
                           StatusCount(status: .working, count: 1),
                           StatusCount(status: .needsInput, count: 1),
                           StatusCount(status: .done, count: 1)])
    }

    /// A project with nothing under it has nothing to disclose: it draws collapsed whatever it
    /// stored, and goes back to its stored state as soon as a task or a terminal lands in it.
    @Test func testAProjectWithNoRowsIsCollapsedWhateverItStored() {
        var project = Project.make(name: "Repo", path: "/repo", addedAt: Date())
        let empty = ProjectSection(project: project, tasks: [], terminals: [])
        #expect(empty.isEmpty)
        #expect(empty.collapsed)
        #expect(!ProjectSection(project: project, tasks: [taskRow(.idle)], terminals: []).collapsed)
        #expect(!ProjectSection(project: project, tasks: [], terminals: [terminalRow(.idle)]).collapsed)
        project.collapsed = true
        #expect(ProjectSection(project: project, tasks: [taskRow(.idle)], terminals: []).collapsed)
    }

    /// Focus View (⌘F): a project with a done or a needs-input row opens, every other one with rows folds, and a
    /// project with no rows is left out — it draws collapsed whatever it stored.
    @Test func focusViewOpensOnlyTheProjectsWaitingOnYou() {
        func section(tasks: [TaskRow] = [], terminals: [TerminalRow] = [], collapsed: Bool) -> ProjectSection {
            ProjectSection(project: Project.make(name: "Repo", path: "/repo", addedAt: Date(), collapsed: collapsed), tasks: tasks, terminals: terminals)
        }
        let done = section(tasks: [taskRow(.idle), taskRow(.done)], collapsed: true)
        let asking = section(terminals: [terminalRow(.needsInput)], collapsed: true)
        let busy = section(tasks: [taskRow(.working), taskRow(.idle)], terminals: [terminalRow(.idle)], collapsed: false)
        let empty = section(collapsed: false)
        #expect(SidebarModel.focusView([done, asking, busy, empty])
                == [done.id: false, asking.id: false, busy.id: true])
    }

    /// With nothing waiting — only working or idle rows — every project with rows folds to its header.
    @Test func focusViewFoldsEverythingWhenNothingNeedsAttention() {
        let project = Project.make(name: "Repo", path: "/repo", addedAt: Date())
        #expect(SidebarModel.focusView([ProjectSection(project: project, tasks: [taskRow(.working)], terminals: [terminalRow(.idle)])])
                == [project.id: true])
        #expect(SidebarModel.focusView([]) == [:])
    }

    /// List View (⌘L): every project with rows opens, whatever its rows say; empty ones are left out.
    @Test func listViewOpensEveryProjectWithRows() {
        func section(tasks: [TaskRow] = [], terminals: [TerminalRow] = [], collapsed: Bool) -> ProjectSection {
            ProjectSection(project: Project.make(name: "Repo", path: "/repo", addedAt: Date(), collapsed: collapsed), tasks: tasks, terminals: terminals)
        }
        let folded = section(tasks: [taskRow(.working)], collapsed: true)
        let shell = section(terminals: [terminalRow(.idle)], collapsed: true)
        let open = section(tasks: [taskRow(.done)], collapsed: false)
        let empty = section(collapsed: true)
        #expect(SidebarModel.listView([folded, shell, open, empty]) == [folded.id: false, shell.id: false, open.id: false])
        #expect(SidebarModel.listView([empty]) == [:])
    }

    @Test func testStatusCountsLabelNamesEveryStatus() {
        let counts = SidebarModel.statusCounts(tasks: [taskRow(.idle), taskRow(.working), taskRow(.needsInput), taskRow(.needsInput), taskRow(.done)])
        #expect(SidebarModel.statusCountsLabel(counts) == "1 idle, 1 working, 2 need input, 1 done")
        #expect(SidebarModel.statusCountsLabel([StatusCount(status: .needsInput, count: 1)]) == "1 needs input")
        #expect(SidebarModel.statusCountsLabel([]) == "")
    }

    @Test func testAvatarsMaxTwoWithOverflow() {
        let s = (0..<5).map { session("s\($0)", task: "t", agent: $0 % 2 == 0 ? .claude : .codex, state: .idle, tab: $0) }
        #expect(SidebarModel.avatars(for: Array(s.prefix(2))) == AvatarGroup(marks: [.claude, .codex], overflow: 0))
        #expect(SidebarModel.avatars(for: Array(s.prefix(3))) == AvatarGroup(marks: [.claude], overflow: 2))
        #expect(SidebarModel.avatars(for: s) == AvatarGroup(marks: [.claude], overflow: 4))
        #expect(SidebarModel.avatars(for: []) == AvatarGroup(marks: [], overflow: 0))
    }

    @Test func claudeCodexAndPiAvatarsFollowTabOrder() {
        let sessions = [
            session("pi", task: "t", agent: .pi, state: .working, tab: 2),
            session("claude", task: "t", agent: .claude, state: .idle, tab: 0),
            session("codex", task: "t", agent: .codex, state: .needsInput, tab: 1),
        ]
        #expect(SidebarModel.avatars(for: sessions, max: 3)
            == AvatarGroup(marks: [.claude, .codex, .pi], overflow: 0))
    }

    @Test func testSectionsMatchSessionsToTasksAndTerminals() {
        var state = AppState.empty
        let p = Project.make(name: "acme-web", path: "/r", provider: .gitlab, addedAt: Date())
        let t = TaskItem.make(project: p.id, title: "SIGTERM", branch: "feat/web-5447-sigterm", worktreePath: "/r/.worktrees/x",
            jira: JiraRef(key: "WEB-5447", summary: "SIGTERM", url: "u"), model: "opus", appendTicket: true,
            createdAt: Date(), windowId: "w1")
        let term = TerminalItem(id: UUID(), projectId: p.id, name: "Terminal", windowId: "w9", createdAt: Date())
        state.items = [.project(p)]; state.tasks = [t]; state.terminals = [term]
        let sessions = [session("a", task: t.id.uuidString, agent: .claude, state: .working, tab: 0, cwd: "/r/.worktrees/x"),
                        session("b", task: t.id.uuidString, agent: .codex, state: .needsInput, tab: 1, cwd: "/r/.worktrees/x"),
                        session("c", task: nil, agent: .shell, state: .idle, tab: 0, window: "w9", project: p.id, cwd: "/r")]
        let sections = SidebarModel.sections(state: state, sessions: sessions,
                                             branchByCwd: ["/r/.worktrees/x": "feat/web-5447-sigterm", "/r": "main"], projectBranch: [p.id: "main"])
        #expect(sections.count == 1)
        #expect(sections[0].tasks == [TaskRow(id: t.id, title: "SIGTERM", jiraKey: "WEB-5447", jiraUrl: "u", mr: nil,
                                              branch: BranchLabel(name: "feat/web-5447-sigterm", extra: 0, drifted: false, detail: ""),
                                              avatars: AvatarGroup(marks: [.claude, .codex], overflow: 0), status: .needsInput,
                                              mark: .status(.needsInput), needsYou: true, kindName: "Task", worktreePath: "/r/.worktrees/x",
                                              savedBranch: "feat/web-5447-sigterm", windowOpen: true)])
        #expect(sections[0].terminals == [TerminalRow(id: term.id, name: "Terminal", branch: BranchLabel(name: "main", extra: 0, drifted: false, detail: ""),
                                                      avatars: AvatarGroup(marks: [.shell], overflow: 0), status: .idle)])
    }

    /// A tag read back from iTerm2 is a string; it names its task as a UUID, whatever its case —
    /// the same comparison the snapshot's window reattachment makes.
    @Test func aTabFindsItsTaskByTheIdItsTagNames() {
        var state = AppState.empty
        let p = Project.make(name: "r", path: "/r", addedAt: Date())
        let t = TaskItem.make(project: p.id, title: "T", branch: "feat/t", worktreePath: "/r/.worktrees/t", model: "opus",
            createdAt: Date(), windowId: "w1")
        state.items = [.project(p)]; state.tasks = [t]
        let sessions = [session("a", task: t.id.uuidString.lowercased(), agent: .codex, state: .working, tab: 0),
                        session("b", task: "not-a-uuid", agent: .claude, state: .needsInput, tab: 1)]
        let row = SidebarModel.sections(state: state, sessions: sessions, branchByCwd: [:], projectBranch: [:])[0].tasks[0]
        #expect(row.avatars == AvatarGroup(marks: [.codex], overflow: 0))
        #expect(row.status == .working)
        // The footer and the tab title follow the same rule as the row.
        #expect(SidebarModel.usageTaskRow(taskId: t.id, agent: .claude, sessions: sessions, contexts: [.codex: 40])
                == UsageTaskRow(agent: .codex, context: UsageLine(window: .context, percent: 40, reset: nil, warning: false)))
        #expect(SidebarModel.sessionTitles(state: state, sessions: sessions, branchByCwd: [:], projectBranch: [:])
                == [SessionTitle(sessionId: "a", title: "feat/t")])
    }

    /// A task a signal started draws one faded mark of its agent while no agent of its is listed, so its disc rests on an
    /// avatar: its first saved conversation's agent, else its own agent row. A live agent, or a task you made, draws as
    /// it always has.
    @Test func aSignalTaskWithNoAgentListedDrawsItsAgentMuted() throws {
        var world = SignalWorld()
        let signal = world.signal()
        let marked = world.markedTask(signal: signal), held = world.workingTask(signal: signal)
        let mine = TaskItem.make(project: world.project.id, agent: .codex)
        world.state.tasks.append(mine)
        let markedIndex = try #require(world.state.tasks.firstIndex { $0.id == marked })
        world.state.tasks[markedIndex].agent = .pi
        world.state.tasks[markedIndex].conversations = [TaskConversation(agent: .codex, id: "c1")]
        let heldIndex = try #require(world.state.tasks.firstIndex { $0.id == held })
        world.state.tasks[heldIndex].agent = .pi
        func rows(_ sessions: [SessionInfo] = []) -> [UUID: TaskRow] {
            let all = SidebarModel.sections(state: world.state, sessions: sessions, branchByCwd: [:], projectBranch: [:])[0].tasks
            return Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        }
        let idle = rows()
        #expect(idle[marked]?.avatars == AvatarGroup(marks: [.codex], overflow: 0, muted: true), "its conversation's agent")
        #expect(idle[held]?.avatars == AvatarGroup(marks: [.pi], overflow: 0, muted: true), "its own agent row")
        #expect(idle[mine.id]?.avatars == AvatarGroup(marks: [], overflow: 0), "a task you made draws none")
        let live = rows([session("a", task: marked.uuidString, agent: .claude, state: .idle, tab: 0)])
        #expect(live[marked]?.avatars == AvatarGroup(marks: [.claude], overflow: 0), "a listed agent draws live")
    }

    @Test func testSectionsPutTasksBeforeReviewsWithoutReorderingEitherLane() {
        var state = AppState.empty
        let project = Project.make(name: "p", path: "/p", addedAt: Date())
        state.items = [.project(project)]
        func item(_ title: String, kind: TaskKind = .task) -> TaskItem {
            TaskItem.make(project: project.id, title: title, branch: title, worktreePath: "/p/.worktrees/\(title)",
                kind: kind, model: "opus", createdAt: Date())
        }
        let task1 = item("Task 1") // Saved without a `kind`, as tasks are.
        let review1 = item("MR 1", kind: .review)
        let task2 = item("Task 2", kind: .task)
        let review2 = item("MR 2", kind: .review)
        state.tasks = [task1, review1, task2, review2]

        let rows = SidebarModel.sections(state: state, sessions: [], branchByCwd: [:], projectBranch: [:])[0].tasks

        #expect(rows.map(\.id) == [task1.id, task2.id, review1.id, review2.id])
        #expect(rows.map { [$0.canMove(.up), $0.canMove(.down)] }
                == [[false, true], [true, false], [false, true], [true, false]])
    }

    @Test func projectMovementEdgesIgnoreOperatorOwnedTasks() throws {
        var world = SignalWorld()
        let held = world.workingTask(signal: world.signal())
        let driven = try #require(world.state.task(id: held))
        let first = TaskItem.make(project: world.project.id)
        let second = TaskItem.make(project: world.project.id)
        let review = TaskItem.make(project: world.project.id, kind: .review)
        world.state.tasks = [driven, first, review, second]
        let rows = SidebarModel.sections(state: world.state, sessions: [], branchByCwd: [:], projectBranch: [:])[0].tasks
        #expect(rows.map(\.id) == [held, first.id, second.id, review.id])
        #expect(rows.map { [$0.canMove(.up), $0.canMove(.down)] }
                == [[false, false], [false, true], [true, false], [false, false]])
        for row in rows {
            #expect(row.canMove(.up) == world.state.canMove(taskId: row.id, .up))
            #expect(row.canMove(.down) == world.state.canMove(taskId: row.id, .down))
        }
    }

    /// The reported bug: a terminal row was drawn with a hardcoded shell mark and an idle dot, so
    /// starting Claude in it never changed the icon. A terminal's sessions are the ones in its own
    /// window — `projectId` cannot tell two terminals of the same project apart.
    @Test func testTerminalRowFollowsTheAgentsRunningInItsWindow() {
        var state = AppState.empty
        let p = Project.make(name: "acme-web", path: "/r", provider: .gitlab, addedAt: Date())
        let first = TerminalItem(id: UUID(), projectId: p.id, name: "Terminal", windowId: "w1", createdAt: Date())
        let second = TerminalItem(id: UUID(), projectId: p.id, name: "Logs", windowId: "w2", createdAt: Date())
        state.items = [.project(p)]; state.terminals = [first, second]
        func rows(_ sessions: [SessionInfo]) -> [TerminalRow] {
            SidebarModel.sections(state: state, sessions: sessions, branchByCwd: ["/r": "main"], projectBranch: [p.id: "main"])[0].terminals
        }

        // `claude` took over the window's only session; the second terminal still has a plain shell.
        let running = rows([session("a", task: nil, agent: .claude, state: .working, tab: 0, window: "w1", project: p.id),
                            session("b", task: nil, agent: .shell, state: .idle, tab: 0, window: "w2", project: p.id)])
        #expect(running[0].avatars == AvatarGroup(marks: [.claude], overflow: 0))
        #expect(running[0].status == .working)
        #expect(running[1] == TerminalRow(id: second.id, name: "Logs", branch: BranchLabel(name: "main", extra: 0, drifted: false, detail: ""),
                                          avatars: AvatarGroup(marks: [.shell], overflow: 0), status: .idle))

        // A Codex tab opened next to it adds a mark; the row stays the same row.
        let both = rows([session("a", task: nil, agent: .claude, state: .idle, tab: 0, window: "w1", project: p.id),
                         session("c", task: nil, agent: .codex, state: .needsInput, tab: 1, window: "w1", project: p.id)])
        #expect(both[0].id == first.id)
        #expect(both[0].avatars == AvatarGroup(marks: [.claude, .codex], overflow: 0))
        #expect(both[0].status == .needsInput)
    }

    /// A terminal whose window was closed (`windowId == nil`) has no sessions to read, and neither
    /// has one whose window the daemon has not reported yet: draw a shell mark rather than nothing.
    @Test func testTerminalRowWithoutSessionsFallsBackToAShellMark() {
        var state = AppState.empty
        let p = Project.make(name: "r", path: "/r", addedAt: Date())
        let closed = TerminalItem(id: UUID(), projectId: p.id, name: "Terminal", windowId: nil, createdAt: Date())
        state.items = [.project(p)]; state.terminals = [closed]
        let stranger = [session("a", task: nil, agent: .claude, state: .working, tab: 0, window: "w1", cwd: "/elsewhere")]
        let row = SidebarModel.sections(state: state, sessions: stranger, branchByCwd: ["/elsewhere": "other"], projectBranch: [:])[0].terminals[0]
        #expect(row.avatars == AvatarGroup(marks: [.shell], overflow: 0))
        #expect(row.status == .idle)
        #expect(row.branch == BranchLabel.none)
        // With the project's own checkout known, a closed terminal shows that rather than nothing.
        let withFallback = SidebarModel.sections(state: state, sessions: stranger, branchByCwd: [:], projectBranch: [p.id: "main"])[0].terminals[0]
        #expect(withFallback.branch == BranchLabel(name: "main", extra: 0, drifted: false, detail: ""))
    }

    // MARK: - branch line (design canvas, "Branch awareness · 17 Sep")

    /// The row follows the agent, not the shell it was launched from, and says how many other
    /// branches the same window has open.
    @Test func testBranchLabelTakesTheActiveTabAndCountsTheRest() {
        let claude = session("s1", task: nil, agent: .claude, state: .working, tab: 0, cwd: "/repo", agentCwd: "/repo/.worktrees/feat", active: true)
        let shell = session("s2", task: nil, agent: .shell, state: .idle, tab: 1, cwd: "/repo")
        let label = SidebarModel.branchLabel(sessions: [claude, shell],
                                             branchByCwd: ["/repo/.worktrees/feat": "feat/x", "/repo": "main"], own: nil, fallback: nil)
        #expect(label.name == "feat/x")
        #expect(label.extra == 1)
        #expect(label.drifted == false)
        #expect(label.detail == "tab 1 · claude · feat/x\ntab 2 · shell · main")
    }

    /// Without an active flag (an older daemon), the first tab wins rather than nothing.
    @Test func testBranchLabelFallsBackToTheFirstTabWhenNoneIsActive() {
        let first = session("s1", task: nil, agent: .claude, state: .idle, tab: 0, cwd: "/repo")
        let second = session("s2", task: nil, agent: .shell, state: .idle, tab: 1, cwd: "/repo/.worktrees/feat")
        let label = SidebarModel.branchLabel(sessions: [second, first],
                                             branchByCwd: ["/repo": "main", "/repo/.worktrees/feat": "feat/x"], own: nil, fallback: nil)
        #expect(label.name == "main")
        #expect(label.extra == 1)
    }

    @Test func testBranchLabelIsDriftedWhenTheAgentLeftTheTasksWorktree() {
        let claude = session("s1", task: "t1", agent: .claude, state: .working, tab: 0, cwd: "/repo/.worktrees/fe", agentCwd: "/repo", active: true)
        let label = SidebarModel.branchLabel(sessions: [claude], branchByCwd: ["/repo": "main"], own: "feat/shop-4952", fallback: nil)
        #expect(label.name == "main")
        #expect(label.extra == 0)
        #expect(label.drifted == true)
        #expect(label.detail == "task · feat/shop-4952")
    }

    @Test func testBranchLabelFallsBackWhenNothingIsOpen() {
        #expect(SidebarModel.branchLabel(sessions: [], branchByCwd: [:], own: "feat/x", fallback: nil)
                == BranchLabel(name: "feat/x", extra: 0, drifted: false, detail: ""))
        #expect(SidebarModel.branchLabel(sessions: [], branchByCwd: [:], own: nil, fallback: "main").name == "main")
        #expect(SidebarModel.branchLabel(sessions: [], branchByCwd: [:], own: nil, fallback: nil) == BranchLabel.none)
    }

    /// A tab sitting somewhere that is not a checkout at all — the Cmd+T tab in `$HOME` the probe
    /// found — must not count as a second branch.
    @Test func testBranchLabelIgnoresTabsWithNoBranch() {
        let claude = session("s1", task: nil, agent: .claude, state: .idle, tab: 0, cwd: "/repo", active: true)
        let stray = session("s2", task: nil, agent: .shell, state: .idle, tab: 1, cwd: "/Users/me")
        let label = SidebarModel.branchLabel(sessions: [claude, stray], branchByCwd: ["/repo": "main"], own: nil, fallback: nil)
        #expect(label.name == "main")
        #expect(label.extra == 0)
        #expect(label.detail == "")
    }

    @Test func testSessionTitlesUseTheSameLiveBranchesAndFallbacksAsTheSidebar() {
        var state = AppState.empty
        let project = Project.make(name: "repo", path: "/repo", addedAt: Date())
        let task = TaskItem.make(project: project.id, title: "Task", branch: "feat/original", worktreePath: "/repo/.worktrees/original",
            model: "opus", createdAt: Date(), windowId: "w1")
        state.items = [.project(project)]; state.tasks = [task]
        let live = session("s1", task: task.id.uuidString, agent: .claude, state: .working, tab: 0,
                           cwd: task.worktreePath, agentCwd: "/repo/.worktrees/current")
        let unresolved = session("s2", task: task.id.uuidString, agent: .shell, state: .idle, tab: 1, cwd: "/Users/me")
        let terminal = session("s3", task: nil, agent: .shell, state: .idle, tab: 0, window: "w2",
                               project: project.id, cwd: "/repo")
        let unmanaged = session("s4", task: nil, agent: .shell, state: .idle, tab: 0, window: "w3", cwd: "/elsewhere")

        let titles = SidebarModel.sessionTitles(
            state: state, sessions: [live, unresolved, terminal, unmanaged],
            branchByCwd: ["/repo/.worktrees/current": "feat/current", "/repo": "main", "/elsewhere": "other"],
            projectBranch: [project.id: "main"])

        #expect(titles == [SessionTitle(sessionId: "s1", title: "feat/current"),
                           SessionTitle(sessionId: "s2", title: "feat/original"),
                           SessionTitle(sessionId: "s3", title: "main")])
    }

    /// A workspace holding two tasks with one id (a hand-edited or merged save) still titles its tabs, by the first.
    @Test func twoTasksSharingAnIdStillTitleTheirTabs() {
        var state = AppState.empty
        let project = Project.make(name: "repo", path: "/repo", addedAt: Date())
        let task = TaskItem.make(project: project.id, title: "Task", branch: "feat/first", worktreePath: "/repo/.worktrees/first",
            model: "opus", createdAt: Date(), windowId: "w1")
        var twin = task; twin.branch = "feat/twin"
        state.items = [.project(project)]; state.tasks = [task, twin]
        let tab = session("s1", task: task.id.uuidString, agent: .shell, state: .idle, tab: 0, cwd: "/Users/me")

        let titles = SidebarModel.sessionTitles(state: state, sessions: [tab], branchByCwd: [:], projectBranch: [:])

        #expect(titles == [SessionTitle(sessionId: "s1", title: "feat/first")])
    }

    /// Renders on several threads share the kept formatters; each still gets its own answer. On
    /// today's Foundation a shared `DateFormatter` rarely misbehaves, so this cannot catch the
    /// formatter leaving its lock — Swift 6's `sending` check does — but it holds the cache to
    /// answering correctly under concurrent use, whatever replaces it.
    @Test func resetTimesFormatCorrectlyFromManyThreadsAtOnce() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Brussels")!
        let now = cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 9, minute: 55))!
        let calendar = cal
        let cases = (0..<48).map { hour -> (Int, String) in
            let date = cal.date(byAdding: .hour, value: hour, to: now)!
            let day = (9 + hour) / 24, time = String(format: "%02d:55", (9 + hour) % 24)
            let expected = day == 0 ? time : ["Fri", "Sat"][day - 1] + " " + time
            return (Int(date.timeIntervalSince1970), expected)
        }
        let wrong = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: 400) { i in
            let (resetsAt, expected) = cases[i % cases.count]
            if SidebarModel.fmtReset(resetsAt, now: now, calendar: calendar) != expected { wrong.withLock { $0 += 1 } }
        }
        #expect(wrong.withLock { $0 } == 0)
    }

    @Test func testUsageVendorRowsPutFiveHourFirstWhenAvailable() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Brussels")!
        let now = cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 9, minute: 55))!
        let today1640 = Int(cal.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 16, minute: 40))!.timeIntervalSince1970)
        let monday2100 = Int(cal.date(from: DateComponents(year: 2026, month: 9, day: 21, hour: 21, minute: 0))!.timeIntervalSince1970)
        let wednesday1628 = Int(cal.date(from: DateComponents(year: 2026, month: 9, day: 23, hour: 16, minute: 28))!.timeIntervalSince1970)
        let snap = UsageSnapshot([
            .claude: Usage(fiveHour: UsageWindow(usedPercent: 23, resetsAt: today1640), sevenDay: UsageWindow(usedPercent: 84, resetsAt: monday2100), spend: nil, updatedAt: Int(now.timeIntervalSince1970)),
            .codex: Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 23, resetsAt: wednesday1628), spend: nil, updatedAt: Int(now.timeIntervalSince1970)),
        ])
        let rows = SidebarModel.usageVendorRows(snap, now: now, calendar: cal, installed: [.claude, .codex])
        #expect(rows == [
            UsageVendorRow(vendor: .claude, lines: [UsageLine(window: .weekly, percent: 84, reset: "Mon 21:00", warning: true, resetInFull: "Monday 21:00"),
                                                    UsageLine(window: .fiveHour, percent: 23, reset: "16:40", warning: false, resetInFull: "16:40")], note: nil),
            UsageVendorRow(vendor: .codex, lines: [UsageLine(window: .weekly, percent: 23, reset: "Wed 16:28", warning: false, resetInFull: "Wednesday 16:28")], note: nil),
        ])
        // Each segment's tooltip and VoiceOver label say it in words.
        #expect(rows[0].lines.map(\.help) == ["Weekly limit, 84 % used, resets Monday 21:00", "5-hour limit, 23 % used, resets 16:40"])
        let none = SidebarModel.usageVendorRows(UsageSnapshot([.codex: Usage(fiveHour: nil, sevenDay: nil, spend: nil, updatedAt: Int(now.timeIntervalSince1970))]), now: now, calendar: cal)
        #expect(none[0] == UsageVendorRow(vendor: .claude, lines: [], note: "No usage data yet"))
        #expect(none[1] == UsageVendorRow(vendor: .codex, lines: [], note: "No usage data reported"))
        let noReset = SidebarModel.usageVendorRows(UsageSnapshot([.claude: Usage(fiveHour: UsageWindow(usedPercent: 5, resetsAt: nil), sevenDay: nil, spend: nil, updatedAt: Int(now.timeIntervalSince1970))]), now: now, calendar: cal)
        #expect(noReset[0].lines == [UsageLine(window: .fiveHour, percent: 5, reset: nil, warning: false)])
        #expect(noReset[0].lines[0].help == "5-hour limit, 5 % used")
    }

    /// What the Operator reads of your usage: each agent's weekly percent, a window past its reset left out.
    @Test func weeklyUsageKeepsOnlyWindowsStillOpen() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), epoch = Int(now.timeIntervalSince1970)
        let snap = UsageSnapshot([
            .claude: Usage(fiveHour: UsageWindow(usedPercent: 99, resetsAt: epoch + 60), sevenDay: UsageWindow(usedPercent: 84, resetsAt: epoch + 3600),
                           spend: nil, updatedAt: epoch),
            .codex: Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 23, resetsAt: epoch - 1), spend: nil, updatedAt: epoch),
        ])
        #expect(SidebarModel.weeklyUsage(snap, now: now) == [.claude: 84], "codex's week ended; the 5-hour window is not the week")
        let noReset = UsageSnapshot([.claude: Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 5, resetsAt: nil), spend: nil, updatedAt: epoch)])
        #expect(SidebarModel.weeklyUsage(noReset, now: now) == [.claude: 5])
        #expect(SidebarModel.weeklyUsage(.empty, now: now).isEmpty)
    }

    /// "No usage data yet" is the honest answer while the first status line tick is awaited, but it is a
    /// lie once AiTerm's shim is no longer Claude Code's status line: no tick is coming, ever. The
    /// footer has to tell those two apart, or a broken feed looks like a slow one forever.
    @Test func testTheClaudeRowSaysWhenTheStatusLineIsNotInstalled() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cal = Calendar(identifier: .gregorian)
        let empty = UsageSnapshot.empty
        let claude = { (rows: [UsageVendorRow]) in rows.first { $0.vendor == .claude }! }
        #expect(claude(SidebarModel.usageVendorRows(empty, now: now, calendar: cal)).note == "No usage data yet")
        #expect(claude(SidebarModel.usageVendorRows(empty, now: now, calendar: cal, statusLineInstalled: [.claude: false])).note == "Usage disconnected")
        let codex = SidebarModel.usageVendorRows(empty, now: now, calendar: cal, statusLineInstalled: [.claude: false]).first { $0.vendor == .codex }!
        #expect(codex.note == "No usage data yet", "Codex's rate limits come from its own rollout file; the status line is not its feed")
        // Only the broken feed is a warning; the footer reads the flag, not the wording.
        #expect(claude(SidebarModel.usageVendorRows(empty, now: now, calendar: cal, statusLineInstalled: [.claude: false])).warning)
        #expect(!claude(SidebarModel.usageVendorRows(empty, now: now, calendar: cal)).warning)
        #expect(!codex.warning)
    }

    /// Antigravity's row is its Gemini quota, after Claude's and Codex's, and says when its status line, its only feed,
    /// is no longer AiTerm's shim.
    @Test func antigravityHasARowOfItsOwn() {
        let now = Date(timeIntervalSince1970: 1_700_000_000), cal = Calendar(identifier: .gregorian)
        let epoch = Int(now.timeIntervalSince1970)
        var snap = UsageSnapshot.empty
        snap[.agy] = Usage(fiveHour: UsageWindow(usedPercent: 0, resetsAt: nil), sevenDay: UsageWindow(usedPercent: 12, resetsAt: epoch + 3600),
                           spend: nil, updatedAt: epoch)
        let rows = SidebarModel.usageVendorRows(snap, now: now, calendar: cal)
        #expect(rows.map(\.vendor) == [.claude, .codex, .agy])
        #expect(rows[2].lines.map(\.window) == [.weekly, .fiveHour])
        #expect(rows[2].lines.map(\.percent) == [12, 0])
        let empty = UsageSnapshot.empty
        let agy = { (installed: Bool) in
            SidebarModel.usageVendorRows(empty, now: now, calendar: cal, statusLineInstalled: [.agy: installed]).first { $0.vendor == .agy }!
        }
        #expect(agy(true).note == "No usage data yet" && !agy(true).warning)
        #expect(agy(false).note == "Usage disconnected" && agy(false).warning)
        #expect(SidebarModel.usageVendorRows(empty, now: now, calendar: cal, statusLineInstalled: [.agy: false])
            .first { $0.vendor == .claude }?.note == "No usage data yet", "Claude's feed is its own")
    }

    /// A vendor whose CLI is not installed has no row, unless its row still has something live to draw; with none
    /// installed, the footer has no vendor rows at all.
    @Test func onlyInstalledVendorsHaveARow() {
        let now = Date(timeIntervalSince1970: 1_700_000_000), cal = Calendar(identifier: .gregorian)
        let epoch = Int(now.timeIntervalSince1970)
        let empty = UsageSnapshot.empty
        let vendors = { (snap: UsageSnapshot, installed: Set<AgentKind>) in
            SidebarModel.usageVendorRows(snap, now: now, calendar: cal, installed: installed).map(\.vendor)
        }
        #expect(vendors(empty, [.claude, .agy, .pi]) == [.claude, .agy])
        #expect(vendors(empty, [.pi]).isEmpty)
        #expect(vendors(empty, []).isEmpty)
        // A live window outlives a lookup that missed the CLI; an expired one does not.
        let live = UsageSnapshot([.codex: Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 28, resetsAt: epoch + 60),
                                                spend: nil, updatedAt: epoch)])
        #expect(vendors(live, [.claude]) == [.claude, .codex])
        let expired = UsageSnapshot([.codex: Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 28, resetsAt: epoch - 60),
                                                   spend: nil, updatedAt: epoch)])
        #expect(vendors(expired, [.claude]) == [.claude])
        // So does a vendor's word on its resets.
        let none = UsageResets(available: 0, items: [], detailsKnown: true, readAt: epoch)
        #expect(SidebarModel.usageVendorRows(empty, now: now, calendar: cal, installed: [], resets: [.codex: none]).map(\.vendor) == [.codex])
    }

    /// A window whose reset time has passed has cleared: whatever it last reported, that limit is at
    /// zero now. Drawing the old percentage next to a reset time in the past would be a stale
    /// number wearing a live one's clothes, so the window is dropped instead.
    @Test func testAWindowPastItsResetIsDroppedNotRedrawn() {
        let now = Date(timeIntervalSince1970: 1_700_000_000), cal = Calendar(identifier: .gregorian)
        let epoch = Int(now.timeIntervalSince1970)
        let snap = UsageSnapshot([
            .claude: Usage(fiveHour: UsageWindow(usedPercent: 91, resetsAt: epoch - 1),
                           sevenDay: UsageWindow(usedPercent: 40, resetsAt: epoch + 3600), spend: nil, updatedAt: epoch),
            .codex: Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 28, resetsAt: epoch - 86_400), spend: nil, updatedAt: epoch),
        ])
        let rows = SidebarModel.usageVendorRows(snap, now: now, calendar: cal)
        #expect(rows[0].lines.map(\.window) == [.weekly])
        #expect(rows[1] == UsageVendorRow(vendor: .codex, lines: [], note: "No usage data reported"))
        // A window with no reset time at all never expires.
        let open = UsageSnapshot([.claude: Usage(fiveHour: UsageWindow(usedPercent: 5, resetsAt: nil), sevenDay: nil, spend: nil, updatedAt: epoch)])
        #expect(SidebarModel.usageVendorRows(open, now: now, calendar: cal)[0].lines.map(\.window) == [.fiveHour])
    }

    /// Both feeds only move while their agent runs, so a quiet vendor is idle, not broken. Its last
    /// numbers are still its numbers: a day-old report yields the same lines as a fresh one.
    @Test func testASilentVendorsWindowsAreDrawnLikeFreshOnes() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Brussels")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let epoch = Int(now.timeIntervalSince1970)
        let usage = { (age: Int) in
            UsageSnapshot([.codex: Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 28, resetsAt: epoch + 86_400),
                                         spend: nil, updatedAt: epoch - age)])
        }
        let rows = { (age: Int) in SidebarModel.usageVendorRows(usage(age), now: now, calendar: cal)[1].lines }
        #expect(rows(86_400) == rows(0))
        #expect(rows(0) == [UsageLine(window: .weekly, percent: 28, reset: "Wed 23:13", warning: false, resetInFull: "Wednesday 23:13")])
    }

    // MARK: - context

    /// The footer's first row is the selected task's active tab: that tab's agent mark and its
    /// provider's context fill. Other providers' fills in the same task are not drawn.
    @Test func testTheTaskRowFollowsTheActiveTab() {
        let id = UUID()
        let sessions = [tab(id, .claude, 0), tab(id, .codex, 1, active: true), tab(UUID(), .pi, 0, active: true)]
        let task = SidebarModel.usageTaskRow(taskId: id, agent: .claude, sessions: sessions,
                                             contexts: [.claude: 42, .codex: 18, .pi: 7])
        #expect(task == UsageTaskRow(agent: .codex,
                                     context: UsageLine(window: .context, percent: 18, reset: nil, warning: false)))
    }

    /// The row is the active tab, whatever runs in it: a shell tab shows the shell with no fill,
    /// even while another tab of the task has reported one.
    @Test func testAnActiveShellTabShowsTheShellWithoutContext() {
        let id = UUID()
        let task = SidebarModel.usageTaskRow(taskId: id, agent: .claude,
                                             sessions: [tab(id, .claude, 0), tab(id, .shell, 1, active: true)],
                                             contexts: [.claude: 42])
        #expect(task == UsageTaskRow(agent: .shell, context: nil))
    }

    /// A helper, even the active tab, is never its task's row, on a driven task or one of your own: the footer follows
    /// the task's own tab. An Operator extra tab (`worker:`) is one of the task's tabs, followed as any other.
    @Test func testAHelperIsNotTheTaskRow() {
        let id = UUID()
        var helper = tab(id, .codex, 1, active: true); helper.tabKey = "review"
        #expect(SidebarModel.usageTaskRow(taskId: id, agent: .claude, sessions: [tab(id, .claude, 0), helper],
                                          contexts: [.claude: 42]).agent == .claude)
        helper.tabKey = WorkerTab.daemonKey("review")
        #expect(SidebarModel.usageTaskRow(taskId: id, agent: .claude, sessions: [tab(id, .claude, 0), helper],
                                          contexts: [.claude: 42]).agent == .codex)
    }

    /// A task whose window is closed has no tab to follow; it shows its own agent's last fill.
    @Test func testATaskWithoutTabsShowsItsOwnAgent() {
        let task = SidebarModel.usageTaskRow(taskId: UUID(), agent: .pi, sessions: [tab(UUID(), .codex, 0, active: true)],
                                             contexts: [.pi: 12, .codex: 30])
        #expect(task == UsageTaskRow(agent: .pi, context: UsageLine(window: .context, percent: 12, reset: nil, warning: false)))
    }

    /// A provider that has not reported yet keeps its mark and draws no fill.
    @Test func testAnAgentWithoutContextHasNoFill() {
        let id = UUID()
        let task = SidebarModel.usageTaskRow(taskId: id, agent: .claude, sessions: [tab(id, .codex, 0, active: true)],
                                             contexts: [.claude: 42])
        #expect(task == UsageTaskRow(agent: .codex, context: nil))
    }

    /// A selected terminal is a row like a task, its tabs matched by window since they carry no
    /// task tag. A shell shows the shell mark with no fill; starting Claude in that tab turns the
    /// same row into Claude's mark and its fill.
    @Test func testATerminalRowFollowsItsActiveTab() {
        let shell = [session("s0", task: nil, agent: .shell, state: .idle, tab: 0, window: "w2", active: true),
                     session("s1", task: nil, agent: .codex, state: .idle, tab: 0, window: "w3", active: true)]
        #expect(SidebarModel.usageTerminalRow(windowId: "w2", sessions: shell, contexts: [.codex: 18])
                == UsageTaskRow(agent: .shell, context: nil))
        var claude = shell
        claude[0].agent = .claude
        #expect(SidebarModel.usageTerminalRow(windowId: "w2", sessions: claude, contexts: [.claude: 42, .codex: 18])
                == UsageTaskRow(agent: .claude, context: UsageLine(window: .context, percent: 42, reset: nil, warning: false)))
    }

    /// A terminal whose window is closed has no tab and no agent of its own: it is a shell.
    @Test func testATerminalWithoutTabsIsAShell() {
        #expect(SidebarModel.usageTerminalRow(windowId: nil, sessions: [], contexts: [.claude: 42])
                == UsageTaskRow(agent: .shell, context: nil))
    }

    /// The daemon may not have said which tab is current yet; the first tab stands in for it.
    @Test func testWithoutAnActiveTabTheFirstTabLeads() {
        let tabs = [session("s0", task: nil, agent: .codex, state: .idle, tab: 1, window: "w2"),
                    session("s1", task: nil, agent: .claude, state: .idle, tab: 0, window: "w2")]
        #expect(SidebarModel.usageTerminalRow(windowId: "w2", sessions: tabs, contexts: [:])
                == UsageTaskRow(agent: .claude, context: nil))
    }

    /// Context crosses the same 80% line as a rate-limit window, so it turns amber with them.
    @Test func testContextWarnsAtTheSameThresholdAsAWindow() {
        let line = { (pct: Int) in SidebarModel.usageTaskRow(taskId: UUID(), agent: .claude, sessions: [], contexts: [.claude: pct]).context }
        #expect(line(79) == UsageLine(window: .context, percent: 79, reset: nil, warning: false))
        #expect(line(80) == UsageLine(window: .context, percent: 80, reset: nil, warning: true))
        #expect(line(84)?.help == "Context 84 % full")
    }

    /// PI has no account-quota source, so it never gets a vendor row: its context lives on the task.
    @Test func testVendorRowsAreClaudeCodexAndAntigravityOnly() {
        let now = Date(timeIntervalSince1970: 1_700_000_000), cal = Calendar(identifier: .gregorian)
        #expect(SidebarModel.usageVendorRows(.empty, now: now, calendar: cal).map(\.vendor) == [.claude, .codex, .agy])
    }

    private func tab(_ task: UUID, _ agent: SessionAgent, _ index: Int, active: Bool = false) -> SessionInfo {
        SessionInfo.make("s\(index)", tabIndex: index, task: task, agent: agent, cwd: "", active: active)
    }

    @Test func testAReviewRowCarriesItsMergeRequest() {
        var state = AppState.empty
        let project = Project.make(name: "p", path: "/tmp/p", provider: .gitlab, addedAt: Date())
        state.items = [.project(project)]
        let mr = MergeRequestRef(iid: 4, title: "Add gift card", url: "https://git.example.net/g/p/-/merge_requests/4")
        state.tasks = [TaskItem.make(project: project.id, title: "Review gift card", branch: "feat-gift", worktreePath: "/tmp/wt",
            kind: .review, mr: mr, model: "sonnet", createdAt: Date())]
        let row = SidebarModel.sections(state: state, sessions: [], branchByCwd: [:], projectBranch: [:])[0].tasks[0]
        #expect(row.mr == mr)
        #expect(row.jiraKey == nil)
    }

    @Test func testEntriesInterleaveDividersAmongProjectSections() {
        var state = AppState.empty
        let (a, b) = (Project.make(name: "a", path: "/a"), Project.make(name: "b", path: "/b"))
        let rule = SidebarDivider(id: UUID(), name: "Work")
        state.append(project: a); state.append(divider: rule); state.append(project: b)
        let entries = SidebarModel.entries(state: state, sessions: [], branchByCwd: [:], projectBranch: [:])
        #expect(entries.map(\.id) == [a.id, rule.id, b.id])
        guard case .divider(let drawn) = entries[1] else { Issue.record("expected a divider"); return }
        #expect(drawn.divider.name == "Work")
        // `sections` is the project-only view of the same list and is unchanged by the divider.
        let sections = SidebarModel.sections(state: state, sessions: [], branchByCwd: [:], projectBranch: [:])
        #expect(sections.map(\.id) == [a.id, b.id])
    }

    /// Each top-level row carries which way it can move, so its menu need not ask the workspace:
    /// the first has no "up" or "top", the last no "down" or "bottom", and a divider is a row like any other.
    @Test func testEntriesSayWhichWayEachRowCanMove() {
        var state = AppState.empty
        state.append(project: Project.make(name: "a", path: "/a")); state.append(divider: SidebarDivider(id: UUID(), name: "")); state.append(project: Project.make(name: "b", path: "/b"))
        let moves = SidebarModel.entries(state: state, sessions: [], branchByCwd: [:], projectBranch: [:]).map { entry in
            switch entry {
            case .project(let s): return ItemMove.allCases.map(s.canMove)
            case .divider(let d): return ItemMove.allCases.map(d.canMove)
            }
        }
        #expect(ItemMove.allCases == [.top, .up, .down, .bottom])
        #expect(moves == [[false, false, true, true], [true, true, true, true], [true, true, false, false]])
        let ids = state.items.map(\.id)
        #expect(moves == ids.map { id in ItemMove.allCases.map { state.canMove(id: id, $0) } },
                "the same answer `AppState.canMove` gives")
    }

    private func stateWithOneTask(base: String) -> (AppState, TaskItem) {
        var state = AppState.empty
        let project = Project.make(name: "p", path: "/p", addedAt: Date())
        let task = TaskItem.make(project: project.id, title: "t", branch: "feat/t", worktreePath: "/p/.worktrees/t", baseBranch: base,
            model: "opus", createdAt: Date())
        state.items = [.project(project)]; state.tasks = [task]
        return (state, task)
    }

    @Test func aTaskRowCarriesItsDiffAgainstTheBase() {
        let (state, task) = stateWithOneTask(base: "main")
        let row = SidebarModel.sections(state: state, sessions: [], branchByCwd: [:], projectBranch: [:],
                                        diffByTask: [task.id: DiffStat(added: 12, removed: 3)])[0].tasks[0]
        #expect(row.diff == BaseDiff(base: "main", stat: DiffStat(added: 12, removed: 3)))
    }

    @Test func noDiffMeansThePlainBadge() {
        // An empty diff, a task the scan has not measured yet, and a task with no base all draw the
        // VS Code badge as its plain mark.
        let (state, task) = stateWithOneTask(base: "main")
        #expect(SidebarModel.sections(state: state, sessions: [], branchByCwd: [:], projectBranch: [:],
                                      diffByTask: [task.id: DiffStat(added: 0, removed: 0)])[0].tasks[0].diff == nil)
        #expect(SidebarModel.sections(state: state, sessions: [], branchByCwd: [:], projectBranch: [:])[0].tasks[0].diff == nil)
        let (unbased, other) = stateWithOneTask(base: "")
        #expect(SidebarModel.sections(state: unbased, sessions: [], branchByCwd: [:], projectBranch: [:],
                                      diffByTask: [other.id: DiffStat(added: 1, removed: 0)])[0].tasks[0].diff == nil)
    }

    @Test func theHelpNamesTheWholeBaseAndBothCounts() {
        #expect(BaseDiff(base: "develop", stat: DiffStat(added: 12, removed: 3)).help
            == "Open in VS Code \u{2014} 12 added, 3 removed against develop")
        #expect(BaseDiff(base: "main", stat: DiffStat(added: 5, removed: 0)).help
            == "Open in VS Code \u{2014} 5 added against main")
        #expect(BaseDiff(base: "main", stat: DiffStat(added: 0, removed: 2)).help
            == "Open in VS Code \u{2014} 2 removed against main")
    }
}
