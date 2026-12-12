import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The daemon bounds helper tabs (`helper.openTab`) by the active checkouts of the caller's project.
/// It holds them in memory, so the app names them on every attach and whenever they change.
@MainActor @Suite(.serialized) struct TaskWorktreesSyncTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let project = Project.make(name: "repo", path: "/repo", addedAt: Date())

    private func controller() throws -> AppController {
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        controller.workspace.mutate { $0.items = [.project(project)] }
        return controller
    }

    private func sent(_ daemon: RecordingDaemon) -> [[String: String]] {
        daemon.requests("tasks.setWorktrees").map { $0.params["worktrees"] as? [String: String] ?? [:] }
    }

    @Test func theAppNamesEachTaskWorktreeOnAttachAndOnEveryChange() async throws {
        let controller = try controller()
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        let first = TaskItem.make(project: project.id, worktreePath: "/repo/.worktrees/first")
        // An Operator's planned task has no checkout yet: nothing bounds a helper there.
        let planned = TaskItem.make(project: project.id, branch: "feat/planned")
        controller.workspace.mutate { $0.tasks = [first, planned] }

        let daemon = RecordingDaemon()
        controller.helper.setDaemonClient(daemon)
        try await daemon.received("tasks.setWorktrees")
        #expect(sent(daemon) == [[first.id.uuidString: "/repo/.worktrees/first"]])

        // A change elsewhere in the workspace sends nothing: the map is the same.
        controller.workspace.mutate { $0.tasks[0].title = "Renamed" }
        let second = TaskItem.make(project: project.id, branch: "feat/second", worktreePath: "/repo/.worktrees/second")
        controller.workspace.mutate { $0.tasks.append(second) }
        try await daemon.received("tasks.setWorktrees", count: 2)
        controller.workspace.mutate { $0.tasks.removeAll { $0.id == first.id } }
        try await daemon.received("tasks.setWorktrees", count: 3)
        #expect(sent(daemon) == [
            [first.id.uuidString: "/repo/.worktrees/first"],
            [first.id.uuidString: "/repo/.worktrees/first", second.id.uuidString: "/repo/.worktrees/second"],
            [second.id.uuidString: "/repo/.worktrees/second"],
        ])
    }

    @Test func aProjectChangeAloneUpdatesReviewAccess() async throws {
        let controller = try controller()
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        let first = TaskItem.make(project: project.id, worktreePath: "/repo/.worktrees/first")
        let second = TaskItem.make(project: project.id, worktreePath: "/repo/.worktrees/second")
        let planned = TaskItem.make(project: project.id, branch: "feat/planned")
        controller.workspace.mutate { $0.tasks = [first, second, planned] }
        let daemon = RecordingDaemon()
        controller.helper.setDaemonClient(daemon)
        try await daemon.received("tasks.setWorktrees")
        let other = UUID()
        controller.workspace.mutate { $0.tasks[1].projectId = other }
        try await daemon.received("tasks.setWorktrees", count: 2)
        let projects = daemon.requests("tasks.setWorktrees").compactMap { $0.params["projectIds"] as? [String: String] }
        #expect(projects == [
            [first.id.uuidString: project.id.uuidString, second.id.uuidString: project.id.uuidString],
            [first.id.uuidString: project.id.uuidString, second.id.uuidString: other.uuidString],
        ])
    }

    /// A restarted daemon has none of them: the next attach sends the map again, unchanged as it is.
    @Test func aReconnectSendsTheUnchangedMapAgain() async throws {
        let controller = try controller()
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        let task = TaskItem.make(project: project.id, worktreePath: "/repo/.worktrees/work")
        controller.workspace.mutate { $0.tasks = [task] }

        let before = RecordingDaemon(), after = RecordingDaemon()
        controller.helper.setDaemonClient(before)
        try await before.received("tasks.setWorktrees")
        controller.helper.setDaemonClient(nil)
        controller.helper.setDaemonClient(after)
        try await after.received("tasks.setWorktrees")
        #expect(sent(after) == [[task.id.uuidString: "/repo/.worktrees/work"]])
    }

    /// A refused send is not remembered as sent, so the next one goes even with nothing changed.
    @Test func aRefusedMapIsSentAgain() async throws {
        let daemon = RecordingDaemon(failing: ["tasks.setWorktrees": "temporary_failure"])
        let link = HelperLink(bundledResourcesURL: nil, preferences: .scratch(),
                              notices: Notices(toastLifetime: .seconds(10), isStale: { _ in false }))
        link.setDaemonClient(daemon)
        let map = TaskWorktrees(tasks: [.make(project: project.id, worktreePath: "/repo/.worktrees/t")])

        await link.sendWorktrees(map)?.value
        await link.sendWorktrees(map)?.value
        #expect(daemon.requests("tasks.setWorktrees").count == 2)
    }
}
