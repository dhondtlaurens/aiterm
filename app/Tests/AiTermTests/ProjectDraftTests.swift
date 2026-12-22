import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// Add and Edit Project as drafts: where their rows stand, one Edit draft for a project, and what removing a project says
/// of the forms left open in it.
@MainActor @Suite(.blocking) struct ProjectDraftTests {
    private func form(_ controller: AppController) throws -> ProjectSheetModel {
        guard case .project(let model)? = controller.panes.drafts.last?.form else { throw ActionUnavailable("No project draft opened.") }
        return model
    }

    @Test func aProjectHasOneEditDraftUnderIt() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, project = fixture.project
        controller.panes.edit(project: project)
        let model = try form(controller)
        #expect(controller.rows.sections.first?.drafts.map(\.form) == ["Edit project"])
        #expect(!model.isEdited && model.stepLine.isEmpty && model.typedName == nil)
        model.addConnection()
        #expect(model.isEdited)
        controller.focus.select(.project(project.id))
        controller.panes.edit(project: project)
        #expect(controller.panes.drafts.count == 1 && controller.focus.selection == .draft(model.id))
        #expect(model.connections.count == 1, "as it was left")

        controller.workspace.mutate { $0.items = [] }
        #expect(controller.panes.drafts.isEmpty)
    }

    /// Its row stands after the last project, where the project will land, and the arrows reach it, also with no
    /// project yet.
    @Test func aProjectBeingAddedStandsAfterTheLastOne() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, rows = controller.rows
        controller.workspace.mutate { $0.items = [] }
        await controller.projects.addProject(path: fixture.repo.path)
        let model = try form(controller)
        #expect(rows.newProjectDrafts.map(\.id) == [model.id])
        #expect(rows.isDrawn(.draft(model.id)) && controller.focus.selection == .draft(model.id))
        #expect(model.typedName == "repo" && model.stepLine.hasSuffix("/repo") && !model.isEdited)
        #expect(controller.targetProject == nil, "it is not a project yet")
        #expect(await model.save())
        controller.panes.close(model.id)
        #expect(rows.newProjectDrafts.isEmpty && rows.sections.map(\.project.name) == ["repo"])
    }

    /// The folder is read while the person goes on: its draft waits in the sidebar.
    @Test func aFolderReadLateTakesNothing() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, folder = fixture.root.appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let adding = Task { await controller.projects.addProject(path: folder.path) }
        #expect(await eventually { !controller.panes.preparing.isEmpty })
        controller.focus.browse(.project(fixture.project.id))
        await adding.value
        #expect(controller.panes.drafts.count == 1 && controller.focus.selection == .project(fixture.project.id))
    }

    @Test func removingAProjectNamesItsOpenDrafts() async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let task = try await fixture.openDraft()
        task.draft.setTitle("Fix login")
        controller.panes.edit(project: fixture.project)
        await controller.projects.confirmRemove(project: fixture.project)
        #expect(fixture.prompter.asked.first?.detail.hasSuffix(" Its open drafts “Fix login” and “Edit project” are discarded.") == true)
        #expect(controller.panes.drafts.isEmpty)
    }
}
