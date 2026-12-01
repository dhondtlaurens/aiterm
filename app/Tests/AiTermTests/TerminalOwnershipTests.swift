import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor @Suite(.blocking) struct TerminalOwnershipTests {
    @Test(arguments: [false, true])
    func aHelperOwnershipRefusalPreservesEveryWindowAndTheCheckout(archiving: Bool) async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let server = RecordingDaemon(failing: ["window.close": .notOwned])
        let controller = fixture.controller
        controller.helper.setDaemonClient(server)
        let task = try await fixture.addTask(windowId: "alive")
        // The helper's inherited session view can make the unrelated plain tab look owned.
        // Only its raw ownership check can discover the unsafe second window.
        controller.live.sessions = [
            .make("own", window: "alive", task: task.id, cwd: task.worktreePath),
            .make("moved", window: "other", task: task.id, cwd: task.worktreePath),
            .make("inherited", window: "other", task: task.id, cwd: "/synthetic"),
        ]
        if archiving { try await controller.teardown.archive(task, consent: .ask) }
        else { try await controller.teardown.remove(task, consent: .ask) }
        #expect(server.requests("window.close").count == 1)
        let request = try #require(server.requests("window.close").first)
        #expect(request.params["windowIds"] as? [String] == ["alive", "other"])
        #expect((request.params["owner"] as? [String: String]) == ["taskId": task.id.uuidString])
        #expect(controller.state.task(id: task.id)?.windowId == "alive")
        #expect(controller.state.archive.isEmpty)
        #expect(FileManager.default.fileExists(atPath: task.worktreePath))
        #expect(controller.issue?.reason?.contains("other work") == true)
    }

    @Test(arguments: [false, true])
    func aVisibleUnownedTabBlocksTeardownEvenInTheRowsOwnWindow(archiving: Bool) async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Remove"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon()
        controller.helper.setDaemonClient(server)
        let task = try await fixture.addTask(windowId: "alive")
        controller.live.sessions = [.make("own", window: "alive", task: task.id), .make("plain", window: "alive")]
        if archiving { try await controller.teardown.archive(task, consent: .ask) }
        else { try await controller.teardown.remove(task, consent: .ask) }
        #expect(server.requests("window.close").isEmpty)
        #expect(controller.state.task(id: task.id)?.windowId == "alive")
        #expect(FileManager.default.fileExists(atPath: task.worktreePath))
    }

    @Test func aTerminalOwnershipRefusalRetainsItsRowAndReportsRecovery() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let server = RecordingDaemon(failing: ["window.close": .notOwned])
        controller.helper.setDaemonClient(server)
        let terminal = TerminalItem(id: UUID(), projectId: fixture.project.id, name: "Shell", windowId: "terminal", createdAt: Date())
        controller.workspace.mutate { $0.terminals = [terminal] }
        await controller.terminals.close(terminal: terminal)?.value
        #expect(controller.state.terminals == [terminal])
        #expect(controller.issue?.reason?.contains("other work") == true)
        let request = try #require(server.requests("window.close").first)
        #expect(request.params["owner"] as? [String: String] == ["projectId": fixture.project.id.uuidString,
                                                               "terminalId": terminal.id.uuidString])
    }
}
