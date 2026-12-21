import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The pane window as `RowFocus` drives it, with no window: what it was asked to show, and how often to step back.
@MainActor
final class RecordingPane: PanePresenting {
    private(set) var shown: [(draft: UUID, key: Bool)] = []
    private(set) var hidden = 0
    func show(_ draft: UUID, key: Bool) { shown.append((draft, key)) }
    func hide() { hidden += 1 }
}

extension RaceFixture {
    /// A New Task draft in `project` (the fixture's own by default), opened as File › New Task opens one, and ready.
    @discardableResult
    func openDraft(in project: Project? = nil) async throws -> TaskCreationModel {
        controller.panes.newTask(project: project ?? self.project)
        for preparing in controller.panes.preparing { await preparing.value }
        guard case .newTask(let model)? = controller.panes.drafts.last?.form else { throw ActionUnavailable("No draft opened.") }
        return model
    }
}

/// Forms as drafts beside the sidebar: any number at once, each with its row, kept across choosing other rows, and a
/// create from one taking the selection only if it is still chosen.
@MainActor @Suite(.blocking) struct PaneCoordinatorTests {
    @Test func twoDraftsAtOnceKeepTheirOwnForms() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let other = Project.make(name: "Other", path: fixture.repo.path, addedAt: Date())
        controller.workspace.mutate { $0.items.append(.project(other)) }

        let first = try await fixture.openDraft()
        first.draft.setTitle("First thing")
        first.step = 2
        let second = try await fixture.openDraft(in: other)

        #expect(controller.panes.drafts.map(\.id) == [first.id, second.id])
        #expect(first.draft.title == "First thing" && first.step == 2, "the first form is as it was left")
        #expect(controller.focus.selection == .draft(second.id), "the newest draft is chosen")
        #expect(controller.rows.sections.first { $0.project.id == fixture.project.id }?.drafts.map(\.id) == [first.id])
        #expect(controller.rows.sections.first { $0.project.id == other.id }?.drafts.map(\.id) == [second.id])
        #expect(controller.panes.draft(first.id)?.stepLine == "Step 2 of 3 · Agent")
    }

    /// The person chose another row while the form was read: the draft is added, its row there to come back to, but
    /// the selection stays where they put it.
    @Test func aLatePreparationAddsItsDraftWithoutTakingTheSelection() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.panes.newTask(project: fixture.project)
        controller.focus.browse(.project(fixture.project.id))
        for preparing in controller.panes.preparing { await preparing.value }

        #expect(controller.panes.drafts.count == 1)
        #expect(controller.focus.selection == .project(fixture.project.id))
    }

    /// A sheet opened while the form was read (⌘N, then ⌘D): the sheet keeps the keyboard, and the draft's row waits.
    @Test func aLatePreparationLeavesASheetOpenedMeanwhileTheKeyboard() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = RecordingPane()
        controller.focus.pane = pane
        controller.panes.newTask(project: fixture.project)
        controller.sheets.presentNewDivider()
        for preparing in controller.panes.preparing { await preparing.value }

        #expect(controller.panes.drafts.count == 1)
        #expect(controller.sheet?.id == AppController.SheetKind.newDivider.id)
        #expect(pane.shown.isEmpty, "the pane window does not take the keyboard from the sheet")
    }

    /// The same with the sheet closed again before the form was ready: it was the last thing asked for, so the draft
    /// still only waits in the sidebar.
    @Test func aLatePreparationYieldsToASheetOpenedAndClosedMeanwhile() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = RecordingPane()
        controller.focus.pane = pane
        controller.panes.newTask(project: fixture.project)
        controller.sheets.presentNewDivider()
        controller.sheet = nil
        for preparing in controller.panes.preparing { await preparing.value }

        #expect(controller.panes.drafts.count == 1)
        #expect(pane.shown.isEmpty)
    }

    /// ⌘, then ⌘N: the draft asked for last is the form typed into, and Settings, still being read, is dropped.
    @Test func aNewDraftDropsASheetStillBeingPrepared() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.sheets.presentSettings()
        let preparing = try #require(controller.sheets.preparingSheet)
        let draft = try await fixture.openDraft()
        await preparing.value

        #expect(preparing.isCancelled)
        #expect(controller.sheet == nil)
        #expect(controller.focus.selection == .draft(draft.id))
    }

    @Test func choosingADraftShowsItsFormAndAnyOtherRowStepsItBack() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = RecordingPane()
        controller.focus.pane = pane
        let task = try await fixture.addTask(windowId: nil)
        let model = try await fixture.openDraft()
        #expect(pane.shown.last?.draft == model.id && pane.shown.last?.key == true, "a new draft takes the keyboard")

        controller.focus.peek(id: task.id)
        #expect(pane.hidden > 0, "another row orders the pane window out")
        let hidden = pane.hidden

        controller.focus.peek(id: model.id)
        #expect(controller.focus.selection == .draft(model.id), "a draft is on the arrow path")
        #expect(pane.shown.last?.draft == model.id && pane.shown.last?.key == false, "a peek leaves the keyboard in the sidebar")
        #expect(pane.hidden == hidden)

        controller.choose(.draft(model.id))
        #expect(pane.shown.last?.key == true, "↩ or a click gives it the keyboard")
        #expect(controller.targetProject?.id == fixture.project.id, "⌘N with a draft chosen starts another in its project")
    }

    /// A draft's row hears its own selection however the workspace changed since it last drew: its cell is kept,
    /// though the workspace does not know the row.
    @Test func aDraftsRowHearsItsSelectionAfterAWorkspaceChange() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let model = try await fixture.openDraft()
        controller.focus.browse(.project(fixture.project.id))
        let redrawn = Mutex(false)
        withObservationTracking { _ = controller.focus.isSelected(model.id) } onChange: { redrawn.withLock { $0 = true } }
        controller.workspace.mutate { $0.lastModelByAgent[.claude] = "opus" }
        controller.focus.select(.draft(model.id))
        #expect(redrawn.withLock { $0 })
        #expect(controller.focus.isSelected(model.id))
    }

    @Test func discardingAsksOnlyWhenSomethingWasTyped() async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Keep Editing", "Discard"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let untouched = try await fixture.openDraft()
        await controller.panes.discard(untouched.id)
        #expect(controller.panes.drafts.isEmpty && fixture.prompter.asked.isEmpty)
        #expect(controller.focus.selection == nil, "its row went, and the selection with it")

        let typed = try await fixture.openDraft()
        typed.draft.setTitle("Something")
        await controller.panes.discard(typed.id)
        #expect(controller.panes.draft(typed.id) != nil, "Keep Editing keeps it")
        await controller.panes.discard(typed.id)
        #expect(controller.panes.drafts.isEmpty)
        #expect(fixture.prompter.asked.count == 2)
    }

    @Test func removingAProjectDropsItsDrafts() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let model = try await fixture.openDraft()
        controller.workspace.mutate { $0.items = [] }
        #expect(controller.panes.draft(model.id) == nil)
        #expect(controller.focus.selection == nil)
    }

    /// A project's first task starts as a draft under a project with no rows: the project opens for it, the draft is
    /// on the arrow path, and a project folded before is unfolded to show it.
    @Test func aDraftOpensAProjectWithNoOtherRows() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.workspace.mutate { $0.updateProject(id: fixture.project.id) { $0.collapsed = true } }
        #expect(controller.rows.sections.first?.collapsed == true, "an empty project draws folded")

        let model = try await fixture.openDraft()
        #expect(controller.projects.hasRows(fixture.project), "its draft is a row of its own")
        controller.reveal(.draft(model.id))
        #expect(controller.state.project(id: fixture.project.id)?.collapsed == false)
        #expect(controller.rows.sections.first?.collapsed == false)
        #expect(controller.rows.isDrawn(.draft(model.id)))
    }

    // -- a draft's create ---------------------------------------------------------------
    @Test func aCreateFromTheChosenDraftSelectsItsTaskAndRaisesItsWindow() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        let model = try await fixture.openDraft()

        try await controller.launcher.createTask(draft: fixture.draft("Work"), project: fixture.project, form: model.id)

        let task = try #require(controller.state.tasks.first)
        #expect(controller.focus.selection == .task(task.id), "the draft's row gives way to the task's")
        let open = try #require(server.requests("window.createTask").first)
        #expect(open.params["background"] as? Bool == true, "opened behind, then raised")
        try await server.received("window.activate")
        #expect(server.requests("window.activate").first?.params["windowId"] as? String == task.windowId)
    }

    /// The person moved on while the window opened: it stays behind, and nothing is selected for them.
    @Test func aCreateThatFinishesWhileThePersonIsElsewhereTakesNothing() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon(holding: "window.createTask")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        let model = try await fixture.openDraft()

        let create = Task { try await controller.launcher.createTask(draft: fixture.draft("Work"), project: fixture.project, form: model.id) }
        try await server.received("window.createTask")
        controller.focus.browse(.project(fixture.project.id))
        server.release()
        try await create.value

        #expect(controller.focus.selection == .project(fixture.project.id))
        #expect(server.requests("window.activate").isEmpty)
    }

    /// iTerm2 makes a window opened behind key, then the one before it again, and reports both: with iTerm2 not the
    /// frontmost app, neither is the person's choice.
    @Test func theCreatesOwnWindowActivationsLeaveTheDraftChosen() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon(holding: "window.createTask")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        controller.focus.itermIsFrontmost = { false }
        let before = try await fixture.addTask(windowId: "alive")
        let model = try await fixture.openDraft()

        let create = Task { try await controller.launcher.createTask(draft: fixture.draft("Session timeout"), project: fixture.project, form: model.id) }
        try await server.received("window.createTask")
        controller.helper.handle(.windowActivated("reopened"))
        controller.helper.handle(.windowActivated("alive"))
        #expect(controller.focus.selection == .draft(model.id))
        server.release()
        try await create.value

        let task = try #require(controller.state.tasks.first { $0.id != before.id })
        #expect(controller.focus.selection == .task(task.id))
        try await server.received("window.activate")

        // With iTerm2 the frontmost app, a window coming forward is the person's: a click there, or a notification.
        let other = try await fixture.openDraft()
        controller.focus.itermIsFrontmost = { true }
        controller.helper.handle(.windowActivated("alive"))
        #expect(controller.focus.selection == .task(before.id))
        #expect(controller.panes.draft(other.id) != nil, "the draft stays, to come back to")
    }

    /// With iTerm2 not the frontmost app, no iTerm2 window activation moves the selection, wherever it is: the person
    /// went on to a heading, or to another app, while a draft's window opened behind, and iTerm2 put the window before
    /// it back in front.
    @Test func anActivationWithITerm2BehindNeverMovesTheSelection() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.focus.itermIsFrontmost = { false }
        _ = try await fixture.addTask(windowId: "alive")
        controller.focus.browse(.project(fixture.project.id))
        controller.helper.handle(.windowActivated("alive"))
        #expect(controller.focus.selection == .project(fixture.project.id))
    }

    /// The new task's row chosen while its window was still opening behind: choosing it opened nothing, so the create
    /// raises it once it is there.
    @Test func theNewTaskChosenWhileItsWindowOpensIsRaisedWhenItHasOpened() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon(holding: "window.createTask")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        let model = try await fixture.openDraft()

        let create = Task { try await controller.launcher.createTask(draft: fixture.draft("Session timeout"), project: fixture.project, form: model.id) }
        try await server.received("window.createTask")
        let task = try #require(controller.state.tasks.first)
        controller.focus.browse(.task(task.id))
        server.release()
        try await create.value

        #expect(controller.focus.selection == .task(task.id))
        try await server.received("window.activate")
        let opened = try #require(controller.state.tasks.first { $0.id == task.id }?.windowId)
        #expect(server.requests("window.activate").first?.params["windowId"] as? String == opened)
    }

    /// Clicked rather than arrowed onto while its window opened: the create raises it as the click asked, iTerm2 and
    /// the keyboard with it.
    @Test func theNewTaskClickedWhileItsWindowOpensGetsTheKeyboard() async throws {
        let activated = Mutex(0)
        let fixture = try await RaceFixture(activateIterm: { activated.withLock { $0 += 1 } })
        let server = RecordingDaemon(holding: "window.createTask")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        // iTerm2 known, as once the first connected snapshot is in: a click opens and raises rather than waiting.
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [], usage: .empty)))
        let model = try await fixture.openDraft()

        let create = Task { try await controller.launcher.createTask(draft: fixture.draft("Session timeout"), project: fixture.project, form: model.id) }
        try await server.received("window.createTask")
        let task = try #require(controller.state.tasks.first)
        controller.choose(.task(task.id))
        server.release()
        try await create.value

        await eventually(describing: "iTerm2 brought forward") { activated.withLock { $0 } == 1 }
        #expect(controller.focus.selection == .task(task.id))
    }

    /// A recovery and the create after it are one: the project cannot be removed between them, or the create would
    /// add a row to a project that is gone, and no save would succeed after it.
    @Test func aRecoveryHoldsItsProjectUntilItsCreateEnds() async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "OK"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let git = fixture.git, repo = fixture.repo.path
        try await BackgroundWork.run { try git.run(["switch", "-q", "-c", "elsewhere"], in: repo) }

        try await controller.launcher.recover(.switchProjectFolder(off: "elsewhere", to: "main"), in: fixture.project)
        #expect(controller.work.isRunning(.creatingTask, onProject: fixture.project.id), "held for the create")
        await controller.projects.confirmRemove(project: fixture.project)
        #expect(controller.state.project(id: fixture.project.id) != nil, "its removal is refused meanwhile")
        #expect(fixture.prompter.asked.first?.message.contains("can’t be removed yet") == true)

        try await controller.launcher.createTask(draft: fixture.draft("Work"), project: fixture.project)
        #expect(!controller.work.isRunning(.creatingTask, onProject: fixture.project.id), "the create lets it go")
        #expect(controller.state.tasks.count == 1)
        #expect(controller.workspace.flush())
    }

    /// A recovery that fails lets the project go at once.
    @Test func aFailedRecoveryHoldsNothing() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let git = fixture.git, repo = fixture.repo.path
        try await BackgroundWork.run { try git.run(["switch", "-q", "-c", "elsewhere"], in: repo) }
        await #expect(throws: (any Error).self) {
            try await controller.launcher.recover(.switchProjectFolder(off: "elsewhere", to: "nowhere"), in: fixture.project)
        }
        #expect(!controller.work.isRunning(.creatingTask, onProject: fixture.project.id))
    }
}
