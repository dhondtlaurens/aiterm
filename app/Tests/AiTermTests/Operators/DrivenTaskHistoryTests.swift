import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// What a task the Operator drives records, through the app's own wiring and over a relaunch.
@MainActor struct DrivenTaskHistoryTests {
    private let root: URL, store: StateStore, ports = OperatorPorts.scratch(), task: UUID

    /// A driven task from before recording, whose worker's turn ended in the conversation `worker`.
    init() throws {
        var world = SignalWorld()
        let signal = world.signal()
        task = world.workingTask(signal: signal)
        let before = Date(timeIntervalSinceNow: -86_400)
        world.state.updateSignalItem(task) { item in
            item.createdAt = before
            item.signalTask?.current.matchedAt = before
        }
        root = try ScratchFolder.make("driven-history-")
        OperatorProfileStore.save(OperatorServiceFixtures.profile(), ports.preferences)
        store = StateStore(url: root.appendingPathComponent("state.json"))
        try store.save(world.state)
    }
    private func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: ports.home)
    }

    private func launch() async throws -> AppController {
        let controller = AppController(store: store, preferences: .scratch(), historyFolder: root.appendingPathComponent("history"),
                                       operatorPorts: ports)
        try controller.workspace.load()
        controller.signalController.sourceRegistrations = { _ in [] }
        controller.signalController.tabsKnown = true
        controller.history.start(); await controller.history.settled()
        var snapshot = DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: task, state: .done, conversation: "worker")
        ], usage: .empty)
        snapshot.tabsRead = true
        controller.live.handle(.snapshot(snapshot))
        return controller
    }

    private func say(_ text: String) throws {
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(text)]]]]
        try (line.canonicalJSON() + "\n").write(to: folder.appendingPathComponent("worker.jsonl"), atomically: true, encoding: .utf8)
    }

    @Test func aStandingQuestionIsNoNewsInEitherLaunch() async throws {
        defer { cleanUp() }
        try say("Question: Which retry key?")
        let first = try await launch()
        #expect(first.history.events(task).map(\.kind) == [.recordingBegan, .stageBegan, .tabOpened])
        await first.signalController.native.refreshTurns()
        #expect(first.signalController.native.question(task, tab: "main") != nil)
        #expect(first.history.events(task).count == 3, "read late, it is still from before")
        try say("Question: Which retry cap?")
        await first.signalController.native.refreshTurns()
        let asked = first.history.events(task)
        #expect(asked.last?.kind == .questionAsked && asked.last?.text == "Which retry cap?")
        #expect(first.workspace.flush()); first.shutdown()

        let second = try await launch(); defer { second.shutdown() }
        await second.signalController.native.refreshTurns()
        #expect(second.signalController.native.question(task, tab: "main") != nil)
        #expect(second.history.events(task).filter { $0.kind == .questionAsked }.count == 1)
        #expect(second.history.events(task).filter { $0.kind == .stageBegan }.count == 1)
    }

    /// No reply in a file that cannot be read is not a conversation without one.
    @Test func aQuestionInAFileReadLateIsNoNews() async throws {
        defer { cleanUp() }
        let app = try await launch(); defer { app.shutdown() }
        await app.signalController.native.refreshTurns()
        try say("Question: Which retry key?")
        await app.signalController.native.refreshTurns()
        #expect(app.signalController.native.question(task, tab: "main") != nil)
        #expect(!app.history.events(task).contains { $0.kind == .questionAsked })
    }

    @Test func aDecisionIsRecordedWhenAskedAndWhenWithdrawn() async throws {
        defer { cleanUp() }
        try say("Question: Which retry key?")
        let app = try await launch(); defer { app.shutdown() }
        await app.signalController.native.refreshTurns()
        let question = try #require(app.signalController.native.question(task, tab: "main"))
        let item = try #require(app.workspace.state.task(id: task)), record = try #require(item.signalTask)
        let binding = QuestionRounds.binding(task: task, stage: record.stage, ownership: record.ownership, question: question)
        let pending = try app.signalController.userDecisions.check(
            .worker(task: item, question: question, binding: binding, proposal: "The payment id.", reason: "Review."), consume: false)
        #expect(app.history.events(task).last?.kind == .decisionAsked && app.history.events(task).last?.id == pending.decision.id)
        try app.signalController.userDecisions.withdraw(key: pending.decision.id, reason: "Not needed.")
        #expect(app.history.events(task).last?.kind == .decided && app.history.events(task).last?.outcome == .withdrawn)
    }
}
