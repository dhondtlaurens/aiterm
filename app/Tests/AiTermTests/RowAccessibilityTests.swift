import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// VoiceOver offers a row's actions without a menu to grey them, so each one it offers must be one
/// the row's context menu would let the person choose now, and a row's label must read whole.
@Suite @MainActor struct RowAccessibilityTests {
    @Test func theHeadingReopensNativeDecisionsWhilePaused() throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        try controller.workspace.load()
        controller.workspace.mutate { $0.operatorSession = OperatorSession(createdAt: Date()) }
        let decisions = controller.signalController.userDecisions
        let pending = try decisions.check(.shell(command: "./inspect", directory: "/synthetic", reason: "Review."))
        controller.workspace.mutate { $0.operatorSession?.paused = true }
        controller.signalController.decisionPanel = OperatorDecisionPanelPresenter(decisions: decisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true
        })
        let commands = SectionHeading.commands(kind: .operator, paused: true, controller: controller).flatMap { $0 }
        let review = try #require(commands.first { $0.title == "Review Decisions…" })
        #expect(review.enabled)
        let addGroups = SectionHeading(controller: controller, kind: .operator).addCommands()
        expectCommands(addGroups, titles: [["New Signal…"], ["Review Decisions…"]])
        #expect(controller.rows.operatorHeading.waitingDecisions == 1)
        #expect(controller.rows.operatorHeading.declinedDecisions == 0)
        #expect(controller.rows.operatorHeading.reviewableDecisions == 1)
        review.action()
        #expect(decisions.showing && decisions.selected == pending.decision.id)
        #expect(decisions.presentation(for: pending.decision.id)?.canApprove == false)
        decisions.dismiss(); controller.signalController.decisionPanel.close()
        #expect(decisions.available.isEmpty && controller.state.operatorHasWork)
    }

    /// Operator + menu, context menu and heading projection track pending, approved-once, declined and consumed decisions.
    @Test func operatorHeadingMenusAndProjectionTrackDecisionLifecycle() throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        try controller.workspace.load()
        controller.workspace.mutate { $0.operatorSession = OperatorSession(createdAt: Date()) }
        let decisions = controller.signalController.userDecisions
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: "/synthetic", reason: "Review.")

        #expect(controller.rows.operatorHeading.waitingDecisions == 0)
        #expect(controller.rows.operatorHeading.declinedDecisions == 0)
        #expect(controller.rows.operatorHeading.reviewableDecisions == 0)
        expectCommands(SectionHeading(controller: controller, kind: .operator).addCommands(), titles: [["New Signal…"]])

        let pending = try decisions.check(candidate)
        #expect(controller.rows.operatorHeading.waitingDecisions == 1)
        #expect(controller.rows.operatorHeading.declinedDecisions == 0)
        #expect(controller.rows.operatorHeading.reviewableDecisions == 1)
        expectCommands(SectionHeading(controller: controller, kind: .operator).addCommands(),
                       titles: [["New Signal…"], ["Review Decisions…"]])
        expectCommands(SectionHeading.commands(kind: .operator, paused: false, controller: controller),
                       titles: [["Pause Operator", "Review Decisions…"]])

        // Approve Once clears waitingDecisions right away, while reviewableDecisions keeps menus enabled until consumed.
        try #require(decisions.presentation(for: pending.decision.id)).respond(.approve)
        #expect(controller.rows.operatorHeading.waitingDecisions == 0)
        #expect(controller.rows.operatorHeading.declinedDecisions == 0)
        #expect(controller.rows.operatorHeading.reviewableDecisions == 1)
        expectCommands(SectionHeading(controller: controller, kind: .operator).addCommands(),
                       titles: [["New Signal…"], ["Review Decisions…"]])

        // Consuming the approved receipt clears menus and counts.
        #expect(try decisions.check(candidate).allowed)
        #expect(controller.rows.operatorHeading.waitingDecisions == 0)
        #expect(controller.rows.operatorHeading.reviewableDecisions == 0)
        expectCommands(SectionHeading(controller: controller, kind: .operator).addCommands(), titles: [["New Signal…"]])
        expectCommands(SectionHeading.commands(kind: .operator, paused: false, controller: controller),
                       titles: [["Pause Operator"]])

        // Declining keeps declinedDecisions and menus active for reconsideration.
        let second = try decisions.check(.shell(command: "./check-again", directory: "/synthetic", reason: "Review."))
        try #require(decisions.presentation(for: second.decision.id)).respond(.decline)
        #expect(controller.rows.operatorHeading.waitingDecisions == 0)
        #expect(controller.rows.operatorHeading.declinedDecisions == 1)
        #expect(controller.rows.operatorHeading.reviewableDecisions == 1)
        expectCommands(SectionHeading(controller: controller, kind: .operator).addCommands(),
                       titles: [["New Signal…"], ["Review Decisions…"]])
    }
    /// The row a task with or without a window draws: its title, saved branch and kind.
    @Test func spokenWaitUsesTheSameEligibleCardAsTheRing() {
        let c = AppController(preferences: .scratch())
        defer { c.shutdown() }
        var task = row(windowId: "w")
        task.status = .needsInput
        task.waitReason = WaitReason(agent: .codex, text: "[Allow] access?")
        func value() -> String {
            let card = BackgroundCardPresenter.eligible(task.backgroundCard, source: .task(task.id), controller: c)
            return TaskRowAccessibility(row: task, missing: false, card: card, detail: "Check scope").value
        }
        #expect(value() == "Needs input. Check scope")
        c.helper.itermConnection = .connected(version: nil)
        #expect(value() == "Needs input. Check scope. [Allow] access?")
        c.checkouts.seedSnapshotFixture(WorkspaceScan(branchByCwd: [:], projectBranch: [:], missingCheckouts: [task.id],
                                                      removedTasks: [], remotes: [:]))
        #expect(value() == "Needs input. Check scope")
        c.checkouts.seedSnapshotFixture(WorkspaceScan(branchByCwd: [:], projectBranch: [:], missingCheckouts: [],
                                                      removedTasks: [], remotes: [:]))
        c.teardown.seedSnapshotState(.removing, of: task.id)
        #expect(value() == "Needs input. Check scope")
    }

    private func row(windowId: String?, branch: String = "feat/work", kindName: String = "Task") -> TaskRow {
        TaskRow(id: UUID(), title: "Work", jiraKey: nil, jiraUrl: nil, mr: nil, branch: .none, avatars: AvatarGroup(marks: [], overflow: 0),
                status: .idle, kindName: kindName, worktreePath: "/wt", savedBranch: branch, windowOpen: windowId != nil)
    }

    /// The hint and the tooltip say what choosing the row does: a row without a window opens one, and
    /// a row with one focuses it.
    @Test func aTaskRowsHintSaysWhatChoosingItDoes() {
        let closed = TaskRowAccessibility(row: row(windowId: nil), missing: false)
        #expect(closed.hint == "Press Return to open its window.")
        #expect(closed.help == "")
        let open = TaskRowAccessibility(row: row(windowId: "w"), missing: false)
        #expect(open.hint == "Press Return to focus the window.")
        #expect(open.help == "")
        let missing = TaskRowAccessibility(row: row(windowId: nil), missing: true)
        #expect(missing.hint == "Restore the worktree or use Remove Task.")
        #expect(missing.help == "Worktree missing. Restore it or use Remove Task.")
        let removing = TaskRowAccessibility(row: row(windowId: nil), missing: false, removing: true)
        #expect(removing.hint == "" && removing.help == "")
    }


    /// The row's value says its status, its detail and work, and the signal that started it, which its disc shows.
    @Test func aTaskRowsValueSaysTheSignalThatStartedIt() {
        var started = row(windowId: "w")
        #expect(TaskRowAccessibility(row: started, missing: false).value == "Idle")
        started.startedBySignal = "Reviews for me"
        #expect(TaskRowAccessibility(row: started, missing: false).value == "Idle. Started by Reviews for me")
        // The faded mark under its disc is no running agent, so it says nothing more.
        var closed = started
        closed.windowOpen = false; closed.avatars = AvatarGroup(marks: [.claude], overflow: 0, muted: true)
        #expect(TaskRowAccessibility(row: closed, missing: false).value == "Idle. Started by Reviews for me")
        started.status = .working
        #expect(TaskRowAccessibility(row: started, missing: false, card: BackgroundCard(jobs: [BackgroundJob(kind: .shell, text: "make test")]),
                                     detail: "Operator answering its worker").value
                == "Working. Operator answering its worker. Background work: make test. Started by Reviews for me")
        started.startedBySignal = "Nightly bumps (removed)"
        #expect(TaskRowAccessibility(row: started, missing: false).value == "Working. Started by Nightly bumps (removed)")
    }

    /// While the workspace cannot change a row with a window still focuses it.
    @Test func aLockedWorkspacesRowWithAWindowStillSaysItFocusesIt() {
        let open = TaskRowAccessibility(row: row(windowId: "w"), missing: false)
        #expect(open.hint == "Press Return to focus the window.")
    }


    @Test func aTaskRowReadsItsBranchOnlyWhenItHasOne() {
        #expect(TaskRowAccessibility(row: row(windowId: "w"), missing: false).label
                == "Work, feat/work")
        #expect(TaskRowAccessibility(row: row(windowId: "w", branch: ""), missing: false).label == "Work")
    }

    /// The header's click, VoiceOver default action and button trait follow one rule.
    @Test func aProjectHeaderCollapsesOnlyWithRowsInAnUnlockedWorkspace() throws {
        func section(withTerminal: Bool) -> ProjectSection? {
            var state = AppState.empty
            let project = Project.make(name: "Repo", path: "/repo", addedAt: Date())
            state.append(project: project)
            if withTerminal {
                state.terminals = [TerminalItem(id: UUID(), projectId: project.id, name: "Shell", windowId: "w", createdAt: Date())]
            }
            let entries = SidebarModel.entries(state: state, sessions: [], branchByCwd: [:], projectBranch: [:], diffByTask: [:])
            guard case .project(let section)? = entries.first else { return nil }
            return section
        }
        guard let full = section(withTerminal: true), let empty = section(withTerminal: false) else {
            Issue.record("expected project sections"); return
        }
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        let fullRow = HeadingRow(value: HeadingValue(full), controller: controller)
        let emptyRow = HeadingRow(value: HeadingValue(empty), controller: controller)
        #expect(!fullRow.collapses, "an unloaded workspace is locked")
        #expect(!emptyRow.collapses)
        try controller.workspace.load()
        #expect(fullRow.collapses)
        #expect(!emptyRow.collapses)
    }

    private var openTitles: [String] {
        ["Open in Finder"] + (ExternalApps.vscode == nil ? [] : ["Open in VS Code"])
    }

    private func expectCommands(_ groups: [[RowCommand]], titles: [[String]], disabled: [String] = [],
                                destructive: [String] = []) {
        #expect(groups.map { $0.map(\.title) } == titles)
        for command in groups.flatMap({ $0 }) {
            #expect(command.enabled == !disabled.contains(command.title))
            #expect(command.role == (destructive.contains(command.title) ? .destructive : .normal))
        }
        let spoken = titles.flatMap { $0 }.filter { !disabled.contains($0) }.map {
            $0.hasSuffix("…") ? String($0.dropLast()) : $0
        }
        #expect(RowCommand.accessible(in: groups).map(\.accessibilityTitle) == spoken)
    }

    @Test func taskCommandsKeepTheirGroupsKindsAndEnabledActions() throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        try controller.workspace.load()
        for kind in ["Task", "Review"] {
            for driven in [false, true] {
                for window in [nil, "w"] as [String?] {
                    var value = row(windowId: window, kindName: kind)
                    value.underOperator = driven
                    value.canMoveUp = true
                    value.jiraUrl = "https://jira.example/browse/TEST-1"
                    let view = TaskRowView(row: value, controller: controller)
                    let titles = (driven ? [["Take Over"]] : []) + [["Rename…"], openTitles + ["Open in Jira"]]
                        + (driven ? [] : [["Move Up", "Move Down"]]) + [["Archive \(kind)", "Remove \(kind)…"]]
                    expectCommands(view.commands(removing: false), titles: titles,
                        disabled: driven ? [] : ["Move Down"], destructive: ["Remove \(kind)…"])
                    expectCommands(view.commands(removing: true), titles: titles,
                        disabled: ["Take Over", "Rename…", "Move Up", "Move Down", "Archive \(kind)", "Remove \(kind)…"],
                        destructive: ["Remove \(kind)…"])
                }
            }
        }
        var issue = row(windowId: nil)
        issue.ticketIsGitLabIssue = true
        issue.jiraUrl = "https://gitlab.example/repo/-/issues/1"
        expectCommands(TaskRowView(row: issue, controller: controller).commands(removing: false),
            titles: [["Rename…"], openTitles + ["Open in GitLab"], ["Move Up", "Move Down"], ["Archive Task", "Remove Task…"]],
            disabled: ["Move Up", "Move Down"],
            destructive: ["Remove Task…"])
    }

    @Test(arguments: [false, true], [false, true])
    func projectTaskCommandsReflectGroupEdges(up: Bool, down: Bool) throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        var value = row(windowId: nil)
        value.canMoveUp = up; value.canMoveDown = down
        let titles = [["Rename…"], openTitles, ["Move Up", "Move Down"], ["Archive Task", "Remove Task…"]]
        let view = TaskRowView(row: value, controller: controller)
        expectCommands(view.commands(removing: false), titles: titles,
            disabled: ["Rename…", "Move Up", "Move Down", "Archive Task", "Remove Task…"], destructive: ["Remove Task…"])
        try controller.workspace.load()
        expectCommands(view.commands(removing: false), titles: titles,
            disabled: (up ? [] : ["Move Up"]) + (down ? [] : ["Move Down"]), destructive: ["Remove Task…"])
    }

    @Test func lockedTaskAndTerminalKeepOpenCommands() {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        var value = row(windowId: nil)
        value.underOperator = true
        expectCommands(TaskRowView(row: value, controller: controller).commands(removing: false),
            titles: [["Take Over"], ["Rename…"], openTitles, ["Archive Task", "Remove Task…"]],
            disabled: ["Take Over", "Rename…", "Archive Task", "Remove Task…"], destructive: ["Remove Task…"])
        expectCommands(terminalView(controller).commands(), titles: [["Rename…"], openTitles, ["Remove Terminal"]],
            disabled: ["Rename…", "Remove Terminal"], destructive: ["Remove Terminal"])
    }

    private func terminalView(_ controller: AppController, window: String? = nil) -> TerminalRowView {
        let project = Project.make()
        let terminal = TerminalItem(id: UUID(), projectId: project.id, name: "Shell", windowId: window, createdAt: Date())
        let value = TerminalRow(id: terminal.id, name: terminal.name, branch: .none,
                                avatars: AvatarGroup(marks: [], overflow: 0), status: .idle)
        return TerminalRowView(row: value, terminal: terminal, project: project, controller: controller)
    }

    @Test func terminalCommandsDoNotDependOnItsWindow() throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        try controller.workspace.load()
        for window in [nil, "w"] as [String?] {
            expectCommands(terminalView(controller, window: window).commands(),
                titles: [["Rename…"], openTitles, ["Remove Terminal"]], destructive: ["Remove Terminal"])
        }
    }

    /// What a project heading and a divider offer, in the menu's order: tasks and signals have Move Up and Move Down alone.
    private let itemMoves = ["Move to Top", "Move Up", "Move Down", "Move to Bottom"]

    @Test func dividerCommandsAtBothEndsAndWhileLocked() {
        for enabled in [false, true] {
            for first in [false, true] {
                let entry = DividerEntry(divider: SidebarDivider(id: UUID(), name: "Work"),
                                         canMoveUp: !first, canMoveDown: first)
                let view = DividerRow(entry: entry, enabled: enabled, rename: {}, move: { _ in }, delete: {})
                expectCommands(view.commands(), titles: [["Rename…"], itemMoves, ["Remove Divider"]],
                    disabled: enabled ? (first ? Array(itemMoves.prefix(2)) : Array(itemMoves.suffix(2)))
                        : ["Rename…"] + itemMoves + ["Remove Divider"],
                    destructive: ["Remove Divider"])
            }
        }
    }

    @Test func projectCommandsShareTheirAddGroupAndKeepPullAndEdges() throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        for unlocked in [false, true] {
            if unlocked { try controller.workspace.load() }
            for (provider, first) in [(Provider.gitlab, true), (.github, false), (.none, true)] {
                let project = Project.make(provider: provider)
                let value = HeadingValue(ProjectSection(project: project, tasks: [], terminals: [], canMoveUp: !first, canMoveDown: first))
                let view = HeadingRow(value: value, controller: controller)
                let git = provider != .none
                let titles = [["New Task…", "New Review…", "New Terminal…"], openTitles, ["Edit Project…"]]
                    + (git ? [["Pull Default Branch"]] : []) + [itemMoves, ["Remove Project…"]]
                let edge = first ? itemMoves.prefix(2) : itemMoves.suffix(2)
                let disabled = unlocked ? edge + (git ? [] : ["New Task…", "New Review…"])
                    : ["New Task…", "New Review…", "New Terminal…", "Edit Project…"] + itemMoves + ["Remove Project…"]
                expectCommands(view.commands(), titles: titles, disabled: disabled, destructive: ["Remove Project…"])
            }
        }
    }

    /// A project's heading in the Operator's section and its dividers are labels: no menu and no "+", locked or not.
    @Test func operatorProjectHeadingsAndDividersHaveNoCommands() throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        for unlocked in [false, true] {
            if unlocked { try controller.workspace.load() }
            let project = Project.make(provider: .gitlab)
            let value = HeadingValue(operatorSection: ProjectSection(project: project, tasks: [], terminals: []))
            #expect(value.id == OperatorSession.projectRowID(project.id) && value.kind == .operatorProject(project))
            expectCommands(HeadingRow(value: value, controller: controller).commands(), titles: [])
            let divider = DividerEntry(divider: SidebarDivider(id: UUID(), name: "Later"), canMoveUp: false, canMoveDown: false)
            expectCommands(DividerRow(label: divider, rows: controller.rows).commands(), titles: [])
        }
    }

    /// The Operator heading's + adds a signal; its section has no dividers of its own.
    @Test func operatorHeadingOwnsPauseEvenWithoutSignalsOrChatAndAddsSignals() throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        let add = [["New Signal…"]]
        for unlocked in [false, true] {
            if unlocked { try controller.workspace.load() }
            for paused in [false, true] {
                let title = paused ? "Resume Operator" : "Pause Operator"
                expectCommands(SectionHeading.commands(kind: .operator, paused: paused, controller: controller),
                    titles: [[title]], disabled: unlocked ? [] : [title])
            }
            expectCommands(SectionHeading(controller: controller, kind: .operator).addCommands(),
                titles: add, disabled: unlocked ? [] : ["New Signal…"])
            expectCommands(SectionHeading.commands(kind: .projects, paused: false, controller: controller), titles: [])
            // The Projects' + separates signal creation from project and divider actions.
            expectCommands(SectionHeading(controller: controller, kind: .projects).addCommands(),
                titles: [["Add Project…", "Add Divider…"], ["New Signal…"]],
                disabled: unlocked ? [] : ["Add Project…", "New Signal…", "Add Divider…"])
        }
        var world = SignalWorld(); world.signal()
        controller.workspace.mutate { $0.signals = world.state.signals }
        expectCommands(SectionHeading(controller: controller, kind: .operator).addCommands(), titles: add)
        expectCommands(SignalOperatorRow.commands(value: controller.rows.signalOperator, controller: controller),
                       titles: [["Open Operator Chat"]])
        var retryable = controller.rows.signalOperator
        retryable.canRetryWake = true
        expectCommands(SignalOperatorRow.commands(value: retryable, controller: controller),
                       titles: [["Open Operator Chat", "Retry Wake"]])
    }
}
