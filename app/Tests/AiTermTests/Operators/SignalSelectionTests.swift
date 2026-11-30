import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor @Suite struct SignalSelectionTests {
    @Test func aBlockedStageCannotResumeWhileItsWorkerHasStartedAnotherTurn() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.phase = .blocked }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: { _ in true }, prepare: { task, _ in task }, launch: { _, _ in "unexpected" }, restore: { $0 }))
        await #expect(throws: (any Error).self) { try await runner.resume(id) }
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .blocked)
        #expect(h.workspace.state.task(id: id)?.signalTask?.ownership == 0)
    }
    @Test func aMergeRequestOnAnExistingTasksBranchContinuesThatTask() throws {
        var world = SignalWorld(); let signal = world.signal()
        world.state.signals[0].start = SignalTrigger(source: .gitLab, query: "author:@me")
        let task = TaskItem.make(project: world.project.id, branch: "feat/work", worktreePath: "/synthetic/work")
        world.state.tasks = [task]
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let request = MergeRequest(iid: 7, title: "Work", sourceBranch: task.branch, targetBranch: "main", author: "me", state: "opened", draft: true,
                                   url: "https://git.example/shop/web/-/merge_requests/7", description: "Do the work.")
        let item = SignalItem(item: .request(remote: world.project.remoteUrl!, number: 7), title: request.title, mergeRequest: request)
        let router = ItemRouter(workspace: h.workspace, now: { world.now })
        #expect(router.apply(signals: [signal], read: SignalRead(items: [item], complete: true)) == [task.id])
        #expect(h.workspace.state.tasks.count == 1 && h.workspace.state.task(id: task.id)?.mr?.iid == 7)
    }

    @Test func severalLinkedProjectsAndAgentsWaitForTheOperatorsChoice() async throws {
        var world = SignalWorld()
        let codex = AgentChoice(agent: .codex, model: "gpt-6-astra", reasoning: "medium")
        let signal = world.signal(agents: [SignalWorld.agent, codex])
        var second = world.project; second.id = UUID(); second.path = "/synthetic/second"; second.name = "second"
        world.state.append(project: second)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let router = ItemRouter(workspace: h.workspace, now: { world.now })
        let id = try #require(router.apply(signals: [signal], read: SignalRead(items: [world.ticket()], complete: true)).first)
        var starts = 0
        let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, prepare: { task, _ in
                #expect(task.projectId == second.id && task.agent == .codex)
                h.workspace.mutate { $0.updateSignalItem(task.id) { $0.worktreePath = "/synthetic/second/.worktrees/work" } }
                h.workspace.flush(); return try #require(h.workspace.state.task(id: task.id))
            }, launch: { _, _ in starts += 1; return "worker-window" }, restore: { $0 }))
        await runner.run(id)
        let waiting = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(starts == 0 && waiting.phase == .choosing)
        #expect(waiting.choosableRows == [SignalWorld.agent, codex] && waiting.candidateProjects?.contains(second.id) == true)
        await #expect(throws: (any Error).self) { try await runner.resume(id, project: second.id, agent: codex) }
        try await runner.choose(id, choice: AgentChoiceRecord(row: codex, project: second.id, reason: "Codex has room this week.",
                                                              decided: .oracleAgreed, round: 1, note: nil, at: world.now))
        #expect(starts == 1 && h.workspace.state.task(id: id)?.projectId == second.id)
        #expect(h.workspace.state.task(id: id)?.signalTask?.choice?.row == codex)
    }

    @Test func aFailedPreparationCanBeResumedWithItsSavedIntent() async throws {
        var world = SignalWorld(); let signal = world.signal()
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let router = ItemRouter(workspace: h.workspace, now: { world.now })
        let id = try #require(router.apply(signals: [signal], read: SignalRead(items: [world.ticket()], complete: true)).first)
        var tries = 0, starts = 0
        let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, prepare: { task, _ in
                tries += 1
                if tries == 1 { throw ActionUnavailable("Try again") }
                h.workspace.mutate { $0.updateSignalItem(task.id) { $0.worktreePath = "/synthetic/work" } }
                h.workspace.flush(); return try #require(h.workspace.state.task(id: task.id))
            }, launch: { _, _ in starts += 1; return "worker-window" }, restore: { $0 }))
        await runner.run(id)
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .blocked)
        try await runner.resume(id)
        #expect(tries == 2 && starts == 1 && h.workspace.state.task(id: id)?.signalTask?.phase == .working)
    }

    @Test func stoppingWhilePreparationRunsPreventsItsLateLaunch() async throws {
        var world = SignalWorld(); let signal = world.signal()
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let router = ItemRouter(workspace: h.workspace, now: { world.now })
        let id = try #require(router.apply(signals: [signal], read: SignalRead(items: [world.ticket()], complete: true)).first)
        let entered = TestLatch(), release = TestLatch()
        var started = false
        let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, prepare: { task, _ in entered.signal(); await release.wait(); return task },
            launch: { _, _ in started = true; return "unexpected" }, restore: { $0 }))
        let launch = Task { await runner.run(id) }
        await entered.wait(); runner.stop(); release.signal(); await launch.value
        #expect(!started)
    }

    @Test func signalWorkerTabsReuseTheSharedProjectionAndConversationOwnership() throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        var task = try #require(world.state.task(id: id))
        task.conversations = [TaskConversation(agent: .claude, id: "extra"), TaskConversation(agent: .claude, id: "main")]
        task.signalTask?.extraTabs = [ExtraTab(key: "second", agent: .claude, model: "m", reasoning: nil, modelReason: "Second opinion",
                                             brief: "Look at the edge", launch: LaunchAttempt(number: 1, requestedAt: world.now), conversation: "extra")]
        let sessions = [SessionInfo.make("main", task: id), SessionInfo.make("extra", task: id, state: .working, tabKey: WorkerTab.daemonKey("second"))]
        #expect(task.firstWorkerConversation?.id == "main")
        #expect(task.workerTabs(in: sessions).count == 2)
        #expect(task.workerTabs(in: sessions).last?.status == .working)
    }
}
