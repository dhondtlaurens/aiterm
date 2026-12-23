import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The pane window as `RowFocus` drives it, with no window: what it was asked to show, and how often to step back.
@MainActor
final class RecordingPane: PanePresenting {
    private(set) var shown: [(id: UUID, key: Bool)] = []
    private(set) var hidden = 0
    func show(_ id: UUID, key: Bool) { shown.append((id, key)) }
    func hide() { hidden += 1 }
    var isKey = true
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

extension RaceFixture {
    /// A New Review draft in the fixture's project, opened as File › New Review opens one, and ready.
    @discardableResult
    func openReview() async throws -> ReviewCreationModel {
        controller.panes.newReview(project: project)
        for preparing in controller.panes.preparing { await preparing.value }
        guard case .newReview(let model)? = controller.panes.drafts.last?.form else { throw ActionUnavailable("No draft opened.") }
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
        #expect(controller.panes.draft(first.id)?.model.typedName == "First thing")
        #expect(controller.panes.draft(second.id)?.model.typedName == nil, "its row says the form's name until then")
        #expect(controller.panes.draft(first.id)?.model.stepLine == "Agent · 2 of 3")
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

    /// Add Divider asked for while the form was read (⌘N, then ⌘D) keeps the keyboard, also when it is closed again: it was
    /// the last thing asked for, so the draft only waits in the sidebar.
    @Test(arguments: [false, true]) func aLatePreparationTakesNothingFromAOneFieldForm(closedAgain: Bool) async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = RecordingPane()
        controller.focus.pane = pane
        controller.panes.newTask(project: fixture.project)
        controller.panes.addDivider()
        let asked = try #require(controller.panes.lists.keys.first)
        if closedAgain { controller.panes.close(asked) }
        for preparing in controller.panes.preparing { await preparing.value }

        #expect(controller.panes.drafts.count == 1)
        #expect(pane.shown.allSatisfy { $0.id == asked.id })
        #expect(controller.focus.selection == (closedAgain ? nil : .list(asked)))
    }

    /// Settings asked for while the form was read is what is being typed in, also when it is closed again.
    @Test(arguments: [false, true]) func aLatePreparationTakesNothingFromSettings(closedAgain: Bool) async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        // Asked for after Settings, a draft would drop it; asked for before, it finds Settings open.
        try await fixture.openSettings()
        controller.panes.close(.settings)
        let pane = RecordingPane()
        controller.focus.pane = pane
        controller.panes.newTask(project: fixture.project)
        try await fixture.openSettings()
        if closedAgain { controller.panes.close(.settings) }
        for preparing in controller.panes.preparing { await preparing.value }

        #expect(controller.panes.drafts.count == 1)
        #expect(pane.shown.allSatisfy { $0.id == PaneList.settings.id })
        #expect(controller.focus.selection == (closedAgain ? nil : .list(.settings)))
    }

    /// Open already, Settings and Backpack Mode come forward: that too keeps the keyboard from a draft read meanwhile.
    @Test(arguments: [false, true]) func aLatePreparationTakesNothingFromAFormBroughtForward(backpack: Bool) async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        if backpack { controller.panes.openBackpack(controller.backpack) } else { try await fixture.openSettings() }
        let pane = RecordingPane()
        controller.focus.pane = pane
        controller.panes.newTask(project: fixture.project)
        if backpack { controller.panes.openBackpack(controller.backpack) } else { controller.presentSettings() }
        for preparing in controller.panes.preparing { await preparing.value }

        #expect(controller.panes.drafts.count == 1)
        #expect(pane.shown.allSatisfy { $0.id == (backpack ? PaneList.backpack : .settings).id })
    }

    /// ⌘N, then ⌘R before either is read: the one asked for last is typed into, whichever is ready first.
    @Test(arguments: [false, true]) func theDraftAskedForLastIsChosen(reviewLast: Bool) async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let panes = fixture.controller.panes, project = fixture.project
        if reviewLast { panes.newTask(project: project); panes.newReview(project: project) }
        else { panes.newReview(project: project); panes.newTask(project: project) }
        for preparing in panes.preparing { await preparing.value }

        #expect(panes.drafts.count == 2)
        let chosen = try #require(panes.drafts.first { fixture.controller.focus.selection == .draft($0.id) })
        let isReview = if case .newReview = chosen.form { true } else { false }
        #expect(isReview == reviewLast)
    }

    /// ⌘, then ⌘N: the draft asked for last is the form typed into, and Settings, still being read, is dropped.
    @Test func aNewDraftDropsASheetStillBeingPrepared() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.presentSettings()
        let preparing = try #require(controller.forms.preparing)
        let draft = try await fixture.openDraft()
        await preparing.value

        #expect(preparing.isCancelled)
        #expect(controller.panes.settings == nil)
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
        #expect(pane.shown.last?.id == model.id && pane.shown.last?.key == true, "a new draft takes the keyboard")

        controller.focus.peek(id: task.id)
        #expect(pane.hidden > 0, "another row orders the pane window out")
        let hidden = pane.hidden

        controller.focus.peek(id: model.id)
        #expect(controller.focus.selection == .draft(model.id), "a draft is on the arrow path")
        #expect(pane.shown.last?.id == model.id && pane.shown.last?.key == false, "a peek leaves the keyboard in the sidebar")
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

    /// New Review beside New Task: each with its own form, name and steps, and a search half typed in the review's own
    /// ticket field is kept while another row is chosen, and asked about before it is lost.
    @Test func aReviewIsADraftThatKeepsItsHalfTypedTicketSearch() async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Keep Editing"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let task = try await fixture.openDraft(), review = try await fixture.openReview()
        #expect(controller.panes.drafts.map(\.model.formName) == ["New task", "New review"])
        #expect(controller.panes.draft(review.id)?.model.stepLine == "Review · 1 of 3")
        #expect(!review.isEdited)

        await review.openingTicketSearch()
        review.setTicketQuery("time")
        controller.focus.select(.draft(task.id))
        controller.focus.select(.draft(review.id))
        await review.openingTicketSearch()
        #expect(review.ticketQuery == "time", "coming back starts no empty search over it")
        #expect(review.isEdited)
        await controller.panes.discard(review.id)
        #expect(controller.panes.draft(review.id) != nil && fixture.prompter.asked.count == 1)
    }

    // -- the lists -----------------------------------------------------------------------
    /// The Archive is a selection of its own: it stays open with its search while another row is chosen, and closing it
    /// selects the row that was selected before it as an arrow key does, without the keyboard.
    @Test func aListKeepsItsSearchAndClosesBackToTheRowBefore() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = RecordingPane()
        controller.focus.pane = pane
        let draft = try await fixture.openDraft()
        controller.presentArchive()
        #expect(controller.focus.selection == .list(.archive) && !controller.focus.isSelected(draft.id))
        guard case .archive(let archive)? = controller.panes.lists[.archive]?.model else { Issue.record("no Archive"); return }
        archive.query = "login"

        controller.focus.select(.project(fixture.project.id))
        #expect(controller.panes.lists[.archive] != nil, "open still, out of the way")
        controller.presentArchive()
        guard case .archive(let again)? = controller.panes.lists[.archive]?.model else { Issue.record("no Archive"); return }
        #expect(again === archive && again.query == "login")
        controller.panes.close(.archive)
        #expect(controller.focus.selection == .project(fixture.project.id))
        #expect(controller.panes.lists.isEmpty)

        controller.focus.select(.draft(draft.id))
        controller.presentArchive()
        controller.presentSignals(.projects)
        controller.panes.close(.signals(.projects))
        #expect(controller.focus.selection == .draft(draft.id), "from one list to another, the row before both")
        #expect(pane.shown.last?.id == draft.id && pane.shown.last?.key == false)
        controller.panes.close(.archive)
        #expect(controller.focus.selection == .draft(draft.id), "a list out of the way closes without moving the selection")

        // The row it was opened from went meanwhile: nothing is selected.
        controller.presentArchive()
        controller.panes.close(draft.id)
        controller.panes.close(.archive)
        #expect(controller.focus.selection == nil)
    }

    /// A signal's save that ends goes back to its list on its own: Settings asked for meanwhile still comes.
    @Test func aSavedSignalLeavesSettingsAskedForMeanwhileToCome() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = RecordingPane()
        controller.focus.pane = pane
        controller.presentSignals(.projects)
        controller.panes.open(signal: SignalSnapshots.model(.jira))
        let draft = try #require(controller.panes.drafts.first)
        controller.presentSettings()
        controller.panes.close(draft.id)
        #expect(controller.focus.selection == .list(.signals(.projects)))
        await controller.forms.preparing?.value
        #expect(controller.focus.selection == .list(.settings))
    }

    /// The Archive opened while a draft submits: the draft is no longer chosen, so its create takes nothing.
    @Test func aCreateThatFinishesBehindTheArchiveTakesNothing() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon(holding: "window.createTask")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        let model = try await fixture.openDraft()
        let submitted = fixture.draft("Quiet work")
        let create = Task { try await controller.launcher.createTask(draft: submitted, project: fixture.project, form: model.id) }
        try await server.received("window.createTask")
        controller.presentArchive()
        server.release()
        try await create.value
        #expect(controller.focus.selection == .list(.archive))
        #expect(server.requests("window.activate").isEmpty)
    }

    // -- a draft's create ---------------------------------------------------------------
    /// A review as a task: the person moved on while it opened, in a window of its own or as a tab in the task that has
    /// its branch, and nothing is selected or raised for them.
    @Test(arguments: [false, true]) func aReviewThatFinishesWhileThePersonIsElsewhereTakesNothing(inItsBranchsTask: Bool) async throws {
        let fixture = try await RaceFixture()
        let method = inItsBranchsTask ? "tab.create" : "window.createTask"
        let server = RecordingDaemon(holding: method)
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        if inItsBranchsTask { _ = try await fixture.addTask(windowId: "alive") }
        else { try fixture.git.run(["branch", "feat/work"], in: fixture.repo.path) }
        let model = try await fixture.openReview()
        var draft = model.draft
        draft.setTitle("Review work"); draft.setBranch("feat/work")

        let submitted = draft
        let create = Task { try await controller.launcher.createReview(draft: submitted, project: fixture.project, form: model.id) }
        try await server.received(method)
        controller.focus.browse(.project(fixture.project.id))
        server.release()
        try await create.value

        #expect(controller.focus.selection == .project(fixture.project.id))
        #expect(server.requests("window.activate").isEmpty)
    }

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

    /// Settings asked for while the task's window opens still comes, over the task the create selects on its own.
    @Test func aCreateLeavesSettingsAskedForMeanwhileToCome() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon(holding: "window.createTask")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        let model = try await fixture.openDraft()
        let create = Task { try await controller.launcher.createTask(draft: fixture.draft("Work"), project: fixture.project, form: model.id) }
        try await server.received("window.createTask")
        let choices = controller.focus.choices
        server.release()
        try await create.value
        #expect(controller.focus.selection == .task(try #require(controller.state.tasks.first).id))
        #expect(controller.focus.choices == choices, "the app moved it, not the person")

        let next = try await fixture.openDraft()
        let again = Task { try await controller.launcher.createTask(draft: fixture.draft("More"), project: fixture.project, form: next.id) }
        controller.presentSettings()
        try await again.value
        await eventually(describing: "Settings") { controller.panes.settings != nil }
        #expect(controller.focus.selection == .list(.settings))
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

        try await controller.launcher.recover(.switchProjectFolder(off: "elsewhere", to: "main", folder: "atlas"), in: fixture.project)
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
            try await controller.launcher.recover(.switchProjectFolder(off: "elsewhere", to: "nowhere", folder: "atlas"), in: fixture.project)
        }
        #expect(!controller.work.isRunning(.creatingTask, onProject: fixture.project.id))
    }

    /// Every open form has the new accounts at once, however slow the search of the one before it.
    @Test func aSlowSearchKeepsNoOtherFormOnTheOldAccounts() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let panes = fixture.controller.panes
        let prepared = ProjectPreparation(project: fixture.project)
        let entered = TestLatch(), release = TestLatch()
        let slow = ProjectSheetModel(preparation: prepared, editing: true, git: .hermetic(), canChange: { true }, inspect: { _ in prepared },
                                     chooseFolder: { nil }, loadProjects: { entered.signal(); await release.wait(); return [] }, commit: { _, _ in })
        panes.open(PaneCoordinator.Draft(form: .project(slow)), select: false)
        let model = try await fixture.openDraft()
        await model.reconnect(search: { _ in [] }, jiraConnected: true)
        panes.accountsChanged()
        await entered.wait()
        await eventually(describing: "the second form's accounts") { !model.kind.jiraConnected }
        release.signal()
        await panes.reconnecting?.value
    }

    /// Two drafts that want one folder: once the first has made it, the second names the next.
    @Test func aDraftNamesAnotherFolderOnceItsOwnIsTaken() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let first = try await fixture.openDraft(), second = try await fixture.openDraft()
        second.draft.setFullBranch("fix/login")
        #expect(second.worktreeSlug == "login")
        try FileManager.default.createDirectory(atPath: "\(fixture.project.path)/\(Worktree.directoryName)/login", withIntermediateDirectories: true)
        fixture.controller.panes.close(first.id)
        #expect(second.worktreeSlug == "login-2")
    }

    /// Another account saved in Settings beside an open form: the search goes on with it, for what is typed.
    @Test func anOpenFormSearchesWithTheAccountsSavedBesideIt() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let model = try await fixture.openDraft()
        model.itemSearch.query = "pay"
        var asked: [String] = []
        await model.reconnect(search: { asked.append($0); return [] }, jiraConnected: true)
        #expect(asked == ["pay"] && model.query == "pay" && model.kind.jiraConnected)

        // Settings' save reaches every open form: with no account there, the search says so again.
        fixture.controller.signalController.connectionsChanged()
        await fixture.controller.panes.reconnecting?.value
        #expect(!model.kind.jiraConnected && model.searchError != nil)

        // One discarded while its accounts are read starts nothing again.
        fixture.controller.panes.close(model.id)
        model.itemSearch.query = "pay"
        await model.reconnect(search: { asked.append($0); return [] }, jiraConnected: true)
        #expect(asked == ["pay"])
    }
}
