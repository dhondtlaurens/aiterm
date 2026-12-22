import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// New and Edit Signal as drafts: a row in the section it is for, one form for each signal, and everything it says and
/// saves read from the workspace as it is now rather than as it was when the form opened.
@MainActor @Suite(.blocking) struct SignalDraftTests {
    private func opened(_ controller: AppController) throws -> SignalModel {
        guard case .signal(let model)? = controller.panes.drafts.last?.form else { throw ActionUnavailable("No signal draft opened.") }
        return model
    }

    private func fixture(prompter: ScriptedPrompter? = nil) async throws -> (RaceFixture, Signal, Signal) {
        let fixture = try await RaceFixture(prompter: prompter)
        var world = SignalWorld()
        let first = world.signal(name: "Plan tickets"), second = world.projectSignal(name: "Review tickets")
        fixture.controller.workspace.mutate { $0.signals = world.state.signals }
        return (fixture, try #require(world.state.signal(id: first)), try #require(world.state.signal(id: second)))
    }

    // -- in the sidebar ----------------------------------------------------------------------
    @Test func aSignalsDraftStandsInItsOwnSectionAndTheArrowsReachIt() async throws {
        let (fixture, _, _) = try await fixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, rows = controller.rows
        #expect(!rows.operatorHeading.folds)

        controller.presentNewSignal(kind: .operator)
        let held = try opened(controller)
        // As the drawn sidebar does for each row it is to show.
        controller.reveal(.draft(held.id))
        #expect(rows.operatorDrafts.map(\.id) == [held.id] && rows.projectDrafts.isEmpty)
        #expect(rows.operatorHeading.folds && rows.operatorOpen, "a draft alone gives the section something to show, and opens it")
        #expect(rows.isDrawn(.draft(held.id)) && rows.operatorPath.first == .draft(held.id))

        controller.presentNewSignal(kind: .project)
        let project = try opened(controller)
        controller.reveal(.draft(project.id))
        #expect(rows.projectDrafts.map(\.id) == [project.id] && rows.operatorDrafts.map(\.id) == [held.id])
        #expect(!rows.operatorOpen && rows.isDrawn(.draft(project.id)), "its own section is opened to show it")
        #expect(rows.crossing(from: .draft(project.id), down: false) == .draft(held.id))

        controller.panes.close(project.id)
        #expect(rows.projectDrafts.isEmpty)
        #expect(rows.crossing(from: .project(fixture.project.id), down: false) == .draft(held.id))
    }

    @Test func aSignalHasOneDraftHoweverOftenEditIsChosen() async throws {
        let (fixture, first, _) = try await fixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.presentNewSignal(editing: first)
        let model = try opened(controller)
        model.name = "Plan them all"
        controller.presentNewSignal(kind: .project)
        controller.presentNewSignal(editing: first)
        #expect(controller.panes.drafts.count == 2)
        #expect(controller.focus.selection == .draft(model.id) && model.name == "Plan them all", "brought back as it was left")
    }

    /// Opened from a list, a draft that closes while it is shown gives way to the list; one left behind does not take
    /// the person back.
    @Test func theListItWasOpenedFromComesBackUnlessThePersonMovedOn() async throws {
        let (fixture, first, _) = try await fixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.presentSignals(.operator)
        controller.presentNewSignal(editing: first)
        controller.panes.close(try opened(controller).id)
        #expect(controller.focus.selection == .list(.signals(.operator)))

        // Saved late, with the keyboard in Settings by then: the list is there again, and the keyboard stays.
        let pane = RecordingPane()
        controller.focus.pane = pane
        controller.presentNewSignal(editing: first)
        pane.isKey = false
        controller.panes.close(try opened(controller).id)
        #expect(controller.focus.selection == .list(.signals(.operator)) && pane.shown.last?.key == false)

        controller.presentNewSignal(editing: first)
        let left = try opened(controller)
        controller.focus.select(.project(fixture.project.id))
        controller.panes.close(left.id)
        #expect(controller.focus.selection == .project(fixture.project.id))
    }

    // -- what changed beside it --------------------------------------------------------------
    @Test func removingASignalNamesItsDraftAndTakesItAlong() async throws {
        let prompter = ScriptedPrompter(answering: "Remove Signal", "Remove Signal")
        let (fixture, first, second) = try await fixture(prompter: prompter)
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.presentNewSignal(editing: first)
        controller.removeSignal(first)
        #expect(await eventually { controller.state.signal(id: first.id) == nil })
        #expect(controller.panes.drafts.isEmpty)
        controller.removeSignal(second)
        #expect(await eventually { controller.state.signal(id: second.id) == nil })
        #expect(prompter.asked.map { $0.detail.contains("draft") } == [true, false])
    }

    /// The signal goes while its form saves: it is refused, never added again.
    @Test func aRemovedSignalIsNotSavedBack() async throws {
        let (fixture, first, _) = try await fixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.workspace.mutate { $0.removeSignal(id: first.id) }
        await #expect(throws: ActionUnavailable.self) { try await controller.signalController.save(first, editing: true) }
        #expect(controller.state.signal(id: first.id) == nil)
        try await controller.signalController.save(first)
        #expect(controller.state.signal(id: first.id) != nil, "a new one is added")
    }

    private var context: SignalContext {
        SignalContext(models: [.claude: [AgentModel(id: SignalWorld.agent.model, label: "Opus", detail: nil,
                                                    efforts: ["medium", "high"], defaultEffort: "high")]], defaults: [.claude: SignalWorld.agent])
    }

    @Test func aSignalSwitchedOffMeanwhileStaysOff() async throws {
        var world = SignalWorld(); let id = world.signal()
        let original = try #require(world.state.signal(id: id))
        var current = original, saved: Signal?
        let model = SignalModel(signal: original, projects: world.state.projects, context: context, saved: { current }, save: { saved = $0 })
        current.enabled = false; current.collapsed = true
        model.name = "Renamed"
        #expect(model.isSwitchedOff, "so its form promises no start")
        #expect(await model.create())
        #expect(saved?.name == "Renamed" && saved?.enabled == false && saved?.collapsed == true)
    }

    /// The count follows what starts and which project an item maps to, without reading the source again; coming back to
    /// the step reads nothing either.
    @Test func theCountFollowsTheWorkspace() async throws {
        var world = SignalWorld(); let id = world.signal()
        let signal = try #require(world.state.signal(id: id))
        let items = [world.ticket(), world.ticket("PAY-2"), world.ticket("OTHER-1")]
        var projects = world.state.projects, seen: [SignalSeen] = [], reads = 0
        let model = SignalModel(signal: signal, projects: projects, context: context, seen: seen,
                                preview: { _ in reads += 1; return SignalRead(items: items, complete: true) }, save: { _ in })
        #expect(!model.isPreviewCurrent)
        await model.loadPreview()
        #expect(model.startCount == 2 && model.isPreviewCurrent)
        seen = [SignalSeen(signal: id, item: items[0].item, disposition: .started, at: world.now)]
        #expect(model.startCount == 1, "one of them started meanwhile")
        projects = []
        #expect(model.startCount == 0 && reads == 1, "its project went")
        model.start.query = "labels = other"
        #expect(!model.isPreviewCurrent)
    }

    /// Write tells the query writer the projects there are when it is pressed, not those the form opened with.
    @Test func writeKnowsAProjectAddedSinceTheFormOpened() async throws {
        let prompts = Mutex<[String]>([])
        var ports = OperatorPorts.scratch()
        ports.queryWriter = HeadlessRun(locate: { "/synthetic/bin/\($0)" }, run: { _, arguments, _, _, _ in
            prompts.withLock { $0.append(arguments.joined(separator: "\n")) }
            throw CancellationError()
        })
        let controller = AppController(store: StateStore(url: try ScratchFolder.make().appendingPathComponent("state.json")),
                                       preferences: .scratch(), operatorPorts: ports)
        defer { controller.shutdown() }
        try controller.workspace.load()
        let jira = { (key: String) in [JiraProjectRef(id: key, key: key, name: key, siteURL: URL(string: "https://jira.example")!)] }
        controller.workspace.mutate { $0.append(project: .make(name: "atlas", path: "/synthetic/atlas", jiraProjects: jira("ATL"))) }
        controller.presentNewSignal(kind: .operator)
        let model = try opened(controller)
        _ = await model.writeQuery(SignalTrigger(source: .jira, description: "My tickets", query: ""), true)
        controller.workspace.mutate { $0.append(project: .make(name: "beacon", path: "/synthetic/beacon", jiraProjects: jira("BCN"))) }
        _ = await model.writeQuery(SignalTrigger(source: .jira, description: "My tickets", query: ""), true)
        let told = prompts.withLock { $0 }
        try #require(told.count == 2)
        #expect(told[0].contains("ATL") && !told[0].contains("BCN"))
        #expect(told[1].contains("ATL") && told[1].contains("BCN"))
    }

    /// A new Operator signal opens the Operator's section once it is saved, unless the person went elsewhere meanwhile.
    @Test(arguments: [false, true]) func aLateSaveLeavesTheSectionShownAlone(wentElsewhere: Bool) async throws {
        let (fixture, _, _) = try await fixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        await controller.agents.harnessSettingsModel(service: StillHarness()).load([.claude])
        controller.presentNewSignal(kind: .operator)
        let model = try opened(controller)
        for row in model.agentRows where row.choice.agent != .claude { model.removeAgent(row.id) }
        controller.setOperatorOpen(false)
        model.name = "Plan"; model.prompt = "Plan it."; model.start.query = "labels = plan"; model.done.query = "status = Done"
        controller.focus.select(wentElsewhere ? .project(fixture.project.id) : .draft(model.id))
        try #require(await model.create())
        #expect(controller.state.signals.contains { $0.name == "Plan" })
        #expect(controller.state.operatorOpen == !wentElsewhere)
    }

    /// Another account finds other items: what was read with the one before no longer answers.
    @Test func aChangedConnectionReadsThePreviewAgain() async throws {
        var world = SignalWorld(); let id = world.signal()
        let signal = try #require(world.state.signal(id: id)), item = world.ticket()
        var changes = 0
        let model = SignalModel(signal: signal, projects: world.state.projects, context: context, connections: changes,
                                preview: { _ in SignalRead(items: [item], complete: true) }, save: { _ in })
        await model.loadPreview()
        #expect(model.isPreviewCurrent)
        changes += 1
        #expect(!model.isPreviewCurrent)
        await model.loadPreview()
        #expect(model.isPreviewCurrent && model.startCount == 1)
    }

    /// A query Claude wrote was checked with the accounts of that moment, also when they changed while it wrote.
    @Test func aWrittenQueryIsCheckedOnlyWithTheAccountsItWasCheckedWith() async {
        var changes = 0, during: () -> Void = {}
        let model = SignalModel(projects: [], context: context, connections: changes, save: { _ in })
        model.writeQuery = { _, _ in during(); return .written("labels = done") }
        model.done = SignalTrigger(source: .jira, description: "it is done", query: "")
        await model.write(start: false)
        #expect(model.writing(start: false).written)
        changes += 1
        #expect(!model.writing(start: false).written)
        during = { changes += 1 }
        await model.write(start: false)
        #expect(model.done.query == "labels = done" && !model.writing(start: false).written)
    }

    /// Typed under a choice switched away from: still there on switching back, so closing asks.
    @Test func textBehindTheOtherChoiceCountsAsEdited() throws {
        var world = SignalWorld(); let id = world.projectSignal()
        let model = SignalModel(signal: try #require(world.state.signal(id: id)), projects: world.state.projects, context: context, save: { _ in })
        model.startKind = .schedule
        model.startKind = .item
        #expect(!model.isEdited)
        model.startKind = .schedule
        model.start.query = "0 9 * * 1"
        model.startKind = .item
        #expect(model.isEdited)
    }

    /// A project signal's prompt names the skills of the one agent that runs it.
    @Test func aProjectSignalsSkillsAreItsAgents() {
        let project = SignalModel(kind: .project, projects: [], context: context, save: { _ in })
        #expect(project.promptAgent == .claude)
        #expect(SignalModel(projects: [], context: context, save: { _ in }).promptAgent == nil)
        var asked: [AgentKind] = []
        _ = OperatorSkills.listed(of: [.codex], at: [nil]) { agent, _ in asked.append(agent); return [] }
        #expect(asked == [.codex])
    }

    @Test func aScheduleWhoseProjectWentAsksForAnother() throws {
        var world = SignalWorld(); let id = world.scheduled()
        let signal = try #require(world.state.signal(id: id))
        var projects = world.state.projects
        let model = SignalModel(signal: signal, projects: projects, context: context, save: { _ in })
        #expect(model.canAdvance(step: SignalModel.doneStep) && !model.scheduleProjectIsGone)
        let other = Project.make(name: "other", path: "/other", addedAt: world.now)
        projects = [other]
        #expect(model.scheduleProjectIsGone)
        #expect(model.canAdvance(step: SignalModel.nameStep) && !model.canAdvance(step: SignalModel.startStep)
                && !model.canAdvance(step: SignalModel.doneStep))
        model.start.project = other.id
        #expect(model.canAdvance(step: SignalModel.doneStep))
    }

    /// Closing asks only once something was typed or picked: not for what an agent's catalogue fills in.
    @Test func onlyWhatThePersonChangedCountsAsEdited() {
        let model = SignalModel(projects: [], context: context, save: { _ in })
        #expect(!model.isEdited)
        _ = model.agentRows
        #expect(!model.isEdited)
        model.prompt = "Plan it."
        #expect(model.isEdited)
        model.prompt = ""
        #expect(!model.isEdited)
        model.start.source = .gitLab
        #expect(model.isEdited)
    }
}
