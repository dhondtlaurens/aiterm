import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite @MainActor struct ProjectSheetModelTests {
    @Test func preparationAndLinkSelectionPersistOnlyWhenSaved() async {
        let prepared = ProjectPreparation(project: .make(path: "/projects/a"))
        let link = JiraProjectRef(id: "1", key: "PAY", name: "Payments", siteURL: URL(string: "https://jira.example")!)
        var saved: [JiraProjectRef] = []
        let model = ProjectSheetModel(preparation: prepared, editing: false, git: .hermetic(), canChange: { true },
                                      inspect: { _ in prepared }, chooseFolder: { nil }, loadProjects: { [link] },
                                      commit: { _, save in saved = save.linked })
        await model.loadProjects()
        #expect(!model.isEdited)
        model.jiraQuery = "pay"
        #expect(model.isEdited, "a search half typed is asked about before it is dropped")
        model.jiraQuery = ""
        model.linked = [link]
        #expect(saved.isEmpty && model.canSave)
        #expect(await model.save())
        #expect(saved == [link])
    }

    /// Jira disconnected beside the form: what the account had is not there to pick any more.
    @Test func aReadThatFailsLeavesNoProjectsToPick() async {
        let prepared = ProjectPreparation(project: .make(path: "/projects/a"))
        let link = JiraProjectRef(id: "1", key: "PAY", name: "Payments", siteURL: URL(string: "https://jira.example")!)
        var connected = true
        let model = ProjectSheetModel(preparation: prepared, editing: true, git: .hermetic(), canChange: { true },
                                      inspect: { _ in prepared }, chooseFolder: { nil },
                                      loadProjects: { if connected { [link] } else { throw ActionUnavailable("Connect Jira.") } }, commit: { _, _ in })
        await model.loadProjects()
        #expect(model.matches("") == [link])
        connected = false
        await model.loadProjects()
        #expect(model.matches("").isEmpty && model.loadingError == "Connect Jira.")
    }

    @Test func aChosenFolderReplacesThePreparationAndItsImportChoice() async {
        let first = ProjectPreparation(project: .make(path: "/projects/a"))
        let last = ProjectPreparation(project: .make(path: "/projects/b"),
                                      worktrees: [Worktree(path: "/projects/b/.worktrees/task", branch: "feat/task", lockReason: nil)], defaultBranch: "main")
        let entered = TestLatch(), release = TestLatch()
        var inspected: [String] = []
        let model = ProjectSheetModel(preparation: first, editing: false, git: .hermetic(), canChange: { true },
                                      inspect: { path in
                                          inspected.append(path); entered.signal(); await release.wait(); return last
                                      }, chooseFolder: { URL(fileURLWithPath: "/projects/b") }, loadProjects: { [] }, commit: { _, _ in })
        model.importWorktrees = false
        let choice = Task { await model.chooseFolder() }
        await entered.wait()
        #expect(model.preparing && !model.canSave)
        release.signal(); await choice.value
        #expect(inspected == ["/projects/b"])
        #expect(model.preparation.project.path == "/projects/b" && model.importWorktrees)
        #expect(!model.preparing && model.canSave)
    }

    @Test func aCancelledPanelChangesNothing() async {
        let prepared = ProjectPreparation(project: .make(path: "/projects/a"))
        let model = ProjectSheetModel(preparation: prepared, editing: false, git: .hermetic(), canChange: { true },
                                      inspect: { _ in Issue.record("A cancelled panel must not inspect"); return prepared },
                                      chooseFolder: { nil }, loadProjects: { [] }, commit: { _, _ in })
        model.importWorktrees = true
        await model.chooseFolder()
        #expect(model.preparation.project.path == prepared.project.path && model.importWorktrees)
        #expect(model.error == nil && !model.preparing && model.canSave)
    }

    @Test func aFailedChoiceKeepsThePreviousFolderAndStaysSaveableALockedWorkspaceCannotSave() async {
        let prepared = ProjectPreparation(project: .make(path: "/projects/a"))
        var savedPath: String?
        let model = ProjectSheetModel(preparation: prepared, editing: false, git: .hermetic(), canChange: { true },
                                      inspect: { _ in throw ActionUnavailable("Missing folder") },
                                      chooseFolder: { URL(fileURLWithPath: "/missing") }, loadProjects: { [] },
                                      commit: { preparation, _ in savedPath = preparation.project.path })
        await model.chooseFolder()
        #expect(model.error == "Missing folder" && model.canSave && !model.preparing)
        #expect(model.preparation.project.path == prepared.project.path)
        #expect(await model.save())
        #expect(savedPath == prepared.project.path)
        savedPath = nil
        let locked = ProjectSheetModel(preparation: prepared, editing: true, git: .hermetic(), canChange: { false }, inspect: { _ in prepared },
                                       chooseFolder: { nil }, loadProjects: { [] }, commit: { preparation, _ in savedPath = preparation.project.path })
        #expect(!(await locked.save()) && savedPath == nil)
    }

    @Test func aFailedSaveCanBeRetriedWithoutChangingTheFolder() async {
        let prepared = ProjectPreparation(project: .make(path: "/projects/a"))
        let failing = FixtureValue(true)
        let model = ProjectSheetModel(preparation: prepared, editing: false, git: .hermetic(), canChange: { true }, inspect: { _ in prepared },
                                      chooseFolder: { nil }, loadProjects: { [] }, commit: { _, _ in
                                          if failing.value { throw ActionUnavailable("Save failed") }
                                      })
        #expect(!(await model.save()))
        failing.value = false
        #expect(await model.save())
    }

    /// Save waits until every connection is named once, has a host, and a new password one has its password; only
    /// passwords typed in this form are handed on.
    @Test func connectionsAreCheckedBeforeSave() async {
        let saved = SSHConnection(id: UUID(), name: "prd", host: "search-prd", auth: .password)
        let prepared = ProjectPreparation(project: .make(path: "/projects/a", sshConnections: [saved]))
        var handed: ProjectSave?
        let model = ProjectSheetModel(preparation: prepared, editing: true, git: .hermetic(), canChange: { true },
                                      inspect: { _ in prepared }, chooseFolder: { nil }, loadProjects: { [] },
                                      loadHosts: { ["search-dev", "search-prd"] }, commit: { _, save in handed = save })
        await model.loadConnectionHosts()
        #expect(model.connectionIssue == nil)
        model.addConnection()
        #expect(model.connections[1].host == "search-dev" && model.connections[1].auth == .config)
        #expect(model.connectionIssue == "Name every SSH connection." && !model.canSave)
        model.connections[1].name = "PRD"
        #expect(model.connectionIssue == "Two SSH connections are called PRD.")
        model.connections[1].name = "dev"; model.connections[1].auth = .password
        #expect(model.connectionIssue == "Enter the password for dev.")
        model.connections[1].password = "s3cret"
        #expect(model.connectionIssue == nil && model.canSave)
        #expect(await model.save())
        #expect(handed?.connections.map(\.name) == ["prd", "dev"])
        #expect(handed?.passwords == [model.connections[1].id: "s3cret"])
    }

    /// A connection whose host left ~/.ssh/config still offers it; a config without hosts leaves a new row unsaveable.
    @Test func aHostTheConfigNoLongerHasStaysOffered() async {
        let gone = SSHConnection(id: UUID(), name: "old", host: "retired", auth: .config)
        let prepared = ProjectPreparation(project: .make(path: "/projects/a", sshConnections: [gone]))
        let model = ProjectSheetModel(preparation: prepared, editing: true, git: .hermetic(), canChange: { true },
                                      inspect: { _ in prepared }, chooseFolder: { nil }, loadProjects: { [] },
                                      loadHosts: { ["search-dev"] }, commit: { _, _ in })
        await model.loadConnectionHosts()
        #expect(model.hostChoices(for: model.connections[0]) == ["retired", "search-dev"])
        let empty = ProjectSheetModel(preparation: prepared, editing: true, git: .hermetic(), canChange: { true },
                                      inspect: { _ in prepared }, chooseFolder: { nil }, loadProjects: { [] }, commit: { _, _ in })
        empty.addConnection(); empty.connections[1].name = "new"
        #expect(empty.connectionIssue == "Choose a host for new. ~/.ssh/config names none.")
    }
}

extension AppController {
    /// The Add button of the prepared form, without presenting a real window in controller tests.
    func savePreparedProject(importWorktrees: Bool? = nil, sourceLocation: SourceLocation = #_sourceLocation) async {
        guard case .project(let model)? = panes.drafts.last?.form, !model.editing else {
            Issue.record("Add Project did not prepare its form", sourceLocation: sourceLocation); return
        }
        if let importWorktrees { model.importWorktrees = importWorktrees }
        let saved = await model.save()
        #expect(saved, "Project save failed: \(model.error ?? "no reason")", sourceLocation: sourceLocation)
        if saved { panes.close(model.id) }
    }
}
