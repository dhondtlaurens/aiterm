import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// A wake goes out as soon as the Operator's chat can take it: at once when it is idle, at its turn end when it is busy.
/// The minute tick only retries. No `PollLoop` runs here (`automatic: false`), and no test calls `reconcile()` before
/// it expects a wake.
@MainActor @Suite struct OperatorWakeDeliveryTests {
    /// The rig's clock, moved by a test.
    final class Now: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_790_000_000) }

    @MainActor final class Rig {
        let h: SignalHarness, session: OperatorSession
        let live: LiveSessions, daemon = RecordingDaemon(), ports: OperatorPorts, root: SignalOperatorController
        let now = Now()
        init(state: SessionState = .done) async throws {
            var world = SignalWorld()
            now.date = world.now
            var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
            session.session = "operator"
            // An unanswered question about the workload keeps the Operator's work open.
            session.questions = [.init(id: "ordinary", task: nil, text: "Which summary?", openedAt: world.now)]
            world.state.operatorSession = session
            self.session = session
            h = try SignalHarness(world)
            live = LiveSessions(workspace: h.workspace)
            var ports = OperatorPorts.scratch()
            ports.clock = OperatorClock(now: { [now] in now.date })
            self.ports = ports
            live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: state,
                                                             conversation: "operator-conversation")]
            root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                daemon: { [daemon] in daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
            root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        }
        func cleanUp() { root.stop(); h.cleanUp(); try? FileManager.default.removeItem(at: ports.home) }
        var wakes: [RecordingDaemon.Request] { daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool == true } }
        func request(_ tool: String, _ arguments: JSONValue) -> OperatorRequest {
            .init(requestId: UUID().uuidString, operatorId: session.id.uuidString, tool: tool, arguments: arguments, generation: session.generation)
        }
        /// A shell referral, saved as the gate would, which the person then approves.
        func approveAReferral(_ command: String = "./inspect") throws {
            let before = root.waker.state
            let pending = try root.userDecisions.check(.shell(command: command, directory: h.folder.path, reason: "Review."))
            #expect(root.waker.state == before, "the Operator's own referral does not wake it")
            try #require(root.userDecisions.presentation(for: pending.decision.id)).respond(.approve)
        }
        func setOperatorState(_ state: SessionState) { live.sessions[0].state = state }
        func toolsConnected(generation: Int? = nil, operatorId: UUID? = nil) {
            root.handle(.operatorConnected(.init(operatorId: (operatorId ?? session.id).uuidString, generation: generation ?? session.generation)))
        }
    }

    /// Claude takes its first turn before its MCP servers connect: a wake typed into a just-launched chat, fresh or resumed,
    /// would find no run_status. It goes out when the helper says the chat listed its tools.
    @Test func aJustLaunchedChatTakesNoWakeUntilItsToolsConnect() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.root.waker.launching(generation: r.session.generation, fresh: false)
        r.root.waker.wake(.settingsChanged, id: r.session.id)
        await r.ports.work.settled()
        #expect(r.wakes.isEmpty && r.root.waker.state == .pending(.settingsChanged, r.session.id))
        r.toolsConnected()
        await r.ports.work.settled()
        #expect(r.wakes.count == 1 && r.root.waker.state == .none)
    }

    @Test func anotherChatsToolsConnectingReleasesNothing() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.root.waker.launching(generation: r.session.generation, fresh: false)
        r.root.waker.wake(.settingsChanged, id: r.session.id)
        r.toolsConnected(generation: r.session.generation - 1)
        r.toolsConnected(operatorId: UUID())
        await r.ports.work.settled()
        #expect(r.wakes.isEmpty && r.root.waker.waitsForTools)
    }

    /// A lost event (the helper restarted in those seconds) never strands the chat: after the wait the wake is typed anyway.
    @Test func afterTheWaitTheWakeIsTypedWithoutTheEvent() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.root.waker.launching(generation: r.session.generation, fresh: false)
        r.root.waker.wake(.settingsChanged, id: r.session.id)
        r.now.date += OperatorTiming.toolsConnectWait - 1
        await r.root.reconcile(); await r.ports.work.settled()
        #expect(r.wakes.isEmpty)
        r.now.date += 1
        await r.root.reconcile(); await r.ports.work.settled()
        #expect(r.wakes.count == 1)
    }

    /// A fresh chat's first message is the chat_opened wake, typed once its tools connected.
    @Test func aFreshChatsFirstMessageIsTheChatOpenedWake() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.root.waker.launching(generation: r.session.generation, fresh: true)
        await r.ports.work.settled()
        #expect(r.wakes.isEmpty && r.root.waker.state == .pending(.chatOpened, r.session.id))
        r.toolsConnected()
        await r.ports.work.settled()
        let wake = try #require(r.wakes.last)
        #expect(r.wakes.count == 1 && wake.params["text"] as? String == "[AiTerm] chat_opened \(r.session.id.uuidString); call run_status")
    }

    /// A wake already pending asks for run_status too: it is the fresh chat's first message.
    @Test func aWakeAlreadyPendingIsAFreshChatsFirstMessage() async throws {
        let r = try await Rig(state: .working); defer { r.cleanUp() }
        r.root.waker.wake(.workerEnded, id: r.session.id)
        r.root.waker.launching(generation: r.session.generation, fresh: true)
        #expect(r.root.waker.state == .pending(.workerEnded, r.session.id))
    }

    @Test func approvingWithTheOperatorIdleWakesItAtOnce() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        #expect(r.wakes.isEmpty)
        try r.approveAReferral()
        await r.ports.work.settled()
        let wake = try #require(r.wakes.last)
        #expect(r.wakes.count == 1 && (wake.params["text"] as? String)?.contains("question_waiting") == true)
    }

    @Test func approvingWhileTheOperatorWorksWakesItAtItsTurnEnd() async throws {
        let r = try await Rig(state: .working); defer { r.cleanUp() }
        try r.approveAReferral()
        await r.ports.work.settled()
        #expect(r.wakes.isEmpty, "a busy Operator is not interrupted")
        r.setOperatorState(.done)
        await r.ports.work.settled()
        #expect(r.wakes.count == 1)
    }

    @Test func aWakeRefusedWhileThePersonTypedGoesOutWhenTheyApprove() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.daemon.deliveries = [Delivery(result: .refused, reason: "the person is typing", code: .typing),
                               Delivery(result: .delivered, reason: nil)]
        r.root.waker.wake(.settingsChanged, id: r.session.id)
        await r.ports.work.settled()
        #expect(r.wakes.count == 1 && r.root.waker.state == .pending(.settingsChanged, r.session.id))
        try r.approveAReferral()
        await r.ports.work.settled()
        #expect(r.wakes.count == 2 && r.root.waker.state == .none)
    }

    @Test func aRefusedWakeWaitsForTheNextTurnEndNotTheNextSessionEvent() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.daemon.deliveries = [Delivery(result: .refused, reason: "the person is typing", code: .typing)]
        r.root.waker.wake(.settingsChanged, id: r.session.id)
        await r.ports.work.settled()
        #expect(r.wakes.count == 1)
        for _ in 0..<3 { r.live.sessions = r.live.sessions; await r.ports.work.settled() }
        #expect(r.wakes.count == 1, "an idle tab's events retry nothing")
        r.setOperatorState(.working); await r.ports.work.settled()
        r.setOperatorState(.done); await r.ports.work.settled()
        #expect(r.wakes.count == 2)
    }

    @Test func noWakeIsTypedWhileITerm2sTabsAreUnknown() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.root.tabsKnown = false
        try r.approveAReferral()
        await r.ports.work.settled()
        #expect(r.daemon.requests("session.deliver").isEmpty && r.root.waker.unread)
    }

    @Test func anAttemptBetweenTicksThatFailsIsNotCounted() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.daemon.failing["session.deliver"] = .timeout
        r.root.waker.wake(.settingsChanged, id: r.session.id)
        await r.ports.work.settled()
        #expect(r.daemon.requests("session.deliver").count == 1 && r.root.waker.unread)
        #expect(r.root.log.issues.current.isEmpty, "only the tick's attempts count toward the Operator's issue")
        await r.root.reconcile(); await r.ports.work.settled()
        #expect(r.root.log.issues.current.count == 1, "the tick's attempt counts")
        r.daemon.failing = [:]
        r.root.waker.wake(.workerEnded, id: r.session.id)
        await r.ports.work.settled()
        #expect(r.root.log.issues.current.isEmpty && r.root.waker.state == .none, "a delivered attempt between ticks clears it")
    }

    @Test func theOperatorsOwnQuestionCallsDoNotWakeIt() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        #expect(await r.root.tools.respond(r.request("ask_you", ["text": "Which format?", "key": "ask"])).message == nil)
        #expect(!r.root.waker.unread)
        #expect(await r.root.tools.respond(r.request("resolve_question", ["question": "ordinary", "answer": "Brief.", "key": "answer"])).message == nil)
        #expect(await r.root.tools.respond(r.request("resolve_question", ["question": "ask", "answer": "Markdown.", "key": "answer-ask"])).message == nil)
        await r.ports.work.settled()
        #expect(!r.root.waker.unread && r.wakes.isEmpty)
    }

    /// The Operator dropping its own referral was told so by the reply: no wake, and no unreported record keeping an
    /// otherwise finished chat open.
    @Test func theOperatorWithdrawingItsOwnReferralLeavesNoWorkBehind() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        let pending = try r.root.userDecisions.check(.shell(command: "./inspect", directory: r.h.folder.path, reason: "Review."))
        #expect(await r.root.tools.respond(r.request("resolve_question", ["question": .string(pending.decision.id),
            "withdraw": "Another route.", "key": "withdraw"])).message == nil)
        #expect(await r.root.tools.respond(r.request("resolve_question", ["question": "ordinary", "answer": "Brief.", "key": "answer"])).message == nil)
        await r.ports.work.settled()
        #expect(r.wakes.isEmpty && !r.root.waker.unread)
        #expect(!r.h.workspace.state.operatorHasWork)
    }

    /// A wake raised inside a tick before its delivery step is that step's to deliver: a failed attempt there is not
    /// repeated the moment the tick ends.
    @Test func aWakeRaisedInsideATickBeforeItsDeliveryIsNotAttemptedAgainAfterIt() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        let pending = try r.root.userDecisions.check(.shell(command: "./inspect", directory: r.h.folder.path, reason: "Review."))
        r.daemon.failing["session.deliver"] = .timeout
        // Changed standing instructions, saved without the save notification: the tick's own refresh invalidates the
        // decision and wakes the Operator, before the tick delivers.
        var profile = OperatorProfile(model: "", reasoning: nil); profile.instructions = "Changed."
        r.ports.preferences.set(try JSONEncoder().encode(profile), forKey: OperatorProfileStore.key)
        await r.root.reconcile(); await r.ports.work.settled()
        #expect(r.root.userDecisions.decisions.first { $0.id == pending.decision.id }?.state == .invalidated)
        #expect(r.daemon.requests("session.deliver").count == 1, "the tick's own attempt, and no second one after it")
    }

    @Test func backgroundJobCompletionWakesIdleOperatorImmediatelyWithoutDuplicateWake() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("worker-bg-wake.jsonl")
        let prompt = "Should I play `13. Configure` (production) for all six sites in pipeline 90412? `14. Tag`, `15. Deploy` and `16. Clear cache` then run on their own, and I'll check each production host afterwards."
        let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(prompt)]]]]
        try (line.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)

        var worker = OperatorServiceFixtures.session("worker", window: "worker-window", tag: taskId, state: .done, conversation: "worker-bg-wake")
        worker.work = [WorkItem(kind: .shell, text: "watch-acc.sh", holdsTurn: true)]
        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            worker,
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        let wakesBefore = daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool == true }.count
        #expect(wakesBefore == 0, "Background job still holds the worker's turn.")

        // Background job completes: live session edge immediately reconciles, reads the question, and wakes the Operator without waiting for a tick.
        live.sessions[1].work = []
        await ports.work.settled()
        let wakesAfterEdge = daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool == true }
        #expect(wakesAfterEdge.count == 1)
        #expect(wakesAfterEdge.first?.params["text"] as? String == "[AiTerm] worker_ended \(taskId.uuidString); call run_status")
        #expect(root.native.question(taskId, tab: "main")?.text == prompt)

        // A subsequent minute-tick reconcile must not send a duplicate wake.
        await root.reconcile(); await ports.work.settled()
        let wakesAfterTick = daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool == true }
        #expect(wakesAfterTick.count == 1)
    }

    @Test func persistentUnsentInputRefusalSurfacesWakeIssueAndClearsOnRunStatus() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.daemon.deliveries = [Delivery(result: .refused, reason: "unsent text waits in its input", code: .unsentInput)]
        r.root.waker.wake(.workerEnded, id: r.session.id)
        await r.ports.work.settled()
        #expect(r.root.statusIssue == nil, "An initial uncounted refusal does not immediately alert.")
        // First counting tick gives grace; subsequent persistent counting ticks record failures toward statusIssue.
        await r.root.reconcile(); await r.ports.work.settled()
        #expect(r.root.statusIssue == nil)
        for _ in 0..<3 {
            await r.root.reconcile(); await r.ports.work.settled()
        }
        #expect(r.root.statusIssue?.contains("may have unsent input") == true)
        #expect(await r.root.tools.respond(r.request("run_status", [:])).message == nil)
        #expect(r.root.statusIssue == nil && !r.root.waker.unread)
    }

    @Test func workerTurnEndReconcilesDoNotCountTowardMinuteTickWakeFailures() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        daemon.deliveries = [Delivery(result: .refused, reason: "unsent text waits in its input", code: .unsentInput)]
        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: taskId, state: .working, conversation: nil),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }

        // Multiple worker turn-ends and incoming worker reports must not consume minute-tick wake failure counts.
        for index in 0..<4 {
            live.sessions[1].state = .working; await ports.work.settled()
            live.sessions[1].state = .done; await ports.work.settled()
            root.handle(.workerReport(WorkerReport(reportId: "wr-\(index)", sessionId: "worker", taskId: taskId.uuidString,
                                                   tabKey: nil, conversationId: nil, kind: .question,
                                                   text: "Deploy now?", fingerprint: "fp-\(index)")))
            await ports.work.settled()
        }
        #expect(root.statusIssue == nil && root.log.issues.current.isEmpty, "Only minute ticks count toward wake issues.")
    }

    @Test func mainWorkerEndingWhileExtraTabStillWorksWakesIdleOperatorImmediately() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        let now = world.now
        world.state.updateSignalTask(taskId) {
            $0.extraTabs = [ExtraTab(key: "review", agent: .claude, model: SignalWorld.agent.model,
                                     reasoning: SignalWorld.agent.reasoning, modelReason: "Review", brief: "Review.",
                                     launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now))]
        }
        var session = OperatorSession.open(createdAt: now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("main-sibling.jsonl")
        let questionText = "Should I deploy to production now? The MR is merged and acc is verified."
        let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(questionText)]]]]
        try (line.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)

        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            SessionInfo.make("main-worker", window: "worker-window", tabIndex: 0, task: taskId, state: .working, conversation: "main-sibling"),
            SessionInfo.make("extra-worker", window: "worker-window", tabIndex: 1, task: taskId, state: .working, conversation: "extra-conv",
                             tabKey: WorkerTab.daemonKey("review")),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        #expect(daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool == true }.isEmpty)

        // Main worker finishes with an unmarked question while extra review tab stays .working -> wakes immediately.
        live.sessions[1].state = .done
        await ports.work.settled()
        let wakes = daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool == true }
        #expect(wakes.count == 1)
        #expect(wakes.first?.params["text"] as? String == "[AiTerm] worker_ended \(taskId.uuidString); call run_status")
        #expect(root.native.question(taskId, tab: "main")?.text == questionText)
    }
}
