import Foundation
import Testing
import Synchronization
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite @MainActor struct SignalWorkerIOTests {
    private func expectQuestionInstruction(_ request: RecordingDaemon.Request?, in folder: URL) throws {
        let request = try #require(request)
        let launch = try #require(try guardedWorkerCommand(request.params["agentCommand"] as? String))
        let prompt: String
        if let file = launch.range(of: #"\.aiterm/signal-[0-9A-Fa-f-]+\.md"#, options: .regularExpression) {
            prompt = try String(contentsOf: folder.appendingPathComponent(String(launch[file])), encoding: .utf8)
        } else {
            prompt = launch
        }
        #expect(prompt.contains(WorkerPrompt.askLine))
    }

    @Test func aNativeStageCanStartANewTaskBeforeItsFirstHookArrives() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.phase = .launching }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path; $0.windowId = nil } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let stages = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: io.busy, prepare: { task, _ in task }, launch: { try await io.launch($0, prompt: $1) }, restore: { $0 }))
        await stages.run(id)
        #expect(daemon.requests("window.createTask").count == 1)
        try expectQuestionInstruction(daemon.requests("window.createTask").first, in: h.folder)
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .working)
        #expect(io.busy(id), "After the RPC, the first hook must arrive before finish or Then.")
        await stages.run(id)
        #expect(daemon.requests("window.createTask").count == 1)
    }
    @Test func aRefusedFinishIsWokenWhenAnUnkeyedCompanionBecomesIdle() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        var companion = OperatorServiceFixtures.session("companion", tag: id, state: .working)
        companion.agent = .codex; companion.tabIndex = 1
        live.sessions = [OperatorServiceFixtures.session("primary", tag: id, state: .done), companion]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []; io.onTurn = { wakes.append($0) }
        let stages = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: io.busy, prepare: { task, _ in task }, launch: { _, _ in "worker" }, restore: { $0 }))
        await #expect(throws: SignalTransitionError.self) { try await stages.finish(id, action: .finish) }
        #expect(wakes.isEmpty && h.workspace.state.task(id: id)?.signalTask?.phase == .working)
        // The tick every tool reply triggers observes the companion's work.
        await io.refreshTurns()
        #expect(wakes.isEmpty)
        live.sessions[1].state = .done
        await io.refreshTurns()
        #expect(wakes == [id])
        await io.refreshTurns()
        #expect(wakes == [id])
        try await stages.finish(id, action: .finish)
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .done)
    }
    /// `busy` only answers. The `worker_ended` wake comes from the ticks: work one tick saw that the next does not.
    @Test func busyChangesNothingAndWorkTwoTicksSawEndGetsOneWake() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("primary", tag: id, state: .working)]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []; io.onTurn = { wakes.append($0) }
        #expect(io.busy(id) && io.busy(id))
        live.sessions[0].state = .done
        await io.refreshTurns()
        #expect(wakes.isEmpty, "No tick saw the work that busy was asked about.")
        live.sessions[0].state = .working
        await io.refreshTurns()
        #expect(wakes.isEmpty)
        live.sessions[0].state = .done
        await io.refreshTurns()
        #expect(wakes == [id])
        await io.refreshTurns()
        #expect(wakes == [id])
    }
    /// A tab a workflow keyed itself in an Operator task is a helper: neither its first worker nor an extra tab, in no
    /// digest, holding no turn, waking nothing and not remembered for reopen, and on the card once as "Background task".
    /// The registered extra tab, keyed `worker:check` by the daemon, still counts.
    @Test(arguments: AgentKind.allCases)
    func aHelperTabIsCardWorkAndCannotWakeTheOperator(agent: AgentKind) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let now = world.now
        world.state.updateSignalTask(id) { $0.extraTabs = [ExtraTab(key: "check", agent: .claude, model: SignalWorld.agent.model,
            reasoning: SignalWorld.agent.reasoning, modelReason: "Check", brief: "Inspect.",
            launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now))] }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []; io.onTurn = { wakes.append($0) }
        let helper = SessionInfo.make("helper", window: "worker-window", tabIndex: 0, task: id, agent: agent.session, state: .working,
                                      conversation: "helper", tabKey: "review", active: true)
        let worker = SessionInfo.make("primary", window: "worker-window", tabIndex: 1, task: id, state: .done, conversation: "primary")
        var extra = SessionInfo.make("extra", window: "worker-window", tabIndex: 2, task: id, state: .done, conversation: "extra",
                                     tabKey: WorkerTab.daemonKey("check"))
        live.sessions = [helper, worker, extra]
        await io.refreshTurns()
        let state = h.workspace.state, task = try #require(state.task(id: id))
        #expect(task.isHelper(helper) && !task.isHelper(worker) && !task.isHelper(extra))
        #expect(task.firstWorker(in: live.sessions) == worker && task.tabToBring(sessions: live.sessions) == worker)
        #expect(task.workerTabs(in: live.sessions).map(\.session) == [worker, extra])
        let digest = OperatorDigest(state: state, at: world.now, oracleOn: false, sessions: live.sessions)
        #expect(digest.workers.map(\.session) == [worker.sessionId, extra.sessionId])
        #expect(state.rememberingConversations(from: live.sessions).task(id: id)?.conversations.map(\.id) == ["primary", "extra"])
        #expect(SessionContexts.row(for: helper, in: state) == nil && SessionContexts.row(for: worker, in: state) == id)
        #expect(SidebarModel.displayJobs(of: live.sessions, task: task).map(\.label) == ["Background task"])
        #expect(!io.busy(id))
        live.sessions = [worker, extra]
        await io.refreshTurns()
        #expect(wakes.isEmpty && SidebarModel.displayJobs(of: live.sessions, task: task).isEmpty)
        extra.state = .working
        live.sessions = [helper, worker, extra]
        #expect(io.busy(id))
        await io.refreshTurns()
        extra.state = .done
        live.sessions = [helper, worker, extra]
        await io.refreshTurns()
        #expect(wakes == [id])
    }
    /// The Operator names an extra tab as it asked for it: the digest lists `review`, never the daemon's `worker:review`,
    /// and answer_worker's question and the message message_task and answer_worker type reach that tab by the name.
    @Test func anExtraTabIsNamedAndReachedWithoutItsDaemonKey() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let now = world.now
        world.state.updateSignalTask(id) { $0.extraTabs = [ExtraTab(key: "review", agent: .claude, model: SignalWorld.agent.model,
            reasoning: SignalWorld.agent.reasoning, modelReason: "Review", brief: "Review it.",
            launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now))] }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Question: Should retries be capped?"}]}}"# + "\n"
        try text.write(to: folder.appendingPathComponent("review-question.jsonl"), atomically: true, encoding: .utf8)
        live.sessions = [SessionInfo.make("primary", window: "worker-window", task: id, state: .working, conversation: "primary"),
                         SessionInfo.make("extra", window: "worker-window", tabIndex: 1, task: id, state: .done,
                                          conversation: "review-question", tabKey: WorkerTab.daemonKey("review"))]
        await io.refreshTurns()
        let digest = OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: false, sessions: live.sessions)
        #expect(digest.workers.map(\.tab) == ["main", "review"])
        #expect(io.question(id, tab: "review")?.session == "extra")
        let task = try #require(h.workspace.state.task(id: id))
        try await io.message(task, text: "Use the cap in the plan.", tab: "review", allowed: { true })
        #expect(daemon.requests("session.deliver").map { $0.params["sessionId"] as? String } == ["extra"])
    }

    /// An extra tab may run another agent than its task's. Its answer's reply baseline is read under the tab's own agent,
    /// so the question it answers is still the one asked when the answer is typed, and the answer arrives.
    @Test(arguments: [AgentKind.codex, .agy]) func anAnswerReachesAnExtraTabRunningAnotherAgentThanItsTask(agent: AgentKind) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let now = world.now
        world.state.updateSignalTask(id) { $0.extraTabs = [ExtraTab(key: "review", agent: agent, model: "other-model",
            reasoning: nil, modelReason: "Review", brief: "Review it.", launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now))] }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let file: URL, line: JSONValue
        switch agent {
        case .codex:
            file = ports.home.appendingPathComponent(".codex/sessions/2027/01/15/rollout-2027-01-15T08-00-00-review-question.jsonl")
            line = ["type": "event_msg", "payload": ["type": "agent_message", "message": "Question: Should retries be capped?"]]
        default:
            file = ports.home.appendingPathComponent(".gemini/antigravity-cli/brain/review-question/.system_generated/logs/transcript.jsonl")
            line = ["type": "PLANNER_RESPONSE", "source": "MODEL", "content": "Question: Should retries be capped?"]
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (line.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)
        live.sessions = [SessionInfo.make("primary", window: "worker-window", task: id, state: .working, conversation: "primary"),
                         SessionInfo.make("extra", window: "worker-window", tabIndex: 1, task: id, agent: agent == .codex ? .codex : .agy,
                                          state: .done, conversation: "review-question", tabKey: WorkerTab.daemonKey("review"))]
        await io.refreshTurns()
        let question = try #require(io.question(id, tab: "review"))
        let task = try #require(h.workspace.state.task(id: id))
        // As the controller wires answer_worker: the answer is typed only while the worker still asks this question.
        try await io.message(task, text: "Use the cap in the plan.", tab: "review", allowed: { io.stillAnswering(id, question: question) })
        #expect(daemon.requests("session.deliver").map { $0.params["sessionId"] as? String } == ["extra"])
        #expect(h.workspace.state.task(id: id)?.signalTask?.pendingReplies?["review"]?.fingerprint == question.fingerprint)
    }

    enum ActiveWorker: CaseIterable { case primary, companion, companionPrompt }
    @Test(arguments: ActiveWorker.allCases) func aSignalWaitsForAnOrdinaryTasksTurnThenContinuesItsConversation(active: ActiveWorker) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.tasks[0].signalTask = nil
        world.state.tasks[0].jira = JiraRef(key: "PAY-1", summary: "Retries", url: "https://jira.example/browse/PAY-1")
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("manual-worker", tag: id, state: active == .primary ? .working : .done, conversation: "manual-conversation")]
        if active != .primary {
            var companion = OperatorServiceFixtures.session("manual-companion", tag: id, state: active == .companionPrompt ? .needsInput : .working, conversation: "companion-conversation")
            companion.agent = .codex; companion.tabIndex = 1; live.sessions.append(companion)
        }
        let native = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let router = ItemRouter(workspace: h.workspace, now: { world.now }, workerIsWorking: native.busy)
        _ = router.apply(signals: [signal], read: SignalRead(items: [world.ticket()], complete: true))
        let stages = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: native.busy, prepare: { task, _ in task }, launch: { try await native.launch($0, prompt: $1) }, restore: { $0 }))
        await stages.run(id)
        #expect(daemon.requests("session.closeIdle").isEmpty && daemon.requests("window.createTask").isEmpty && daemon.requests("tab.create").isEmpty)
        for index in live.sessions.indices { live.sessions[index].state = .done }
        await stages.run(id)
        #expect(daemon.requests("session.closeIdle").count == 1)
        let opened = daemon.requests("window.createTask") + daemon.requests("tab.create")
        try expectQuestionInstruction(opened.first, in: h.folder)
        let command = try #require(opened.first?.params["agentCommand"] as? String)
        #expect(try guardedWorkerCommand(command)?.contains("manual-conversation") == true)
        #expect(h.workspace.state.tasks.count == 1 && h.workspace.state.tasks[0].id == id)
    }
    @Test(arguments: [false, true]) func steeringAWatchingTaskResumesWorkerObservation(extraTab: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) {
            $0.worktreePath = h.folder.path; $0.signalTask?.phase = .watching
        } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "steering")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        if extraTab { _ = try await io.openTab(task, key: "check", choice: SignalWorld.agent, prompt: "Inspect again.", why: "A new fact", allowed: { true }) }
        else { try await io.message(task, text: "Inspect again.", tab: "main", allowed: { true }) }
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .working)
        #expect(h.workspace.state.task(id: id)?.signalTask?.needsWorkerReads == true)
    }
    @Test(arguments: [false, true], ["main", "check"]) func anAcceptedLaunchWithoutAWorkerEventuallyRequiresInspection(activeWorker: Bool, tab: String) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalTask(id) {
            $0.launch = LaunchAttempt(number: 1, requestedAt: world.now.addingTimeInterval(-200), openedAt: world.now.addingTimeInterval(-200))
            $0.pendingReplies = [tab: SignalWorkerReply(at: world.now.addingTimeInterval(-200), fingerprint: nil)]
            if tab != "main" { $0.extraTabs = [ExtraTab(key: tab, agent: .claude, model: SignalWorld.agent.model, reasoning: SignalWorld.agent.reasoning, modelReason: "Check", brief: "Inspect.", launch: LaunchAttempt(number: 1, requestedAt: world.now.addingTimeInterval(-200)))] }
        } }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        if activeWorker {
            var worker = OperatorServiceFixtures.session("worker", tag: id, state: .working, conversation: "still-working")
            worker.tabKey = tab == "main" ? nil : WorkerTab.daemonKey(tab); live.sessions = [worker]
        }
        let instant = world.now
        var timed = ports; timed.clock.now = { instant }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: timed,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == (activeWorker ? .working : .blocked))
        #expect(io.busy(id) == activeWorker, "Inspection must be able to resume a blocked launch.")
    }
    @Test(arguments: [false, true]) func anApiFailureBlocksTheStageInsteadOfReusingAnEarlierQuestion(hasConversation: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        var tab = OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: hasConversation ? "failed" : nil)
        tab.stoppedOn = StoppedOn(error: "billing_error")
        live.sessions = [tab]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .blocked)
        #expect(h.workspace.state.task(id: id)?.signalTask?.blockedReason?.contains("billing") == true)
        #expect(io.question(id, tab: "main") == nil)
    }
    /// The main worker counts only as a listed agent: `workerTab` gives a first tab even when none is open.
    @Test func aTaskHasAMainWorkerOnlyWhileItsAgentIsListed() throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { RecordingDaemon() }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        #expect(task.workerTab("main", in: live.sessions) != nil && !io.hasMainWorker(task))
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "steering")]
        #expect(io.hasMainWorker(task))
    }
    /// The carry-on line after AiTerm's merge is saved as sent in the same change that saves the reply it waits for, by a
    /// message or a resumed launch alike; a worker that cannot take it leaves it owed.
    @Test(arguments: ["message", "launch", "busy"]) func aHandBackIsSavedAsMadeWithThePendingReply(_ path: String) async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) {
            $0.worktreePath = h.folder.path
            $0.signalTask?.phase = path == "launch" ? .launching : .watching
            if path == "launch" { $0.windowId = nil }
            $0.signalTask?.merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
        } }
        h.workspace.flush()
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        if path != "launch" {
            live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: path == "busy" ? .working : .done, conversation: "steering")]
        }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        let made: (inout SignalTask) -> Void = { $0.merge?.handBackOwed = false }
        switch path {
        case "launch": _ = try await io.launch(task, prompt: "AiTerm merged !7 at aabbcc; carry on.", saving: made)
        case "busy":
            await #expect(throws: ActionUnavailable.self) {
                try await io.message(task, text: "AiTerm merged !7 at aabbcc; carry on.", tab: "main", allowed: { true }, saving: made)
            }
            #expect(try h.file.load().task(id: id)?.signalTask?.merge?.handBackOwed == true)
            return
        default: try await io.message(task, text: "AiTerm merged !7 at aabbcc; carry on.", tab: "main", allowed: { true }, saving: made)
        }
        let saved = try #require(try h.file.load().task(id: id)?.signalTask)
        #expect(saved.merge?.handBackOwed == false && saved.pendingReplies?["main"] != nil)
        if path == "message" { #expect(saved.phase == .working) }
    }
    @Test func firstWorkerUsesGuardedPublishingProfileAndSavedLaunchIntent() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let harness = try SignalHarness(world); defer { harness.cleanUp() }
        harness.workspace.mutate { state in
            state.updateSignalItem(id) { $0.worktreePath = harness.folder.path; $0.windowId = nil; $0.signalTask?.phase = .launching }
        }
        let live = LiveSessions(workspace: harness.workspace), daemon = RecordingDaemon()
        let io = SignalWorkerIO(workspace: harness.workspace, live: live, work: WorkInFlight(), ports: .scratch(),
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(harness.workspace.state.task(id: id))
        let window = try await io.launch(task, prompt: "Use /psg:review.")
        #expect(!window.isEmpty)
        let command = try #require(daemon.requests("window.createTask").first?.params["agentCommand"] as? String)
        #expect(command.contains("launch-claude.sh"))
        let worker = try #require(try guardedWorkerCommand(command))
        #expect(worker.contains("AskUserQuestion"))
        #expect(!worker.contains("Bash(git push:*"))
        #expect(harness.workspace.state.task(id: id)?.signalTask?.pendingReplies?["main"] != nil)
        #expect(io.busy(id), "A successful window RPC before the first CLI hook must hold finish/Then.")
        try? FileManager.default.removeItem(at: io.ports.home)
    }
    @Test func takeoverBeforeLaunchCannotOpenAWorker() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let harness = try SignalHarness(world); defer { harness.cleanUp() }
        let live = LiveSessions(workspace: harness.workspace), daemon = RecordingDaemon()
        let io = SignalWorkerIO(workspace: harness.workspace, live: live, work: WorkInFlight(), ports: .scratch(),
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let stale = try #require(harness.workspace.state.task(id: id))
        harness.workspace.mutate { $0.takeOver(id) }
        await #expect(throws: (any Error).self) { try await io.launch(stale, prompt: "Run.") }
        #expect(daemon.requests("window.createTask").isEmpty)
    }
    /// The checkout monitor's pass as the app runs it, except that it finds each project's remote as the project has
    /// it. The fixture's repository stands for the request's GitLab project but has no origin, and a pass that read
    /// that would make the project a plain git one; one landing before the stage reads the project (the helper's
    /// attach asks for one) would leave the stage no host to find its request on.
    nonisolated static let keepingTheRequestsRemote: CheckoutMonitor.Scanner = { cwds, projects, tasks, branches, remotes, diffs in
        var scan = WorkspaceScan.run(cwds: cwds, projects: projects, tasks: tasks, branches: branches, remotes: remotes, diffs: diffs)
        scan.remotes = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, WorkspaceScan.Remote(provider: $0.provider, url: $0.remoteUrl)) })
        return scan
    }
    /// The stage's checkout is the app's (`TaskLauncher.checkOutWorker`): a Take Over that lands while git makes a
    /// request task's worktree leaves the task with that worktree's folder and launches no worker.
    @Test(.blocking) func takeOverDuringARequestCheckoutKeepsItsFolderAndBaseBranchWithoutLaunchingAWorker() async throws {
        let git = CheckoutHeldGit()
        let fixture = try await RaceFixture(scan: Self.keepingTheRequestsRemote, provider: .gitlab, remoteUrl: "git@git.example:shop/web.git", controllerGit: git)
        let controller = fixture.controller, server = RecordingDaemon()
        defer { git.release(); controller.shutdown(); fixture.cleanUp() }
        let repo = fixture.repo.path, setup = fixture.git
        try await BackgroundWork.run { _ = try setup.run(["branch", "work"], in: repo) }
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalItem(id) {
            $0.projectId = fixture.project.id
            $0.branch = "work"; $0.worktreePath = ""; $0.baseBranch = ""; $0.windowId = nil
            $0.mr = .init(iid: 7, title: "Work", url: "https://git.example/shop/web/-/merge_requests/7")
            $0.signalTask?.phase = .launching
        }
        controller.workspace.mutate { state in
            state.signals = world.state.signals; state.tasks = world.state.tasks; state.operatorSession = world.state.operatorSession
        }
        #expect(controller.workspace.flush())
        let stub = StubSession { _ in
            (200, Data(#"[{"iid":7,"title":"Work","source_branch":"work","target_branch":"main","web_url":"https://git.example/shop/web/-/merge_requests/7","state":"opened","source_project_id":1,"target_project_id":1}]"#.utf8))
        }
        let links = SignalConnections(gitLab: GitLabConfig(hostURL: URL(string: "https://git.example")!, token: "fake"), session: stub.session)
        controller.signalController.readConnections = { links }
        controller.helper.setDaemonClient(server)
        // The attach asks the checkout monitor for a pass: it lands before the stage starts, not at a moment of the host's choosing.
        await controller.checkouts.refreshTask?.value
        let root = controller.signalController
        root.sourceRegistrations = { _ in [] }
        root.start(); await root.ports.work.settled()
        let checkout = Task { await root.stages.run(id) }
        // The stage reads the request before git runs: on a loaded host that can take a while.
        try #require(await eventually(describing: "the checkout reaching git") { git.reached })
        await controller.takeOver(id)
        #expect(controller.state.task(id: id)?.signalTask == nil && controller.state.task(id: id)?.takenOver == true)
        #expect(controller.state.task(id: id)?.hasCheckout == false)
        git.release(); await checkout.value
        let task = try #require(controller.state.task(id: id))
        #expect(task.worktreePath == repo + "/.worktrees/review-work")
        #expect(FileManager.default.fileExists(atPath: task.worktreePath))
        #expect(task.baseBranch == "main")
        #expect(task.signalTask == nil && task.takenOver)
        #expect(server.requests("window.createTask").isEmpty && server.requests("tab.create").isEmpty,
                "The finished checkout cannot launch a worker after Take Over.")
    }
    /// A Take Over that lands while the stage still reads the request, before git runs, leaves that checkout to finish
    /// for the person: the task gets its worktree on the request's source branch, and the Operator opens no worker.
    /// A read that then fails is said on the task, as no one else would say it.
    @Test(.blocking, arguments: [false, true])
    func takeOverWhileTheStageReadsTheRequestStillLeavesTheTaskItsWorktree(readFails: Bool) async throws {
        let fixture = try await RaceFixture(scan: Self.keepingTheRequestsRemote, provider: .gitlab, remoteUrl: "git@git.example:shop/web.git")
        let controller = fixture.controller, server = RecordingDaemon()
        let read = HeldRead()
        defer { read.release(); controller.shutdown(); fixture.cleanUp() }
        let repo = fixture.repo.path, setup = fixture.git
        try await BackgroundWork.run { _ = try setup.run(["branch", "work"], in: repo) }
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalItem(id) {
            $0.projectId = fixture.project.id
            $0.branch = "work"; $0.worktreePath = ""; $0.baseBranch = ""; $0.windowId = nil
            $0.mr = .init(iid: 7, title: "Work", url: "https://git.example/shop/web/-/merge_requests/7")
            $0.signalTask?.phase = .launching
        }
        controller.workspace.mutate { state in
            state.signals = world.state.signals; state.tasks = world.state.tasks; state.operatorSession = world.state.operatorSession
        }
        #expect(controller.workspace.flush())
        let stub = StubSession { _ in
            read.hold()
            if readFails { return (500, Data("{}".utf8)) }
            return (200, Data(#"[{"iid":7,"title":"Work","source_branch":"work","target_branch":"main","web_url":"https://git.example/shop/web/-/merge_requests/7","state":"opened","source_project_id":1,"target_project_id":1}]"#.utf8))
        }
        let links = SignalConnections(gitLab: GitLabConfig(hostURL: URL(string: "https://git.example")!, token: "fake"), session: stub.session)
        controller.signalController.readConnections = { links }
        controller.helper.setDaemonClient(server)
        // The attach asks the checkout monitor for a pass: it lands before the stage starts, not at a moment of the host's choosing.
        await controller.checkouts.refreshTask?.value
        let root = controller.signalController
        root.sourceRegistrations = { _ in [] }
        root.start(); await root.ports.work.settled()
        let stage = Task { await root.stages.run(id) }
        try #require(await eventually(describing: "the stage reading the request") { read.reached })
        await controller.takeOver(id)
        #expect(controller.state.task(id: id)?.hasCheckout == false, "The stage's checkout is still under way.")
        read.release(); await stage.value
        #expect(server.requests("window.createTask").isEmpty && server.requests("tab.create").isEmpty,
                "The finished checkout cannot launch a worker after Take Over.")
        if readFails {
            let task = try #require(controller.state.task(id: id))
            #expect(task.signalTask == nil && task.takenOver && !task.hasCheckout)
            #expect(controller.issue?.title == "The task is yours, but its worktree couldn’t be made." && controller.issue?.subject == id)
            #expect(controller.issue?.reason != nil)
            return
        }
        try #require(await eventually(describing: "the checkout saved") { controller.state.task(id: id)?.hasCheckout == true })
        let task = try #require(controller.state.task(id: id))
        #expect(task.signalTask == nil && task.takenOver)
        #expect(task.worktreePath == repo + "/.worktrees/review-work" && task.baseBranch == "main")
        let path = task.worktreePath
        let head = try await BackgroundWork.run { try setup.run(["rev-parse", "--abbrev-ref", "HEAD"], in: path) }
        #expect(head.trimmingCharacters(in: .whitespacesAndNewlines) == "work")
        #expect(controller.issue == nil)
    }
    /// A stage for a request item checks out the request's source branch through the app's checkout, and refuses a
    /// fork's, whose source branch is not in this repository.
    @Test(.blocking, arguments: [false, true]) func aRequestStageChecksOutItsSourceBranchAndRefusesAFork(fork: Bool) async throws {
        let fixture = try await RaceFixture(scan: Self.keepingTheRequestsRemote, provider: .gitlab, remoteUrl: "git@git.example:shop/web.git")
        let controller = fixture.controller
        defer { controller.shutdown(); fixture.cleanUp() }
        let repo = fixture.repo.path, setup = fixture.git
        try await BackgroundWork.run { _ = try setup.run(["branch", "work"], in: repo) }
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalItem(id) {
            $0.projectId = fixture.project.id
            $0.branch = "work"; $0.worktreePath = ""; $0.baseBranch = ""; $0.windowId = nil
            $0.mr = .init(iid: 7, title: "Work", url: "https://git.example/shop/web/-/merge_requests/7")
            $0.signalTask?.phase = .launching
        }
        controller.workspace.mutate { state in
            state.signals = world.state.signals; state.tasks = world.state.tasks; state.operatorSession = world.state.operatorSession
        }
        #expect(controller.workspace.flush())
        let stub = StubSession { _ in
            (200, Data("[{\"iid\":7,\"title\":\"Work\",\"source_branch\":\"work\",\"target_branch\":\"main\",\"web_url\":\"https://git.example/shop/web/-/merge_requests/7\",\"state\":\"opened\",\"source_project_id\":\(fork ? 2 : 1),\"target_project_id\":1}]".utf8))
        }
        let links = SignalConnections(gitLab: GitLabConfig(hostURL: URL(string: "https://git.example")!, token: "fake"), session: stub.session)
        controller.signalController.readConnections = { links }
        let root = controller.signalController
        root.sourceRegistrations = { _ in [] }
        root.start(); await root.ports.work.settled()

        // No helper: once its checkout is made, the stage's worker cannot start, and the stage blocks.
        await root.stages.run(id)

        let current = try #require(controller.state.task(id: id))
        #expect(current.signalTask?.phase == .blocked)
        if fork {
            #expect(current.signalTask?.blockedReason == "The request's source branch is unavailable in this repository. Open it yourself to choose its checkout.")
            #expect(!current.hasCheckout)
        } else {
            #expect(current.worktreePath == repo + "/.worktrees/review-work", "saved on the task")
            #expect(current.baseBranch == "main")
            let head = try await BackgroundWork.run { try setup.run(["rev-parse", "--abbrev-ref", "HEAD"], in: repo + "/.worktrees/review-work") }
            #expect(head == "work")
        }
    }
    @Test func extraWorkTabPersistsItsKeyAndARepeatedOpenAdoptsIt() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: .scratch(),
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        let opened = try await io.openTab(task, key: "check", choice: SignalWorld.agent, prompt: "Inspect the failure.", why: "Second task", allowed: { true })
        let current = try #require(h.workspace.state.task(id: id))
        let replay = try await io.openTab(current, key: "check", choice: SignalWorld.agent, prompt: "Inspect the failure.", why: "Second task", allowed: { true })
        #expect(opened == replay)
        #expect(daemon.requests("tab.create").count == 1)
        try expectQuestionInstruction(daemon.requests("tab.create").first, in: h.folder)
        #expect(daemon.requests("tab.create").first?.params["tabKey"] as? String == "worker:check")
        #expect(current.signalTask?.extraTabs.first?.key == "check")
        #expect(current.signalTask?.pendingReplies?["check"] != nil)
        try? FileManager.default.removeItem(at: io.ports.home)
    }
    /// A work tab that opened but whose agent command was never typed is no launch: the Operator gets the daemon's
    /// reason, and the tab's launch stays unopened.
    @Test func anExtraWorkTabWhoseCommandWasNotTypedStaysUnopened() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        daemon.commandErrors["tab.create"] = "The session ended before the command was typed."
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: .scratch(),
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        defer { try? FileManager.default.removeItem(at: io.ports.home) }
        let task = try #require(h.workspace.state.task(id: id))
        var refusal: String?
        do {
            _ = try await io.openTab(task, key: "check", choice: SignalWorld.agent, prompt: "Inspect the failure.", why: "Second task", allowed: { true })
        } catch let error as ActionUnavailable { refusal = error.message }
        #expect(refusal == "The session ended before the command was typed.")
        #expect(daemon.requests("tab.create").count == 1)
        let tab = try #require(h.workspace.state.task(id: id)?.signalTask?.extraTabs.first { $0.key == "check" })
        #expect(tab.sessionId == nil && tab.launch.openedAt == nil)
    }
    @Test func anEndedWorkerQuestionKeepsItsStageBusyUntilAnAgreedAnswerIsSent() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Question: Should retries be capped?"}]}}"# + "\n"
        try text.write(to: folder.appendingPathComponent("question-test.jsonl"), atomically: true, encoding: .utf8)
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "question-test")]
        await io.refreshTurns()
        #expect(io.question(id, tab: "main")?.text.contains("Should retries") == true)
        #expect(io.busy(id), "A source condition must not finish a stage while its worker asks a question.")
        let task = try #require(h.workspace.state.task(id: id))
        try await io.message(task, text: "Use the cap in the plan.", tab: "main", allowed: { true })
        #expect(io.question(id, tab: "main") == nil)
        #expect(io.busy(id), "The saved answer waits for a new reply, rather than re-reading the old question.")
    }
    @Test func anUncheckedWorkerCannotStartAHeadlessStage() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path; $0.windowId = nil } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        daemon.deliveryVerdicts[.claude] = DeliveryVerdict(policy: .off, version: "2.1.301")
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        await #expect(throws: (any Error).self) { try await io.launch(try #require(h.workspace.state.task(id: id)), prompt: "Run.") }
        #expect(daemon.requests("window.createTask").isEmpty)
        try? FileManager.default.removeItem(at: ports.home)
    }
    @Test(arguments: [false, true]) func anInterruptedLaunchAdoptsItsTaggedWorkerWithoutRepeatingThePrompt(plannedAgent: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) {
            $0.worktreePath = h.folder.path; $0.windowId = nil; $0.signalTask?.phase = .launching
            $0.signalTask?.launch = LaunchAttempt(number: 1, requestedAt: world.now, workerPending: true)
        } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("already-started", window: "existing-window", tag: id,
            agent: plannedAgent ? .claude : .codex, state: .working, conversation: "existing-conversation")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        io.recoverLaunches()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == (plannedAgent ? .working : .blocked))
        if plannedAgent { #expect(h.workspace.state.task(id: id)?.windowId == "existing-window") }
        #expect(daemon.requests.isEmpty, "Recovery observes the tagged worker; it never sends another prompt or closes it")
    }

    @Test func aWorkerHoldingItsTurnWithBackgroundWorkCannotBeAskedReadMessagedOrClosed() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Question: Should retries be capped?"}]}}"# + "\n"
        try text.write(to: folder.appendingPathComponent("holding-question.jsonl"), atomically: true, encoding: .utf8)

        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []; io.onTurn = { wakes.append($0) }
        var worker = OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "holding-question")
        worker.work = [WorkItem(kind: .shell, text: "npm test", holdsTurn: true)]
        live.sessions = [worker]

        await io.refreshTurns()
        #expect(io.question(id, tab: "main") == nil, "A worker holding its turn is not asking.")
        #expect(io.questionUnread(id, tab: "main") == false)
        #expect(wakes.isEmpty)

        let task = try #require(h.workspace.state.task(id: id))
        await #expect(throws: ActionUnavailable.self) {
            try await io.message(task, text: "Answer.", tab: "main", allowed: { true })
        }
        await #expect(throws: ActionUnavailable.self) {
            try await io.launch(task, prompt: "Next stage.")
        }
        #expect(daemon.requests("session.deliver").isEmpty && daemon.requests("session.closeIdle").isEmpty)

        // Even if a reply was already read earlier, background work holding the turn hides asking().
        live.sessions[0].work = []
        await io.refreshTurns()
        #expect(io.question(id, tab: "main") != nil)
        live.sessions[0].work = [WorkItem(kind: .shell, text: "npm test", holdsTurn: true)]
        #expect(io.question(id, tab: "main") == nil)

        live.sessions[0].work = []
        try await io.message(task, text: "Use the cap.", tab: "main", allowed: { true })
        #expect(daemon.requests("session.deliver").count == 1)
        #expect(daemon.requests("session.deliver").first?.params["requireIdle"] as? Bool == true)
    }

    @Test func messageAbortsWhenHoldAppearsDuringSetOwnershipAwait() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "c-race")]
        daemon.beforeReply = { method in
            if method == "session.setOwnership" {
                live.sessions[0].work = [WorkItem(kind: .shell, text: "npm test", holdsTurn: true)]
            }
        }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        await #expect(throws: ActionUnavailable.self) {
            try await io.message(task, text: "Merge hand-back.", tab: "main", allowed: { true })
        }
        #expect(daemon.requests("session.deliver").isEmpty)
        #expect(h.workspace.state.task(id: id)?.signalTask?.pendingReplies == nil)
    }

    @Test func refusedMessageRestoresPendingReplyStageFieldsAndHandBackOwed() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) {
            $0.worktreePath = h.folder.path
            $0.signalTask?.phase = .done
            $0.signalTask?.thenApplied = true
            $0.signalTask?.blockedReason = "Kept open after archive refusal."
            $0.signalTask?.merge = SignalMerge(request: SignalRequestRef(remote: "https://git.example/shop/web", number: 7), head: "abc123")
        } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        daemon.deliveries = [Delivery(result: .refused, reason: "the worker still has background work running", code: .prompt)]
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "c-refused")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        await #expect(throws: ActionUnavailable.self) {
            try await io.message(task, text: "Merge hand-back.", tab: "main", allowed: { true },
                                 saving: { $0.merge?.handBackOwed = false })
        }
        let after = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(after.phase == .done)
        #expect(after.thenApplied == true)
        #expect(after.blockedReason == "Kept open after archive refusal.")
        #expect(after.pendingReplies == nil)
        #expect(after.merge?.handBackOwed == true)
    }

    @Test func uncorroboratedRestartedAgyWorkerDoesNotBlockOverduePendingReplyInRefreshTurns() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let overdue = world.now.addingTimeInterval(-(OperatorTiming.openingGrace + 60))
        h.workspace.mutate { $0.updateSignalItem(id) {
            $0.agent = .agy
            $0.conversations = [TaskConversation(agent: .agy, id: "saved-agy-conv")]
            $0.signalTask?.pendingReplies = ["main": SignalWorkerReply(at: overdue, fingerprint: "old-fp")]
        } }
        let live = LiveSessions(workspace: h.workspace), clock = TestClock(world.now)
        var ports = OperatorPorts.scratch(); ports.clock.now = { clock.now }
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("agy-worker", tag: id, agent: .agy, state: .idle, conversation: nil)]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        await io.refreshTurns()
        let after = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(after.phase == .working, "Uncorroborated restarted agy tab must not trip overdue reply block.")
        #expect(after.blockedReason == nil)
        #expect(after.pendingReplies?["main"] != nil)
        #expect(io.questionUnread(id, tab: "main") == false, "Pending reply suppresses questionUnread.")

        // Without a pending reply, an uncorroborated restarted agy worker with a saved conversation reports
        // questionUnread == true so saved worker decisions stay `.unknown` instead of `.invalidated`.
        h.workspace.mutate { $0.updateSignalTask(id) { $0.pendingReplies = nil } }
        #expect(io.questionUnread(id, tab: "main"), "Uncorroborated agy worker with saved conversation must keep decision unknown.")

        // Newly launched agy worker with NO saved conversation and an overdue pending reply gets one openingGrace
        // window after restart, then trips failedOpening if it remains stuck (e.g. at sign-in) past openingGrace.
        h.workspace.mutate { $0.updateSignalItem(id) {
            $0.conversations = []
            $0.signalTask?.pendingReplies = ["main": SignalWorkerReply(at: overdue, fingerprint: nil)]
        } }
        await io.refreshTurns()
        let afterNoConv = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(afterNoConv.phase == .working, "Uncorroborated restarted agy worker without saved conversation must not immediately trip failedOpening.")
        #expect(afterNoConv.blockedReason == nil)

        clock.advance(by: OperatorTiming.openingGrace + 1)
        await io.refreshTurns()
        let afterStuck = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(afterStuck.phase == .blocked, "Worker stuck uncorroborated past openingGrace must block instead of hanging forever.")
    }

    @Test func refusedMessageDoesNotOverwriteConcurrentBlockOrSiblingPendingReply() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) {
            $0.worktreePath = h.folder.path
            $0.signalTask?.phase = .working
            $0.signalTask?.pendingReplies = ["extra": SignalWorkerReply(at: world.now, fingerprint: "sib-fp")]
        } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        daemon.deliveries = [Delivery(result: .refused, reason: "busy", code: .prompt)]
        daemon.beforeReply = { method in
            if method == "session.deliver" {
                h.workspace.mutate { $0.updateSignalTask(id) { record in
                    record.phase = .blocked
                    record.blockedReason = "Extra worker stopped."
                    record.pendingReplies?.removeValue(forKey: "extra")
                } }
            }
        }
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "c-conc")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        await #expect(throws: ActionUnavailable.self) {
            try await io.message(task, text: "Follow up.", tab: "main", allowed: { true })
        }
        let after = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(after.phase == .blocked)
        #expect(after.blockedReason == "Extra worker stopped.")
        #expect(after.pendingReplies == nil, "Must remove only main's unsent pending reply, not reinstate sibling's.")
    }

    @Test func launchAbortsIfCompanionTabStartsWorkDuringPauseWait() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path; $0.windowId = nil } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        var idleSeconds: TimeInterval = 0
        ports.pause = PauseGate(pause: 5, idle: { idleSeconds }, sleep: { _ in
            // While launch waits for a typing pause, a companion tab starts background work on the task.
            var companion = OperatorServiceFixtures.session("companion", window: "w-comp", tag: id, agent: .agy, state: .done, conversation: "c-comp")
            companion.tabIndex = 1
            companion.work = [WorkItem(kind: .shell, text: "npm test", holdsTurn: true)]
            live.sessions = [companion]
            idleSeconds = 10
        })
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        h.workspace.mutate { $0.updateSignalTask(id) { $0.phase = .launching } }
        let task = try #require(h.workspace.state.task(id: id))
        await #expect(throws: SignalWorkerIO.LaunchDeferred.self) {
            _ = try await io.launch(task, prompt: "Start next stage.")
        }
        #expect(daemon.requests("window.createTask").isEmpty)
        #expect(h.workspace.state.task(id: id)?.signalTask?.pendingReplies == nil)

        // Through StageRunner, LaunchDeferred leaves the stage `.launching` with `workerPending = false`,
        // so a subsequent `recoverLaunches()` neither blocks nor wrongly adopts the busy companion tab.
        idleSeconds = 0
        live.sessions = []
        let stages = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: io.busy, prepare: { t, _ in t },
            launch: { t, p in try await io.launch(t, prompt: p) }, restore: { $0 }))
        await stages.run(id)
        let afterStage = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(afterStage.phase == .launching, "Temporary sibling hold must keep stage launching, not blocked.")
        #expect(afterStage.blockedReason == nil)
        #expect(afterStage.launch?.workerPending == false)
        io.recoverLaunches()
        let afterRecover = try #require(h.workspace.state.task(id: id)?.signalTask)
        #expect(afterRecover.phase == .launching && afterRecover.blockedReason == nil,
                "recoverLaunches must not block or adopt the companion tab after LaunchDeferred.")

        // Operator resume carry-on loop must also wait while a restarted agy worker is uncorroborated.
        h.workspace.mutate { state in
            state.updateSignalTask(id) { $0.phase = .working }
            var op = OperatorSession(createdAt: world.now)
            op.pausedWorkers = [PausedWorker(task: id, tab: "main", ownership: afterStage.ownership)]
            state.operatorSession = op
        }
        live.sessions = [OperatorServiceFixtures.session("agy-main", tag: id, agent: .agy, state: .idle, conversation: nil)]
        let pauseSignaller = SignalPauseSignaller(workspace: h.workspace, live: live, native: io,
                                                  enabled: { true }, now: { world.now })
        await pauseSignaller.reconcile()
        #expect(daemon.requests("session.deliver").isEmpty, "Carry-on resume must wait for agy corroboration.")
        #expect(h.workspace.state.operatorSession?.pausedWorkers?.count == 1)
    }

    @Test func uncorroboratedRestartedAgyWorkerKeepsStageBusyUntilStatusLineCorroborates() async throws {
        var world = SignalWorld(); let signal = world.signal(); let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("agy-worker", tag: id, agent: .agy, state: .idle, conversation: nil)]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []; io.onTurn = { wakes.append($0) }
        let stages = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: io.busy, prepare: { task, _ in task }, launch: { _, _ in "worker" }, restore: { $0 }))
        #expect(io.busy(id), "Uncorroborated restarted agy tab must keep its stage busy.")
        await #expect(throws: SignalTransitionError.self) { try await stages.finish(id, action: .finish) }
        await io.refreshTurns()
        #expect(wakes.isEmpty)

        // Once status line corroborates the tab idle with its conversation, the stage wakes and can finish.
        live.sessions[0].conversationId = "agy-conv"
        live.sessions[0].contextPercent = 12
        #expect(!io.busy(id))
        await io.refreshTurns()
        #expect(wakes == [id])
        try await stages.finish(id, action: .finish)
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .done)
    }

    /// Regression: an existing enabled signal with untrusted/stale Codex session hooks must be
    /// blocked before launching (without opening the Signal sheet), and must proceed once trusted.
    @Test func untrustedSessionBundleBlocksUnattendedWorkerLaunchAndExtraTabUntilReady() async throws {
        var world = SignalWorld()
        let codexChoice = AgentChoice(agent: .codex, model: "gpt-5.6", reasoning: "medium")
        let signal = world.signal()
        let id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) {
            $0.phase = .launching
            $0.current.configuration.agents = [codexChoice]
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate {
            $0.updateSignalItem(id) {
                $0.agent = .codex; $0.model = "gpt-5.6"; $0.reasoning = "medium"
                $0.worktreePath = h.folder.path; $0.windowId = nil
            }
        }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let unready = Mutex<String?>("Session hooks need review. Launch a Codex task once and choose “Trust all and continue”.")
        ports.sessionBundles = SessionBundleProvider(
            prepare: { _, _ in SessionBundle(arguments: ["-c", "hooks.SessionStart=[]"], environment: ["AITERM_SESSION_BUNDLE": "1"]) },
            unreadyReason: { agent in agent == .codex ? unready.withLock { $0 } : nil }
        )
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })

        let task = try #require(h.workspace.state.task(id: id))
        let failure = await #expect(throws: ActionUnavailable.self) {
            _ = try await io.launch(task, prompt: "Implement")
        }
        #expect(failure?.message == "Codex: Session hooks need review. Launch a Codex task once and choose “Trust all and continue”.")
        #expect(daemon.requests("window.createTask").isEmpty && daemon.requests("tab.create").isEmpty)

        // Once trusted (or with a current global driver), launch proceeds cleanly with session bundle injected.
        unready.withLock { $0 = nil }
        _ = try await io.launch(task, prompt: "Implement")
        #expect(daemon.requests("window.createTask").count == 1)

        // Extra work tabs also enforce session-bundle readiness before opening.
        h.workspace.mutate { $0.updateSignalItem(id) { $0.windowId = "w-1" } }
        unready.withLock { $0 = "Could not check session hook trust. Launch a Codex task once and choose “Trust all and continue”." }
        let openTabTask = try #require(h.workspace.state.task(id: id))
        let tabFailure = await #expect(throws: ActionUnavailable.self) {
            _ = try await io.openTab(openTabTask, key: "review", choice: codexChoice, prompt: "Check", why: "Review", allowed: { true })
        }
        #expect(tabFailure?.message == "Codex: Could not check session hook trust. Launch a Codex task once and choose “Trust all and continue”.")
        #expect(daemon.requests("tab.create").isEmpty)
    }
}

/// A host read held until released, so a Take Over can land while the stage waits for it.
private final class HeldRead: Sendable {
    private let entered = Mutex(false)
    private let gate = DispatchSemaphore(value: 0)
    var reached: Bool { entered.withLock { $0 } }
    func release() { gate.signal() }
    func hold() {
        entered.withLock { $0 = true }
        _ = gate.wait(timeout: .now() + TestDeadline.seconds)
    }
}
private final class CheckoutHeldGit: GitRunning {
    private let entered = Mutex(false)
    private let gate = DispatchSemaphore(value: 0)
    private let inner = GitRunner.hermetic()
    /// Whether a `git worktree add` has reached the hold.
    var reached: Bool { entered.withLock { $0 } }
    func release() { gate.signal() }
    func run(_ args: [String], in dir: String, timeout: TimeInterval, environment: [String: String]) throws -> String {
        if args.starts(with: ["worktree", "add"]) {
            entered.withLock { $0 = true }
            guard gate.wait(timeout: .now() + TestDeadline.seconds) == .success else {
                throw ActionUnavailable("Timed out waiting for Take Over during checkout.")
            }
        }
        return try inner.run(args, in: dir, timeout: timeout, environment: environment)
    }
}
