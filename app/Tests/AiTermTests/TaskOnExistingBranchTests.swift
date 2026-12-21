import Foundation
import Testing
import Synchronization
import SwiftUI
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// New Task's Existing branch: a branch a task already has checked out opens as a tab in that task,
/// as a review of it does; any other existing branch gets a task row and worktree of its own.
@MainActor @Suite(.blocking) struct TaskOnExistingBranchTests {
    @Test func aNewTaskOnATasksBranchOpensAsATabInItsWindow() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        var draft = Self.draft(branch: "feat/work")
        draft.apply(ticket: JiraTicket(key: "#53", summary: "Constraints file", description: "Use frozen constraints", issueType: nil,
                                       status: nil, url: "https://gitlab/x/-/issues/53", source: .gitLab(project: "x")))

        try await fixture.controller.launcher.createTask(draft: draft, project: fixture.project)

        let tab = try #require(server.requests.first { $0.method == "tab.create" })
        #expect(tab.params["windowId"] as? String == "alive")
        #expect(tab.params["cwd"] as? String == fixture.task.worktreePath)
        let command = try #require(tab.params["agentCommand"] as? String)
        #expect(command.contains("Pick up the retry") && command.contains("Use frozen constraints"))
        #expect(!server.requests.contains { $0.method == "window.createTask" })
        // No second row and no worktree: the task is the tab.
        #expect(fixture.controller.state.tasks.map(\.id) == [fixture.task.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.repo.path + "/.worktrees") == ["work"])
        let saved = try #require(try fixture.controller.savedWorkspace().tasks.first)
        #expect(saved.title == fixture.task.title, "the task keeps its name")
        #expect(saved.jira?.key == "#53", "a row without a ticket takes the one picked")
    }

    /// From a draft, the person went on to the task that has the branch while its tab opened: they are working in it,
    /// so the new tab is not switched to under them.
    @Test func aDraftsTabInATaskChosenMeanwhileIsNotSwitchedTo() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon(holding: "tab.create")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)

        let create = Task { try await controller.launcher.createTask(draft: Self.draft(branch: "feat/work"), project: fixture.project, form: UUID()) }
        try await server.received("tab.create")
        controller.focus.browse(.task(fixture.task.id))
        server.release()
        try await create.value

        #expect(controller.focus.selection == .task(fixture.task.id))
        #expect(server.requests("session.activate").isEmpty, "the new tab is not switched to")
    }

    /// The same with the owner's window closed: this create reopens it behind, and choosing the owner meanwhile opened
    /// nothing, so the reopened window is raised for it.
    @Test func anOwnerChosenWhileADraftReopensItsWindowIsRaised() async throws {
        let fixture = try await TaskFixture(windowOpen: false, provider: .gitlab)
        let server = RecordingDaemon(holding: "window.createTask")
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)

        let create = Task { try await controller.launcher.createTask(draft: Self.draft(branch: "feat/work"), project: fixture.project, form: UUID()) }
        try await server.received("window.createTask")
        controller.focus.browse(.task(fixture.task.id))
        server.release()
        try await create.value

        try await server.received("window.activate")
        let reopened = try #require(controller.state.task(id: fixture.task.id)?.windowId)
        #expect(server.requests("window.activate").first?.params["windowId"] as? String == reopened)
    }

    @Test func aNewTaskOnABranchNoTaskHasGetsARowAndWorktreeOnIt() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        try fixture.git.run(["branch", "fix/topic"], in: fixture.repo.path)

        try await fixture.controller.launcher.createTask(draft: Self.draft(branch: "fix/topic"), project: fixture.project)

        let task = try #require(fixture.controller.state.tasks.first { $0.id != fixture.task.id })
        #expect(task.kind == .task && task.branch == "fix/topic" && task.title == "Topic")
        #expect(task.worktreePath == fixture.repo.path + "/.worktrees/topic")
        #expect(try fixture.git.run(["branch", "--show-current"], in: task.worktreePath) == "fix/topic")
        #expect(!server.requests.contains { $0.method == "tab.create" })
    }

    private static func draft(branch: String) -> TaskDraft {
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil)
        draft.setTitle("Topic")
        draft.branchSource = .existing; draft.existingBranch = branch
        draft.promptText = "Pick up the retry"
        return draft
    }
}

/// The Prompt step's skills are the checkout the agent runs in: on a task's branch, that task's worktree.
@MainActor @Suite(.serialized, .blocking) struct TaskOnExistingBranchSkillTests {
    @Test func skillsAreReadFromTheOwningTasksWorktree() async throws {
        let home = try ScratchFolder.make(), cwds = Mutex<[String]>([])
        let project = Project.make(name: "Repo", path: home.path, addedAt: Date())
        let owner = TaskItem.make(project: project.id, title: "Session timeout", branch: "fix/session-timeout",
                                  worktreePath: home.appendingPathComponent("owner").path, model: "demo")
        var context = CreationContext.scratch(home: home, catalogue: { _ in
            [AgentModel(id: "demo", label: "Demo", detail: nil, efforts: [], defaultEffort: nil)]
        }, git: NoPickerGit())
        context.nativeSkills = NativeSkills { _, cwd, _ in
            cwds.withLock { $0.append(cwd?.path ?? "") }
            return #"{"type":"response","command":"get_commands","id":"aiterm-skills","success":true,"data":{"commands":[]}}"#
        }
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .pi, model: "demo", reasoning: nil)
        draft.branchSource = .existing; draft.existingBranch = owner.branch
        let model = TaskCreationModel(project: project, draft: draft, context: context, searchIssues: { _ in [] },
                                      owningTask: { branch, _ in branch == owner.branch ? owner : nil }, createTask: { _ in })
        let host = testHost(NewTaskSheet(model: model).seeded(step: TaskCreation.promptStep), size: CGSize(width: Sheet.width, height: Sheet.height))
        let window = testWindow(contentRect: host.frame, styleMask: [])
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try #require(await eventually { cwds.withLock { $0.contains(owner.worktreePath) } })
        #expect(!cwds.withLock { $0.contains(home.path) }, "never the project folder's")
    }
}
