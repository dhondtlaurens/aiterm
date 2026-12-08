import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// A review of a branch that is already a task's opens in that task: a tab in its window running
/// the reviewer, and nothing on disk. Git would refuse a second worktree on the branch anyway, and
/// with nothing created there is nothing a later removal could take from the task.
@MainActor @Suite(.blocking) struct ReviewInTaskControllerTests {
    @Test func aReviewOfATasksBranchOpensAsATabInItsWindow() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)

        try await fixture.controller.launcher.createReview(draft: fixture.draft, project: fixture.project)

        let tab = try #require(server.requests.first { $0.method == "tab.create" })
        #expect(tab.params["windowId"] as? String == "alive")
        #expect(tab.params["cwd"] as? String == fixture.task.worktreePath, "in the task's worktree, whatever the active tab is doing")
        #expect((tab.params["agentCommand"] as? String)?.hasSuffix("'/code-review'") == true)
        #expect(server.requests.contains { $0.method == "window.activate" && $0.params["windowId"] as? String == "alive" })
        #expect(!server.requests.contains { $0.method == "window.createTask" })

        // No second row, no worktree: the review is the tab.
        #expect(fixture.controller.state.tasks.map(\.id) == [fixture.task.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.repo.path + "/.worktrees") == ["work"])
        #expect(fixture.controller.focus.selectedTaskId == fixture.task.id)
        // The task now has a merge request, so its row shows the badge.
        let saved = try #require(try fixture.controller.savedWorkspace().tasks.first)
        #expect(saved.mr == MergeRequestRef(iid: 7, title: "Work", url: "https://gitlab/x/-/merge_requests/7"))
        #expect(saved.kind == .task && saved.branch == "feat/work" && saved.worktreePath == fixture.task.worktreePath)
        #expect(fixture.controller.state.lastAgentByProject[fixture.project.id] == .claude)
    }

    /// A review picked with a ticket gives it to a task that has none, and the reviewer reads it.
    @Test func aReviewWithATicketInATaskGivesTheTaskItsTicket() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        var draft = fixture.draft
        draft.apply(ticket: JiraTicket(key: "#53", summary: "Constraints file", description: "Use frozen constraints", issueType: nil, status: nil,
                                       url: "https://gitlab/x/-/issues/53", source: .gitLab(project: "x")))

        try await fixture.controller.launcher.createReview(draft: draft, project: fixture.project)

        let tab = try #require(server.requests.first { $0.method == "tab.create" })
        #expect((tab.params["agentCommand"] as? String)?.contains("Use frozen constraints") == true)
        let saved = try #require(try fixture.controller.savedWorkspace().tasks.first)
        #expect(saved.jira == JiraRef(key: "#53", summary: "Constraints file", url: "https://gitlab/x/-/issues/53",
                                      source: .gitLab(project: "x")))
    }

    /// A task whose window is closed gets it back, with the reviewer as its first tab.
    @Test func aReviewOfATaskWithoutAWindowReopensItWithTheReviewer() async throws {
        let fixture = try await TaskFixture(windowOpen: false, provider: .gitlab)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)

        try await fixture.controller.launcher.createReview(draft: fixture.draft, project: fixture.project)

        let window = try #require(server.requests.first { $0.method == "window.createTask" })
        #expect(window.params["taskId"] as? String == fixture.task.id.uuidString)
        #expect(window.params["cwd"] as? String == fixture.task.worktreePath)
        #expect((window.params["agentCommand"] as? String)?.hasSuffix("'/code-review'") == true)
        #expect(!server.requests.contains { $0.method == "tab.create" })
        #expect(fixture.controller.state.tasks.map(\.windowId) == ["reopened"])
    }

    /// The saved window id can outlive the window by a poll. iTerm2's "no such window" means it
    /// is gone, so the task gets a new one rather than the sheet an error.
    @Test func aReviewWhoseWindowJustClosedReopensIt() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon(failing: ["tab.create": .notFound])
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)

        try await fixture.controller.launcher.createReview(draft: fixture.draft, project: fixture.project)

        #expect(server.requests.map(\.method) == ["tab.create", "window.createTask"])
        #expect(fixture.controller.state.tasks.map(\.windowId) == ["reopened"])
    }

    @Test(arguments: [true, false]) func failedInteractiveDeliveryIsShown(open: Bool) async throws {
        let fixture = try await TaskFixture(windowOpen: open)
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let server = RecordingDaemon()
        let method = open ? "tab.create" : "window.createTask"
        server.commandErrors[method] = "Session closed before command delivery."
        fixture.controller.helper.setDaemonClient(server)
        let failure = await #expect(throws: ActionUnavailable.self) {
            try await fixture.controller.launcher.createReview(draft: fixture.draft, project: fixture.project)
        }
        #expect(failure?.message == (open ? "Opened a tab" : "Opened the window")
                 + ", but its agent didn’t start: Session closed before command delivery.")
        let command = try #require(server.requests.first { $0.method == method }?.params["agentCommand"] as? String)
        #expect(command.hasPrefix("claude --model sonnet "))
    }

    /// The task was created on `feat/work`, then its worktree moved to another branch. A review of
    /// `feat/work` must not open in that worktree — the reviewer would be looking at the other
    /// branch — and the worktree is not switched back under the task: the review gets its own.
    @Test func aReviewOfTheBranchADriftedTaskLeftGetsAWorktreeOfItsOwn() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        try fixture.git.run(["switch", "-q", "-c", "feat/other"], in: fixture.task.worktreePath)

        try await fixture.controller.launcher.createReview(draft: fixture.draft, project: fixture.project)

        #expect(!server.requests.contains { $0.method == "tab.create" })
        let window = try #require(server.requests.first { $0.method == "window.createTask" })
        let review = try #require(fixture.controller.state.tasks.first { $0.kind == .review })
        #expect(review.branch == "feat/work" && review.worktreePath != fixture.task.worktreePath)
        #expect(window.params["cwd"] as? String == review.worktreePath)
        #expect(try fixture.git.run(["branch", "--show-current"], in: fixture.task.worktreePath) == "feat/other",
                "the task's worktree stays on the branch it moved to")
    }

    /// The other direction: the branch the task's worktree moved to is that task's to review in.
    @Test func aReviewOfTheBranchADriftedTaskMovedToOpensInThatTask() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        try fixture.git.run(["switch", "-q", "-c", "feat/other"], in: fixture.task.worktreePath)
        var draft = fixture.draft
        draft.setBranch("feat/other")

        try await fixture.controller.launcher.createReview(draft: draft, project: fixture.project)

        let tab = try #require(server.requests.first { $0.method == "tab.create" })
        #expect(tab.params["cwd"] as? String == fixture.task.worktreePath)
        #expect(!server.requests.contains { $0.method == "window.createTask" })
        #expect(fixture.controller.state.tasks.map(\.id) == [fixture.task.id])
    }

    /// Nothing has been created when this fails, so it is the sheet's error and the draft survives
    /// for a retry — unlike a new worktree, whose recovery the workspace owns.
    @Test func aReviewInATaskWhileDisconnectedFailsWithoutTouchingTheTask() async throws {
        let fixture = try await TaskFixture(windowOpen: true, provider: .gitlab)
        defer { fixture.cleanUp() }
        await #expect(throws: ActionUnavailable.self) {
            try await fixture.controller.launcher.createReview(draft: fixture.draft, project: fixture.project)
        }
        #expect(fixture.controller.state.tasks == [fixture.task])
        #expect(try fixture.controller.savedWorkspace().tasks == [fixture.task])
    }

    @Test(arguments: [false, true]) func newCheckoutExplainsInteractiveRecovery(commandBuildFails: Bool) async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        if commandBuildFails {
            // A tracked file blocks the prompt directory in the new checkout.
            try Data("not a directory".utf8).write(to: fixture.repo.appendingPathComponent(".aiterm"))
            try fixture.git.run(["add", ".aiterm"], in: fixture.repo.path)
            try fixture.git.run(["commit", "-qm", "block prompt directory"], in: fixture.repo.path)
        }
        try fixture.git.run(["branch", "topic"], in: fixture.repo.path)
        var draft = ReviewDraft(mr: nil, agent: .claude, model: "sonnet", reasoning: "high")
        draft.setBranch("topic"); draft.setTitle("Review topic")
        draft.promptText = "Start now\twith this prompt"
        try await fixture.controller.launcher.createReview(draft: draft, project: fixture.project)
        let review = try #require(fixture.controller.state.tasks.first)
        #expect(review.kind == .review)
        #expect(FileManager.default.fileExists(atPath: review.worktreePath))
        let title = try #require(fixture.controller.issue?.title)
        #expect(title == (commandBuildFails
            ? "Review created, but the agent couldn’t start. Start it manually in its window."
            : "Review created. Choose it to open its window once AiTerm reconnects, then start the agent there."))
    }

    @Test func aReviewInAnExistingTaskCarriesItsPerSessionBundle() async throws {
        let scratch = ScratchFolder.path("aiterm-review-sb-", suffix: ".json")
        let repo = try GitFixture.withOrigin(branch: "feat/seed")
        let git = GitRunner.hermetic()
        let wt = try Repository(repo.path, git: git).addTaskWorktree(slug: "work", branch: "feat/work", base: "main")
        defer {
            try? FileManager.default.removeItem(at: scratch)
            try? FileManager.default.removeItem(atPath: repo.path)
        }
        let bundles = SessionBundleProvider(prepare: { _, _ in
            SessionBundle(arguments: ["--plugin-dir", "/sessions/claude-plugin", "--settings", "/sessions/claude-settings.json"],
                          environment: ["AITERM_SESSION_BUNDLE": "1"])
        })
        let controller = AppController(store: StateStore(url: scratch), preferences: InterfacePreferences(defaults: ScratchDefaults.make()),
                                       sessionBundles: bundles)
        defer { controller.shutdown() }
        try controller.workspace.load()
        let server = RecordingDaemon()
        controller.helper.setDaemonClient(server)
        let project = Project.make(name: "P", path: repo.path)
        var task = TaskItem.make(project: project.id, title: "Work", branch: "feat/work", worktreePath: wt)
        task.windowId = "alive"
        controller.workspace.mutate { $0.items = [.project(project)]; $0.tasks = [task] }
        var draft = ReviewDraft(mr: nil, agent: .claude, model: "sonnet", reasoning: nil)
        draft.apply(mr: MergeRequest(iid: 7, title: "Work", sourceBranch: "feat/work", targetBranch: "main",
                                     author: "me", state: "opened", draft: false, url: "https://gitlab/x/-/merge_requests/7"))
        draft.promptText = "/code-review"

        try await controller.launcher.createReview(draft: draft, project: project)

        let tab = try #require(server.requests("tab.create").first)
        let cmd = try #require(tab.params["agentCommand"] as? String)
        #expect(cmd.hasPrefix("AITERM_SESSION_BUNDLE=1 claude --plugin-dir /sessions/claude-plugin --settings /sessions/claude-settings.json "))
        #expect(cmd.hasSuffix("'/code-review'"))
    }
}

private extension TaskFixture {
    var draft: ReviewDraft {
        var draft = ReviewDraft(mr: nil, agent: .claude, model: "sonnet", reasoning: nil)
        draft.apply(mr: MergeRequest(iid: 7, title: "Work", sourceBranch: "feat/work", targetBranch: "main",
                                     author: "me", state: "opened", draft: false, url: "https://gitlab/x/-/merge_requests/7"))
        draft.promptText = "/code-review"
        return draft
    }
}
