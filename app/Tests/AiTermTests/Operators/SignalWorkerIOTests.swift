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
        var contexts = SessionContexts()
        contexts.update(from: live.sessions, in: state)
        #expect(contexts.shownTab(forRow: id) == worker.sessionId)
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

    @Test func workerReportValidatesOwnershipSessionAndTabAndRejectsHelperTabs() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let now = world.now
        world.state.updateSignalTask(id) {
            $0.extraTabs = [ExtraTab(key: "review", agent: .codex, model: "gpt-5.6", reasoning: "medium",
                                     modelReason: "Review", brief: "Review.", launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now))]
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [
            SessionInfo.make("main-s", window: "w", task: id, state: .working, conversation: "conv-main"),
            SessionInfo.make("extra-s", window: "w", tabIndex: 1, task: id, agent: .codex, state: .done, conversation: "conv-extra", tabKey: WorkerTab.daemonKey("review")),
            SessionInfo.make("helper-s", window: "w", tabIndex: 2, task: id, state: .done, conversation: "conv-helper", tabKey: "review"),
        ]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []; io.onTurn = { wakes.append($0) }

        // Helper tab (non-`worker:` tabKey) is rejected.
        let helperReport = WorkerReport(reportId: "wr-1", sessionId: "helper-s", taskId: id.uuidString, tabKey: "review",
                                        conversationId: "conv-helper", kind: .question, text: "Wrong caller?", fingerprint: "fp-helper")
        #expect(!(await io.receiveReport(helperReport)))
        // Mismatched sessionId is rejected.
        let wrongSession = WorkerReport(reportId: "wr-2", sessionId: "other-s", taskId: id.uuidString, tabKey: nil,
                                        conversationId: "conv-main", kind: .question, text: "Wrong session?", fingerprint: "fp-wrong")
        #expect(!(await io.receiveReport(wrongSession)))
        #expect(wakes.isEmpty && h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)

        // Valid extra worker tab (`worker:review`) is accepted and formatted canonically.
        let extraReport = WorkerReport(reportId: "wr-3", sessionId: "extra-s", taskId: id.uuidString, tabKey: WorkerTab.daemonKey("review"),
                                       conversationId: "conv-extra", kind: .question, text: "Cap retries at 3?", choices: ["Yes", "No"], fingerprint: "fp-extra")
        #expect(await io.receiveReport(extraReport))
        #expect(wakes == [id])
        let extraQ = try #require(io.question(id, tab: "review"))
        #expect(extraQ.fingerprint == "fp-extra")
        #expect(extraQ.message == "Question: Cap retries at 3?\n- Yes\n- No")
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["review"]?.settled == true)

        // Taken-over task rejects reports.
        h.workspace.mutate { $0.takeOver(id) }
        let afterTakeOver = WorkerReport(reportId: "wr-4", sessionId: "main-s", taskId: id.uuidString, tabKey: nil,
                                         conversationId: "conv-main", kind: .summary, text: "Done.", fingerprint: "fp-taken")
        #expect(!(await io.receiveReport(afterTakeOver)))
    }

    @Test func aFailedProfileLookupDefersVerificationOfASavedQuestion() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let profile = ports.home.appendingPathComponent("My Profile/sessions")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        let file = profile.appendingPathComponent("rollout-synthetic-thread.jsonl")
        try Data(#"{"type":"event_msg","payload":{"type":"agent_message","message":"Waiting."}}"#.utf8).write(to: file)
        let reply = try #require(WorkerTranscript.lastReply(in: file, agent: .codex))
        let report = SavedWorkerReport(reportId: "saved", sessionId: "worker", conversationId: "thread",
                                       text: "Question: Run checks?", fingerprint: "question", settled: true,
                                       transcriptFingerprint: reply.fingerprint)
        world.state.updateSignalTask(id) { $0.workerReports = ["main": report] }
        let available = Mutex(false)
        let locator = LoginShellLocator(names: [], environmentVariables: ["CODEX_HOME"], shell: { _ in
            available.withLock { $0 } ? "--aiterm-claude-config-dir--\n\n--aiterm-env--CODEX_HOME\n~/My Profile\n--aiterm-python-candidates--\n" : nil
        })
        ports.harnessConfig.codex = .loginShell(locator)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace)
        live.sessions = [.make("worker", window: "w", task: id, agent: .codex, state: .done, conversation: "thread")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"] == report)
        #expect(io.questionUnread(id, tab: "main"))
        #expect(io.question(id, tab: "main") == nil)
        available.withLock { $0 = true }
        await io.refreshTurns()
        #expect(io.question(id, tab: "main")?.fingerprint == report.fingerprint)
    }

    @Test func workerReportSurvivesRestartPreservesClosingTranscriptAndBindsDecisionsAndAnswerWorker() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-1")]
        let io1 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })

        // Worker reports a question mid-turn (`settled == false`), then writes a non-question closing line and ends its turn.
        let report = WorkerReport(reportId: "wr-restart-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-1", kind: .question, text: "Should retries be capped?",
                                  choices: ["Cap at 3", "No cap"], fingerprint: "fp-mcp-restart-1")
        #expect(await io1.receiveReport(report))
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.settled == false)

        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let closing = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Waiting for your answer."}]}}"# + "\n"
        try closing.write(to: folder.appendingPathComponent("conv-1.jsonl"), atomically: true, encoding: .utf8)
        live.sessions[0].state = .done

        // Settle the turn on io1 and create a pending native OperatorUserDecision bound to this exact MCP question.
        await io1.refreshTurns()
        let qBeforeRestart = try #require(io1.question(id, tab: "main"))
        #expect(qBeforeRestart.fingerprint == "fp-mcp-restart-1")
        #expect(qBeforeRestart.text.contains("Should retries be capped?"))
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.settled == true)

        let oracle1 = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }, on: false)
        let decisions1 = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, binding: { taskId, tab in
            guard let record = h.workspace.state.task(id: taskId)?.signalTask else { return .absent }
            if let q = io1.question(taskId, tab: tab) {
                return .bound(QuestionRounds.binding(task: taskId, stage: record.stage, ownership: record.ownership, question: q))
            }
            return io1.questionUnread(taskId, tab: tab) ? .unknown : .absent
        })
        let rounds1 = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle1.consult,
                                     ports: .init(question: io1.question, deliver: { _, _, _ in }), decisions: decisions1)
        let pending = try await rounds1.answer(task: id, proposal: "Cap at 3.")
        let decisionKey = try #require(pending["questionKey"]?.stringValue)
        #expect(pending["status"] == "pending")

        // Simulate full app restart: reload workspace from disk and construct brand-new SignalWorkerIO & OperatorUserDecisions.
        try h.workspace.load()
        let io2 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let decisions2 = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, binding: { taskId, tab in
            guard let record = h.workspace.state.task(id: taskId)?.signalTask else { return .absent }
            if let q = io2.question(taskId, tab: tab) {
                return .bound(QuestionRounds.binding(task: taskId, stage: record.stage, ownership: record.ownership, question: q))
            }
            return io2.questionUnread(taskId, tab: tab) ? .unknown : .absent
        })
        // Before refreshTurns() validates the on-disk transcript after restart, the recovered report keeps
        // busy() true and holds OperatorUserDecisions as `.unknown` (preserved, not invalidated, not yet approvable).
        decisions2.refresh()
        #expect(io2.busy(id))
        #expect(io2.questionUnread(id, tab: "main"))
        #expect(io2.question(id, tab: "main") == nil)
        let unverifiedPresentation = try #require(decisions2.presentation(for: decisionKey))
        #expect(!unverifiedPresentation.canApprove)

        // Once refreshTurns() verifies the transcript anchor matches, the exact MCP question and approval binding unlock.
        await io2.refreshTurns()
        decisions2.refresh()
        #expect(!io2.questionUnread(id, tab: "main"))
        #expect(io2.question(id, tab: "main") == qBeforeRestart)
        let presentation = try #require(decisions2.presentation(for: decisionKey))
        #expect(presentation.canApprove)
        let readJSON = try await io2.read(try #require(h.workspace.state.task(id: id)))
        #expect(readJSON["workers"]?.arrayValue?.first?["lastMessage"] == .string(qBeforeRestart.message))

        // Approve the native decision and deliver via answer_worker -> SignalWorkerIO.message.
        presentation.respond(.approve)
        let oracle2 = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }, on: false)
        let rounds2 = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle2.consult,
                                     ports: .init(question: io2.question, deliver: { task, question, text in
                                         try await io2.message(task, text: text, tab: question.tab,
                                                               allowed: { io2.stillAnswering(task.id, question: question) })
                                     }), decisions: decisions2)
        let answered = try await rounds2.answer(task: id, proposal: "Cap at 3.", fromQuestion: decisionKey)
        #expect(answered["status"] == "answered")
        #expect(daemon.requests("session.deliver").count == 1)
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io2.question(id, tab: "main") == nil)
    }

    @Test func refusedDeliveryPreservesWorkerReportAndSettledReportClearsOnDirectUserInput() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .done, conversation: "conv-1")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })

        let report = WorkerReport(reportId: "wr-refuse-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-1", kind: .question, text: "Use strict mode?", fingerprint: "fp-refuse-1")
        #expect(await io.receiveReport(report))
        daemon.deliveries = [Delivery(result: .refused, reason: "busy", code: .prompt)]
        daemon.beforeReply = { [weak io] method in
            if method == "session.deliver" { await io?.refreshTurns() }
        }
        let task = try #require(h.workspace.state.task(id: id))
        await #expect(throws: ActionUnavailable.self) {
            try await io.message(task, text: "Yes.", tab: "main", allowed: { true })
        }
        // Zero bytes typed: persisted MCP report and question stay intact.
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.fingerprint == "fp-refuse-1")
        #expect(io.question(id, tab: "main")?.fingerprint == "fp-refuse-1")

        // Direct user input re-enters `.working` -> settled report clears; next turn falls back to transcript cleanly.
        live.sessions[0].state = .working
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io.question(id, tab: "main") == nil)

        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcript = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Question: Transcript fallback question?"}]}}"# + "\n"
        try transcript.write(to: folder.appendingPathComponent("conv-1.jsonl"), atomically: true, encoding: .utf8)
        live.sessions[0].state = .done
        await io.refreshTurns()
        #expect(io.question(id, tab: "main")?.text == "Question: Transcript fallback question?")
    }

    @Test func settledReportDropsWhenLaterTurnCompletesUnseenOrAcrossRestart() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcriptURL = folder.appendingPathComponent("conv-1.jsonl")

        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-1")]
        let io1 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-turn-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-1", kind: .question, text: "Use strict mode?", fingerprint: "fp-turn-1")
        #expect(await io1.receiveReport(report))

        // After calling worker_report, the worker writes its closing line and ends Turn 1.
        let turn1 = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Asked via worker_report."}]}}"# + "\n"
        try turn1.write(to: transcriptURL, atomically: true, encoding: .utf8)

        // Turn 1 settles: live session edge triggers onReportSettled, and refreshTurns anchors transcriptFingerprint.
        var settledNotifications = 0
        io1.onReportSettled = { settledNotifications += 1 }
        live.sessions[0].state = .done
        #expect(!io1.handleLiveSessionsChanged())
        #expect(settledNotifications == 1)
        await io1.refreshTurns()
        let saved = try #require(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"])
        #expect(saved.settled == true)
        #expect(saved.transcriptFingerprint != nil && saved.transcriptFingerprint != "")
        #expect(io1.question(id, tab: "main")?.fingerprint == "fp-turn-1")

        // Simulate the person answering directly in the worker tab and turn 2 finishing WITHOUT AiTerm observing `.working`
        // (either within a 60s window or while AiTerm was closed and restarted).
        let turn2 = turn1 + #"{"type":"assistant","message":{"content":[{"type":"text","text":"Done with turn 2."}]}}"# + "\n"
        try turn2.write(to: transcriptURL, atomically: true, encoding: .utf8)

        let io2 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        // Even before refreshTurns() runs, read() sees the newer transcript fingerprint and refuses to return the stale report.
        let earlyRead = try await io2.read(try #require(h.workspace.state.task(id: id)))
        #expect(earlyRead["workers"]?.arrayValue?.first?["lastMessage"] == .string("Done with turn 2."))

        // refreshTurns() drops the stale report, reads turn 2's transcript, and fires onTurn.
        var wakes: [UUID] = []
        io2.onTurn = { wakes.append($0) }
        await io2.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io2.question(id, tab: "main") == nil)
        #expect(wakes == [id])
        let lateRead = try await io2.read(try #require(h.workspace.state.task(id: id)))
        #expect(lateRead["workers"]?.arrayValue?.first?["lastMessage"] == .string("Done with turn 2."))
    }

    @Test func liveSessionTransitionToWorkingImmediatelyClearsSettledReport() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .done, conversation: "conv-1")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-live-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-1", kind: .question, text: "Continue?", fingerprint: "fp-live-1")
        #expect(await io.receiveReport(report))
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.settled == true)

        live.sessions[0].state = .working
        #expect(io.handleLiveSessionsChanged())
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io.question(id, tab: "main") == nil)
    }

    @Test func delayedSameTurnTranscriptFlushLocksAnchorWithoutDroppingReport() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcriptURL = folder.appendingPathComponent("conv-delay.jsonl")

        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-delay")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-delay-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-delay", kind: .question, text: "Ship option A?", fingerprint: "fp-delay-1")
        #expect(await io.receiveReport(report))

        // Turn ends BEFORE the closing assistant line flushes to the transcript file (as on Antigravity).
        live.sessions[0].state = .done
        await io.refreshTurns()
        let settledBeforeFlush = try #require(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"])
        #expect(settledBeforeFlush.settled == true)
        #expect(settledBeforeFlush.transcriptFingerprint == nil)
        #expect(io.question(id, tab: "main")?.fingerprint == "fp-delay-1")

        // The same turn's closing line now lands on disk: first change from baseline locks transcriptFingerprint and KEEPS the report!
        let closingLine = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Waiting for your answer."}]}}"# + "\n"
        try closingLine.write(to: transcriptURL, atomically: true, encoding: .utf8)
        await io.refreshTurns()
        let anchored = try #require(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"])
        #expect(anchored.transcriptFingerprint != nil && anchored.transcriptFingerprint != "")
        #expect(io.question(id, tab: "main")?.fingerprint == "fp-delay-1")
        let readAfterFlush = try await io.read(try #require(h.workspace.state.task(id: id)))
        #expect(readAfterFlush["workers"]?.arrayValue?.first?["lastMessage"] == .string("Question: Ship option A?"))

        // A second change (later turn without MCP reporting) now drops the report and reads the new reply.
        let turn2 = closingLine + #"{"type":"assistant","message":{"content":[{"type":"text","text":"Turn 2 complete."}]}}"# + "\n"
        try turn2.write(to: transcriptURL, atomically: true, encoding: .utf8)
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io.question(id, tab: "main") == nil)
        let readTurn2 = try await io.read(try #require(h.workspace.state.task(id: id)))
        #expect(readTurn2["workers"]?.arrayValue?.first?["lastMessage"] == .string("Turn 2 complete."))
    }

    @Test func unsettledReportSavedBeforeQuitIsDroppedOnRestart() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcriptURL = folder.appendingPathComponent("conv-quit.jsonl")

        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-quit")]
        let io1 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-quit-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-quit", kind: .question, text: "Old question?", fingerprint: "fp-quit-1")
        #expect(await io1.receiveReport(report))
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.settled == false)

        // AiTerm quits before the turn settles; while closed, the user answers and Turn 2 finishes without MCP reporting.
        let turn2 = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Offline turn 2 finished."}]}}"# + "\n"
        try turn2.write(to: transcriptURL, atomically: true, encoding: .utf8)
        live.sessions[0].state = .done

        let io2 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        #expect(io2.question(id, tab: "main") == nil)
        let earlyRead = try await io2.read(try #require(h.workspace.state.task(id: id)))
        #expect(earlyRead["workers"]?.arrayValue?.first?["lastMessage"] == .string("Offline turn 2 finished."))
        await io2.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io2.question(id, tab: "main") == nil)
    }

    @Test func uncorroboratedAntigravityDaemonRestartPreservesSettledReport() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.agent = .agy } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }

        var corroborated = SessionInfo.make("agy-s", window: "w", task: id, agent: .agy, state: .done, conversation: "agy-conv")
        corroborated.contextPercent = 12
        live.sessions = [corroborated]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-agy-1", sessionId: "agy-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "agy-conv", kind: .question, text: "Approve migration?", fingerprint: "fp-agy-1")
        #expect(await io.receiveReport(report))
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.settled == true)

        // Daemon restarts and re-adopts the Antigravity tab before its first /statusline/agy post (uncorroborated).
        live.sessions = [SessionInfo.make("agy-s", window: "w", task: id, agent: .agy, state: .done, conversation: nil)]
        #expect(live.sessions[0].isUncorroborated)
        #expect(!io.handleLiveSessionsChanged())
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.fingerprint == "fp-agy-1")

        // Corroboration arrives with the same conversation still idle: exact report and binding survive.
        corroborated.contextPercent = 14
        live.sessions = [corroborated]
        #expect(!io.handleLiveSessionsChanged())
        await io.refreshTurns()
        #expect(io.question(id, tab: "main")?.fingerprint == "fp-agy-1")
    }

    @Test func receiveReportReadsPreExistingOnDiskTranscriptSoDelayedFlushDoesNotDropReport() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcriptURL = folder.appendingPathComponent("conv-resumed.jsonl")
        // Transcript ALREADY holds an earlier reply (or mid-turn assistant text) before this SignalWorkerIO ever ran.
        let priorReply = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Earlier reply before restart."}]}}"# + "\n"
        try priorReply.write(to: transcriptURL, atomically: true, encoding: .utf8)

        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-resumed")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-resumed-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-resumed", kind: .question, text: "Proceed with cleanup?", fingerprint: "fp-resumed-1")
        #expect(await io.receiveReport(report))

        // Turn ends BEFORE the closing line flushes: observed == priorReply == baseline, so transcriptFingerprint stays nil.
        live.sessions[0].state = .done
        await io.refreshTurns()
        let settledBeforeFlush = try #require(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"])
        #expect(settledBeforeFlush.settled == true)
        #expect(settledBeforeFlush.baselineTranscriptFingerprint != "")
        #expect(settledBeforeFlush.transcriptFingerprint == nil)
        #expect(io.question(id, tab: "main")?.fingerprint == "fp-resumed-1")

        // Delayed closing line lands on disk: first change past priorReply locks transcriptFingerprint and KEEPS the report!
        let withClosing = priorReply + #"{"type":"assistant","message":{"content":[{"type":"text","text":"Waiting for answer."}]}}"# + "\n"
        try withClosing.write(to: transcriptURL, atomically: true, encoding: .utf8)
        await io.refreshTurns()
        let locked = try #require(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"])
        #expect(locked.transcriptFingerprint != nil && locked.transcriptFingerprint != locked.baselineTranscriptFingerprint)
        #expect(io.question(id, tab: "main")?.fingerprint == "fp-resumed-1")

        // A later turn's transcript reply now drops the settled report.
        let withNextTurn = withClosing + #"{"type":"assistant","message":{"content":[{"type":"text","text":"Next turn done."}]}}"# + "\n"
        try withNextTurn.write(to: transcriptURL, atomically: true, encoding: .utf8)
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io.question(id, tab: "main") == nil)
    }

    @Test func obsoleteDecisionAfterOfflineTurnIsNeverApprovableBeforeValidation() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcriptURL = folder.appendingPathComponent("conv-offline.jsonl")

        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-offline")]
        let io1 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-offline-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-offline", kind: .question, text: "Deploy now?", fingerprint: "fp-offline-1")
        #expect(await io1.receiveReport(report))
        let closing = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Waiting on answer."}]}}"# + "\n"
        try closing.write(to: transcriptURL, atomically: true, encoding: .utf8)
        live.sessions[0].state = .done
        await io1.refreshTurns()

        let decisions1 = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, binding: { taskId, tab in
            guard let record = h.workspace.state.task(id: taskId)?.signalTask else { return .absent }
            if let q = io1.question(taskId, tab: tab) {
                return .bound(QuestionRounds.binding(task: taskId, stage: record.stage, ownership: record.ownership, question: q))
            }
            return io1.questionUnread(taskId, tab: tab) ? .unknown : .absent
        })
        let oracle1 = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }, on: false)
        let rounds1 = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle1.consult,
                                     ports: .init(question: io1.question, deliver: { _, _, _ in }), decisions: decisions1)
        let referred = try await rounds1.answer(task: id, proposal: "Yes, deploy.")
        let decisionKey = try #require(referred["questionKey"]?.stringValue)

        // While AiTerm is closed, the user answers directly in the tab and Turn 2 finishes without MCP reporting.
        try (closing + #"{"type":"assistant","message":{"content":[{"type":"text","text":"Deployed."}]}}"# + "\n")
            .write(to: transcriptURL, atomically: true, encoding: .utf8)

        // AiTerm restarts: on initial sessions.snapshot (before refreshTurns), the obsolete decision MUST NOT be approvable.
        let io2 = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                 daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let decisions2 = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, binding: { taskId, tab in
            guard let record = h.workspace.state.task(id: taskId)?.signalTask else { return .absent }
            if let q = io2.question(taskId, tab: tab) {
                return .bound(QuestionRounds.binding(task: taskId, stage: record.stage, ownership: record.ownership, question: q))
            }
            return io2.questionUnread(taskId, tab: tab) ? .unknown : .absent
        })
        decisions2.refresh()
        #expect(io2.question(id, tab: "main") == nil)
        #expect(io2.questionUnread(id, tab: "main"))
        let beforeValidation = try #require(decisions2.presentation(for: decisionKey))
        #expect(beforeValidation.decision.state == .pending && !beforeValidation.canApprove)

        // First refreshTurns validates the transcript, drops the stale report, and invalidates the obsolete decision.
        await io2.refreshTurns()
        decisions2.refresh()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        let afterValidation = try #require(decisions2.presentation(for: decisionKey))
        #expect(afterValidation.decision.state == .invalidated && !afterValidation.canApprove)
    }

    @Test func liveTurnEndMarksReportSettledSynchronouslySoImmediateWorkingClearsItEvenIfReconcileIsBusy() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcriptURL = folder.appendingPathComponent("conv-busy.jsonl")

        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-busy")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-busy-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-busy", kind: .question, text: "Use cache?", fingerprint: "fp-busy-1")
        #expect(await io.receiveReport(report))
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.settled == false)

        // Turn 1 ends while reconcile() is busy (refreshTurns does NOT run): handleLiveSessionsChanged marks settled=true synchronously!
        live.sessions[0].state = .done
        #expect(!io.handleLiveSessionsChanged())
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.settled == true)

        // User replies immediately in the tab before reconcile runs: .working clears the settled report right away.
        live.sessions[0].state = .working
        #expect(io.handleLiveSessionsChanged())
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)

        // Turn 2 finishes without MCP reporting: refreshTurns reads Turn 2's transcript and never resurrects Turn 1's question.
        try (#"{"type":"assistant","message":{"content":[{"type":"text","text":"Cache disabled per user."}]}}"# + "\n")
            .write(to: transcriptURL, atomically: true, encoding: .utf8)
        live.sessions[0].state = .done
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io.question(id, tab: "main") == nil)
        let readJSON = try await io.read(try #require(h.workspace.state.task(id: id)))
        #expect(readJSON["workers"]?.arrayValue?.first?["lastMessage"] == .string("Cache disabled per user."))
    }

    @Test(arguments: [false, true])
    func inFlightReceiveReportIsDroppedWhenTurnEndsAndRestartsDuringAwait(reconnect: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-race")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-race-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-race", kind: .question, text: "Old turn question?", fingerprint: "fp-race-1")

        // Deterministically interleave Turn 1 ending (`.done`) and Turn 2 starting (`.working`) while
        // receiveReport's background transcript read is in flight.
        let accepted = await io.receiveReport(report) {
            live.sessions[0].state = .done
            _ = io.handleLiveSessionsChanged()
            live.sessions[0].state = .working
            _ = io.handleLiveSessionsChanged()
            if reconnect {
                // A reconnect must not reset the turn boundary the read already crossed.
                let sessions = live.sessions
                live.sessions = []
                _ = io.handleLiveSessionsChanged()
                live.sessions = sessions
                _ = io.handleLiveSessionsChanged()
            }
        }

        #expect(!accepted)
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        #expect(io.question(id, tab: "main") == nil)
    }

    @Test(arguments: [false, true])
    func anUnlabelledReportCannotFollowTheTabIntoAnotherConversation(switchBack: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        live.sessions = [SessionInfo.make("worker", window: "w", task: id, state: .done, conversation: "first")]
        let report = WorkerReport(reportId: "wr-switch", sessionId: "worker", taskId: id.uuidString,
                                  kind: .question, text: "Old question?", fingerprint: "fp-switch")
        let accepted = await io.receiveReport(report) {
            live.sessions[0].conversationId = "second"
            if switchBack {
                _ = io.handleLiveSessionsChanged()
                live.sessions[0].conversationId = "first"
                _ = io.handleLiveSessionsChanged()
            }
        }
        #expect(!accepted)
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports == nil)
        let current = WorkerReport(reportId: "wr-current", sessionId: "worker", taskId: id.uuidString,
                                   kind: .question, text: "Current question?", fingerprint: "fp-current")
        #expect(await io.receiveReport(current))
    }

    @Test func supersededConcurrentReportCompletionCannotOverwriteNewerQuestion() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .done, conversation: "conv-order")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })

        let earlierSummary = WorkerReport(reportId: "wr-ord-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                          conversationId: "conv-order", kind: .summary, text: "Drafted changes.", fingerprint: "fp-ord-1")
        let newerQuestion = WorkerReport(reportId: "wr-ord-2", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                         conversationId: "conv-order", kind: .question, text: "Run migrations?", fingerprint: "fp-ord-2")

        // Earlier summary starts ingesting; before its background read finishes, the newer question arrives and records.
        let summaryAccepted = await io.receiveReport(earlierSummary) {
            #expect(await io.receiveReport(newerQuestion))
        }

        // Reversed completion order MUST reject the superseded summary and preserve the newer question.
        #expect(!summaryAccepted)
        #expect(h.workspace.state.task(id: id)?.signalTask?.workerReports?["main"]?.reportId == "wr-ord-2")
        #expect(io.question(id, tab: "main")?.fingerprint == "fp-ord-2")
    }

    /// When a worker launch opens a window/tab whose command fails to type (`commandError != nil`), any
    /// `merge.handBackOwed` cleared by `saving` must be restored so the next resume still delivers the carry-on line.
    @Test func aFailedWorkerCommandLaunchRestoresOwedMergeHandBack() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalItem(id) { task in
            task.signalTask?.phase = .launching
            var merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
            merge.accepted = true; merge.commit = "m1abcdef9"; merge.handBackOwed = true
            task.signalTask?.merge = merge
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        daemon.commandErrors["window.createTask"] = "The session ended before the command was typed."
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        var failure: String?
        do {
            _ = try await io.launch(task, prompt: "AiTerm merged !7 at m1abcde; carry on.", saving: {
                if $0.merge?.accepted == true { $0.merge?.handBackOwed = false }
            })
        } catch let error as ActionUnavailable {
            failure = error.message
        }
        #expect(failure == "The session ended before the command was typed.")
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true,
                "failed command typing must restore handBackOwed so the carry-on line is not lost")
    }

    /// If a `commandError` (such as a `send_text` acknowledgement timeout) leaves a worker actually running,
    /// `recoverLaunches()` adopts that worker and clears the restored `handBackOwed` so the carry-on line is never sent twice.
    @Test func adoptedWorkerAfterCommandErrorClearsRestoredHandBackOwed() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        let at = world.now
        world.state.updateSignalItem(id) { task in
            task.signalTask?.phase = .launching
            task.signalTask?.launch = LaunchAttempt(number: 1, requestedAt: at, workerPending: true)
            var merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
            merge.accepted = true; merge.commit = "m1abcdef9"; merge.handBackOwed = true
            task.signalTask?.merge = merge
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        daemon.commandErrors["window.createTask"] = "Timed out waiting for iTerm2."
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        _ = try? await io.launch(task, prompt: "AiTerm merged !7 at m1abcde; carry on.", saving: {
            if $0.merge?.accepted == true { $0.merge?.handBackOwed = false }
        })
        // StageRunner blocks the task on launch failure while keeping launch.workerPending == true.
        h.workspace.mutate { $0.updateSignalTask(id) { record in
            record = (try? SignalTransitions.apply(.launchFailed("Timed out waiting for iTerm2."), to: record, at: world.now)) ?? record
        } }
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true)

        // The worker actually started despite the commandError timeout -> recoverLaunches adopts it and clears handBackOwed.
        live.sessions = [SessionInfo.make("worker-adopted", window: "reopened", task: id, agent: .claude, state: .working)]
        io.recoverLaunches()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .working)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == false,
                "adopting a started worker must clear handBackOwed so RequestWatch never sends the carry-on line twice")
    }

    /// When `createTab` fails before typing anything (e.g. daemon returns `not_found` because the remaining window closed),
    /// `merge.handBackOwed` cleared by `saving` must be restored so the next resume still sends the carry-on line.
    @Test func aPreSendNotFoundTabLaunchErrorRestoresOwedMergeHandBack() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        let at = world.now
        world.state.updateSignalItem(id) { task in
            task.windowId = "w-existing"
            task.signalTask?.phase = .launching
            task.signalTask?.launch = LaunchAttempt(number: 1, requestedAt: at, workerPending: true)
            var merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
            merge.accepted = true; merge.commit = "m1abcdef9"; merge.handBackOwed = true
            task.signalTask?.merge = merge
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(id) { $0.worktreePath = h.folder.path } }
        let live = LiveSessions(workspace: h.workspace), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        // Another live tab makes `opensWindow` choose `createTab`, which then fails with `.notFound` as the window closes.
        live.sessions = [SessionInfo.make("helper-s", window: "w-existing", task: id, agent: .claude, state: .done, tabKey: "helper")]
        let daemon = RecordingDaemon(failing: ["tab.create": .notFound])
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let task = try #require(h.workspace.state.task(id: id))
        var caught: DaemonError?
        do {
            _ = try await io.launch(task, prompt: "AiTerm merged !7 at m1abcde; carry on.", saving: {
                if $0.merge?.accepted == true { $0.merge?.handBackOwed = false }
            })
        } catch let error as DaemonError {
            caught = error
        }
        #expect(caught?.code == .notFound)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true,
                "definite pre-send not_found refusal must restore handBackOwed")
        #expect(h.workspace.state.task(id: id)?.signalTask?.launch?.workerPending == false,
                "definite pre-send refusal must clear workerPending so a promptless manual reopen cannot be adopted")

        // Even if the stage blocks and the user manually reopens the worker with an empty prompt, recoverLaunches()
        // must NOT adopt it or clear handBackOwed.
        h.workspace.mutate { $0.updateSignalTask(id) { record in
            record = (try? SignalTransitions.apply(.launchFailed("The iTerm2 window or tab is already gone."), to: record, at: world.now)) ?? record
        } }
        live.sessions = [SessionInfo.make("manual-reopen", window: "w-manual", task: id, agent: .claude, state: .done)]
        io.recoverLaunches()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .blocked)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true)
    }

    @Test func backgroundJobCompletionReadsTranscriptBeforeWakeAndPreventsDuplicateWakes() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("prod-approval-bg.jsonl")
        func writeReply(_ text: String) throws {
            let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(text)]]]]
            try (line.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        // Pre-send baseline is captured BEFORE the merge hand-back / new turn begins.
        try writeReply("Pre-merge checks complete and pipeline is green.")
        let preSendBaseline = try #require(WorkerTranscript.lastReply(in: file, agent: .claude)?.fingerprint)
        h.workspace.mutate { $0.updateSignalTask(id) {
            $0.pendingReplies = ["main": SignalWorkerReply(at: world.now, fingerprint: preSendBaseline)]
        } }
        var worker = OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "prod-approval-bg")
        worker.work = [WorkItem(kind: .shell, text: "watch-pipeline.sh", holdsTurn: true)]
        live.sessions = [worker]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []
        var questionSeenAtWake: QuestionRounds.Question?
        io.onTurn = { taskId in
            wakes.append(taskId)
            questionSeenAtWake = io.question(taskId, tab: "main")
        }
        // Interim progress message lands while the background watcher holds the turn: must NOT clear pendingReplies or wake early.
        try writeReply("Main pipeline 90412 has started, and a background watcher is waiting.")
        await io.refreshTurns()
        #expect(wakes.isEmpty && io.question(id, tab: "main") == nil, "A running background job holds the turn.")
        #expect(h.workspace.state.task(id: id)?.signalTask?.pendingReplies?["main"] != nil)

        // Final production-approval paragraph lands and background watcher completes: clears pendingReplies, detects question BEFORE onTurn, wakes once.
        let prompt = """
        Should I play `13. Configure` (production) for all six sites in pipeline 90412? `14. Tag`, `15. Deploy` and `16. Clear cache` then run on their own, and I'll check each production host afterwards.
        """
        try writeReply("All three pipeline watchers have finished and no processes are running.\n\n" + prompt)
        live.sessions[0].work = []
        await io.refreshTurns()
        #expect(wakes == [id], "Ended live work and new transcript must produce a single wake, not two.")
        #expect(questionSeenAtWake?.text == prompt, "Question must already be populated when onTurn wakes the Operator.")
        #expect(h.workspace.state.task(id: id)?.signalTask?.pendingReplies == nil)
        #expect(io.questionStatus(id, tab: "main") == .waiting)

        // Subsequent ticks must not duplicate the wake.
        await io.refreshTurns()
        await io.refreshTurns()
        #expect(wakes == [id])
    }

    @Test func flushRetryIsBoundedToFlushGraceWindowAndDoesNotLoopForOpeningGrace() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let clock = TestClock(world.now); ports.clock.now = { clock.now }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("flush-bound.jsonl")
        let oldLine: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": "Old turn."]]]]
        try (oldLine.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)
        let baseline = try #require(WorkerTranscript.lastReply(in: file, agent: .claude)?.fingerprint)
        h.workspace.mutate { $0.updateSignalTask(id) {
            $0.pendingReplies = ["main": SignalWorkerReply(at: world.now, fingerprint: baseline)]
        } }
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "flush-bound")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var retryCount = 0
        io.onFlushRetry = { retryCount += 1 }
        await io.refreshTurns()
        #expect(retryCount == 1, "Initial idle observation inside flush grace schedules a retry.")

        // Once the 2 s flush grace passes (long before 180 s openingGrace), retries stop and leave it to the minute tick.
        clock.advance(by: 3)
        await io.refreshTurns()
        #expect(retryCount == 1, "Past flush grace, onFlushRetry must not keep looping.")
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .working)
    }

    @Test func liveEdgeDebounceDefersRefreshTurnsInsideWindowThenReadsAfterWindow() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let clock = TestClock(world.now); ports.clock.now = { clock.now }
        ports.workerEdgeDelay = .milliseconds(350)
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("debounce-edge.jsonl")
        func writeTurn(_ text: String) throws {
            let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(text)]]]]
            try (line.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        try writeTurn("Working on checks...")
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .working, conversation: "debounce-edge")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []
        var flushRetries = 0
        io.onTurn = { wakes.append($0) }
        io.onFlushRetry = { flushRetries += 1 }
        _ = io.handleLiveSessionsChanged()

        // Worker transitions to idle before the final question has flushed to disk.
        live.sessions[0].state = .done
        _ = io.handleLiveSessionsChanged()

        // An early reconcile 100 ms after the Stop hook (inside the 350 ms debounce window) defers reading.
        clock.advance(by: 0.1)
        await io.refreshTurns()
        #expect(wakes.isEmpty && flushRetries == 1, "Refresh inside workerEdgeDelay must defer reading interim text.")

        // Final question flushes to disk, then reconcile runs after the 350 ms window elapses.
        try writeTurn("Should I deploy to production? All checks passed.")
        clock.advance(by: 0.3)
        await io.refreshTurns()
        #expect(wakes == [id])
        #expect(io.question(id, tab: "main")?.text == "Should I deploy to production? All checks passed.")
    }

    @Test func unkeyedCompanionTabDoesNotInheritMainWorkersQuestionStatusInDigest() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let primary = SessionInfo.make("primary", window: "w", tabIndex: 0, task: id, state: .done, conversation: "conv-1")
        var companion = SessionInfo.make("companion", window: "w", tabIndex: 1, task: id, state: .working, conversation: "conv-2")
        companion.agent = .codex
        let digest = OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: false,
                                    sessions: [primary, companion],
                                    workerQuestionStatus: { taskId, tab in (taskId == id && tab == "main") ? .waiting : nil })
        let primaryLine = try #require(digest.workers.first { $0.session == "primary" })
        let companionLine = try #require(digest.workers.first { $0.session == "companion" })
        #expect(primaryLine.questionStatus == .waiting)
        #expect(companionLine.questionStatus == nil)
    }

    @Test func overduePendingReplyGetsFlushGraceThenBlocksAndWakesOperator() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let clock = TestClock(world.now); ports.clock.now = { clock.now }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("long-turn.jsonl")
        let oldLine: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": "Previous turn."]]]]
        try (oldLine.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)
        let baseline = try #require(WorkerTranscript.lastReply(in: file, agent: .claude)?.fingerprint)
        h.workspace.mutate { $0.updateSignalTask(id) {
            $0.pendingReplies = ["main": SignalWorkerReply(at: world.now, fingerprint: baseline)]
        } }
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .working, conversation: "long-turn")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var blockedWakes: [UUID] = []
        io.onBlocked = { blockedWakes.append($0) }
        await io.refreshTurns()

        // Worker runs longer than openingGrace (180s), then goes idle before its transcript flushes: first idle read must NOT block immediately.
        clock.advance(by: OperatorTiming.openingGrace + 30)
        live.sessions[0].state = .done
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .working, "Flush grace protects a long-running worker's lagging transcript.")
        #expect(blockedWakes.isEmpty)

        // Once flush grace also elapses with still no new reply, stage blocks AND wakes the Operator via onBlocked.
        clock.advance(by: 3)
        await io.refreshTurns()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .blocked)
        #expect(blockedWakes == [id])
    }

    @Test func midTurnStructuredReportWakesOnlyOnceWhenTurnSettles() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [SessionInfo.make("worker-s", window: "w", task: id, state: .working, conversation: "conv-mid")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        var wakes: [UUID] = []
        io.onTurn = { wakes.append($0) }
        _ = io.handleLiveSessionsChanged()

        let report = WorkerReport(reportId: "wr-mid-1", sessionId: "worker-s", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-mid", kind: .question, text: "Deploy all six sites?", fingerprint: "fp-mid-1")
        #expect(await io.receiveReport(report))
        #expect(wakes.isEmpty, "Unsettled mid-turn report must not wake the Operator before the worker is answerable.")

        live.sessions[0].state = .done
        _ = io.handleLiveSessionsChanged()
        #expect(wakes == [id])

        // Follow-up refreshTurns anchors/verifies the settled report without duplicating the wake.
        await io.refreshTurns()
        #expect(wakes == [id])
    }

    @Test func readTaskOmitsWaitingQuestionStatusWhilePendingReplyAwaitsWorkerTurn() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": "Question: Deploy now?"]]]]
        try (line.canonicalJSON() + "\n").write(to: folder.appendingPathComponent("answered.jsonl"), atomically: true, encoding: .utf8)
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "answered")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        await io.refreshTurns()
        let taskBefore = try #require(h.workspace.state.task(id: id))
        let readBefore = try await io.read(taskBefore)
        #expect(readBefore["workers"]?.arrayValue?.first?["questionStatus"] == "waiting")

        try await io.message(taskBefore, text: "Yes, deploy.", tab: "main", allowed: { true })
        let taskAfter = try #require(h.workspace.state.task(id: id))
        let readAfter = try await io.read(taskAfter)
        #expect(readAfter["workers"]?.arrayValue?.first?["questionStatus"] == nil, "Answered question with pendingReply must not report waiting in read_task.")
    }

    @Test func suspectedMissedQuestionSurfacesForInspectionWithoutBindingAnswerWorker() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = "All six acc hosts passed.\n\nProduction is next and needs your approval before I play `13. Configure`."
        let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(text)]]]]
        try (line.canonicalJSON() + "\n").write(to: folder.appendingPathComponent("suspected.jsonl"), atomically: true, encoding: .utf8)
        live.sessions = [OperatorServiceFixtures.session("worker", tag: id, state: .done, conversation: "suspected")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        await io.refreshTurns()
        #expect(io.question(id, tab: "main") == nil, "Uncertain wording does not bind answer_worker.")
        #expect(io.suspectedQuestion(id, tab: "main")?.contains("needs your approval") == true)
        #expect(io.questionStatus(id, tab: "main") == .suspected)
        let task = try #require(h.workspace.state.task(id: id))
        let readJSON = try await io.read(task)
        let workerEntry = try #require(readJSON["workers"]?.arrayValue?.first)
        #expect(workerEntry["questionStatus"] == "suspected")
        #expect(workerEntry["suspectedQuestion"]?.stringValue?.contains("needs your approval") == true)
    }

    @Test func structuredWorkerReportQuestionRemainsAuthoritativeEvenWithQuotedOrMarkdownText() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [SessionInfo.make("worker-q", window: "w", task: id, state: .done, conversation: "conv-auth")]
        let io = SignalWorkerIO(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) })
        let report = WorkerReport(reportId: "wr-auth-1", sessionId: "worker-q", taskId: id.uuidString, tabKey: nil,
                                  conversationId: "conv-auth", kind: .question,
                                  text: "> Should I play `13. Configure` (production)? `14. Tag` runs on its own.",
                                  choices: ["Play all six sites", "Hold production"], fingerprint: "fp-auth-1")
        #expect(await io.receiveReport(report))
        let q = try #require(io.question(id, tab: "main"))
        #expect(q.fingerprint == "fp-auth-1")
        #expect(q.text.hasPrefix("Question: "))
        #expect(io.questionStatus(id, tab: "main") == .waiting)

        // Backtick-wrapped Question: text inside structured worker_report must still keep Question: authority.
        let backtickReport = WorkerReport(reportId: "wr-auth-2", sessionId: "worker-q", taskId: id.uuidString, tabKey: nil,
                                          conversationId: "conv-auth", kind: .question,
                                          text: "`Question: Should I deploy?`", fingerprint: "fp-auth-2")
        #expect(await io.receiveReport(backtickReport))
        let q2 = try #require(io.question(id, tab: "main"))
        #expect(q2.fingerprint == "fp-auth-2" && q2.text.hasPrefix("Question: "))
        #expect(io.questionStatus(id, tab: "main") == .waiting)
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
