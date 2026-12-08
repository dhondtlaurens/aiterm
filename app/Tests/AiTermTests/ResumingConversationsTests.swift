import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// A chosen row's window, opened again, resumes the conversations its tabs last showed, in their order: the first in the
/// window's own tab, each other in a tab of its own; the task's agent on the model it was launched with.
@MainActor @Suite(.blocking) struct ResumingConversationsControllerTests {
    @Test func reopeningResumesEachConversationInItsTabsOrder() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        let task = try await fixture.addTask(windowId: nil)   // a Codex task on "model"
        fixture.controller.workspace.mutate {
            $0.tasks[0].conversations = [TaskConversation(agent: .codex, id: "thread-1"), TaskConversation(agent: .claude, id: "conv-2")]
        }

        fixture.controller.helper.handle(.snapshot(ControllerSnapshots.empty))
        await fixture.controller.choose(.task(task.id))?.value

        let window = try #require(server.requests("window.createTask").first)
        #expect(window.params["agentCommand"] as? String == "codex resume thread-1 --dangerously-bypass-approvals-and-sandbox -m model")
        let tabs = server.requests("tab.create")
        #expect(tabs.map { $0.params["agentCommand"] as? String } == ["claude --resume conv-2"])
        #expect(tabs.map { $0.params["windowId"] as? String } == ["reopened"])
        #expect(tabs.map { $0.params["cwd"] as? String } == [task.worktreePath])
        #expect(fixture.controller.state.task(id: task.id)?.windowId == "reopened")
    }

    /// Each conversation after the first gets a tab of its own, opened in the order they were.
    @Test func reopeningThreeConversationsOpensTwoTabsInOrder() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        let task = try await fixture.addTask(windowId: nil)
        fixture.controller.workspace.mutate {
            $0.tasks[0].conversations = [TaskConversation(agent: .codex, id: "thread-1"), TaskConversation(agent: .claude, id: "conv-2"),
                                         TaskConversation(agent: .pi, id: "p-3")]
        }

        fixture.controller.helper.handle(.snapshot(ControllerSnapshots.empty))
        await fixture.controller.choose(.task(task.id))?.value

        #expect(server.requests("tab.create").map { $0.params["agentCommand"] as? String } == ["claude --resume conv-2", "pi --session p-3"])
        #expect(server.requests("tab.create").map { $0.params["windowId"] as? String } == ["reopened", "reopened"])
    }

    /// With no conversation known it is a plain shell in the worktree.
    @Test func aTaskWithNoConversationReopensAPlainShell() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        let task = try await fixture.addTask(windowId: nil)

        fixture.controller.helper.handle(.snapshot(ControllerSnapshots.empty))
        await fixture.controller.choose(.task(task.id))?.value

        #expect(server.requests("window.createTask").first?.params["agentCommand"] == nil)
        #expect(server.requests("tab.create").isEmpty)
        #expect(fixture.controller.state.task(id: task.id)?.windowId == "reopened")
    }

    /// The window is the row's once it opened; a conversation whose tab would not open says so, and the
    /// rest wait for the person rather than be tried into a window that is failing.
    @Test func aConversationWhoseTabWouldNotOpenSaysSo() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon(failing: ["tab.create": "temporary_failure"])
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        let task = try await fixture.addTask(windowId: nil)
        fixture.controller.workspace.mutate {
            $0.tasks[0].conversations = [TaskConversation(agent: .codex, id: "thread-1"), TaskConversation(agent: .claude, id: "conv-2"),
                                         TaskConversation(agent: .pi, id: "p-3")]
        }

        fixture.controller.helper.handle(.snapshot(ControllerSnapshots.empty))
        await fixture.controller.choose(.task(task.id))?.value

        #expect(fixture.controller.state.task(id: task.id)?.windowId == "reopened")
        #expect(server.requests("tab.create").count == 1)
        #expect(fixture.controller.issue?.title == "Reopened the window, but not every conversation.")
        #expect(fixture.controller.issue?.subject == task.id)
    }

    /// A conversation's tab that opened but whose command was never typed is a plain shell: said as a tab that would
    /// not open is, and the rest wait for the person.
    @Test func aConversationWhoseCommandWasNotTypedSaysSo() async throws {
        let fixture = try await RaceFixture()
        let server = RecordingDaemon()
        server.commandErrors["tab.create"] = "The session ended before the command was typed."
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.helper.setDaemonClient(server)
        let task = try await fixture.addTask(windowId: nil)
        fixture.controller.workspace.mutate {
            $0.tasks[0].conversations = [TaskConversation(agent: .codex, id: "thread-1"), TaskConversation(agent: .claude, id: "conv-2"),
                                         TaskConversation(agent: .pi, id: "p-3")]
        }

        fixture.controller.helper.handle(.snapshot(ControllerSnapshots.empty))
        await fixture.controller.choose(.task(task.id))?.value

        #expect(fixture.controller.state.task(id: task.id)?.windowId == "reopened")
        #expect(server.requests("tab.create").count == 1)
        #expect(fixture.controller.issue == OperationIssue(title: "Reopened the window, but not every conversation.",
                                                           reason: "The session ended before the command was typed.", subject: task.id))
    }

    /// Never a resume command for an empty id, or one the CLI would read as a flag, whatever a workspace holds.
    @Test func noResumeCommandIsBuiltForAnEmptyIdOrOneThatReadsAsAFlag() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        var task = try await fixture.addTask(windowId: nil)
        task.conversations = [TaskConversation(agent: .codex, id: ""), TaskConversation(agent: .claude, id: "--dangerously-skip-permissions"),
                              TaskConversation(agent: .claude, id: "conv-2")]

        #expect(task.resumeCommands == ["claude --resume conv-2"])
    }

    @Test func reopeningInjectsPerSessionBundlesOffMainActorWhileResumeCommandsStaysPure() async throws {
        let bundles = SessionBundleProvider(prepare: { agent, _ in
            switch agent {
            case .codex:
                return SessionBundle(environment: ["AITERM_SESSION_BUNDLE": "1"],
                                     wrapperScript: "/sessions/codex-launch.sh")
            case .claude:
                return SessionBundle(arguments: ["--plugin-dir", "/sessions/claude-plugin"],
                                     environment: ["AITERM_SESSION_BUNDLE": "1"])
            default:
                return nil
            }
        })
        let scratch = ScratchFolder.path("aiterm-resume-sb-", suffix: ".json")
        let repo = try ScratchFolder.make("aiterm-resume-repo-")
        let wt = repo.appendingPathComponent("wt")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: scratch)
            try? FileManager.default.removeItem(at: repo)
        }
        let controller = AppController(store: StateStore(url: scratch), preferences: InterfacePreferences(defaults: ScratchDefaults.make()),
                                       sessionBundles: bundles)
        defer { controller.shutdown() }
        let server = RecordingDaemon()
        controller.helper.setDaemonClient(server)
        let project = Project.make(name: "P", path: repo.path)
        var task = TaskItem.make(project: project.id, title: "T", branch: "feat/t", worktreePath: wt.path, agent: .codex, model: "gpt-5.6")
        task.conversations = [TaskConversation(agent: .codex, id: "thread-1"), TaskConversation(agent: .claude, id: "conv-2")]
        controller.workspace.mutate {
            $0.items = [.project(project)]
            $0.tasks = [task]
        }

        // `TaskItem.resumeCommands` stays pure (no bundle prefix).
        #expect(task.resumeCommands == [
            "codex resume thread-1 --dangerously-bypass-approvals-and-sandbox -m gpt-5.6",
            "claude --resume conv-2",
        ])

        controller.helper.handle(.snapshot(ControllerSnapshots.empty))
        await controller.choose(.task(task.id))?.value

        #expect(server.requests("window.createTask").first?.params["agentCommand"] as? String
                == ". '/sessions/codex-launch.sh' resume thread-1 --dangerously-bypass-approvals-and-sandbox -m gpt-5.6")
        #expect(server.requests("tab.create").map { $0.params["agentCommand"] as? String }
                == ["AITERM_SESSION_BUNDLE=1 claude --plugin-dir /sessions/claude-plugin --resume conv-2"])
    }
}
