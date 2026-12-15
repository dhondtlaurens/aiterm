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
        #expect(r.root.statusIssue?.contains("Unsent text waits in the Operator's chat") == true)
        #expect(await r.root.tools.respond(r.request("run_status", [:])).message == nil)
        #expect(r.root.statusIssue == nil && !r.root.waker.unread)
    }

    @Test func unverifiedInputAfterReconnectSurfacesDistinctBlockerAndRecoversWhenCleared() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        var raised: [OperationIssue] = [], dropped = 0
        r.root.wakeIssueBanner = .init(raise: { raised.append($0) }, refresh: { raised.append($0) }, drop: { dropped += 1 })
        r.daemon.deliveries = [Delivery(result: .refused, reason: "its input could not be verified empty after reconnecting", code: .unsentInput)]
        r.root.waker.wake(.workerEnded, id: r.session.id)
        await r.ports.work.settled()
        for _ in 0..<4 {
            await r.root.reconcile(); await r.ports.work.settled()
        }
        #expect(r.root.statusIssue?.contains("could not be verified empty after reconnecting") == true)
        var noQuestions = r.h.workspace.state
        noQuestions.operatorSession?.questions = []
        let row = SignalOperatorRowValue.make(state: noQuestions, sessions: r.live.sessions, issue: r.root.statusIssue)
        #expect(row.line.text == "wake blocked · unverified input" && row.line.look == .issue && !row.needsYou)
        // When a real user question is also pending, it outranks the app issue while keeping `hasIssue` true.
        let withQuestion = SignalOperatorRowValue.make(state: r.h.workspace.state, sessions: r.live.sessions, issue: r.root.statusIssue)
        #expect(withQuestion.line.text == "waiting on you · 1" && withQuestion.needsYou && withQuestion.hasIssue)
        let banner = try #require(raised.last)
        #expect(banner.title == OperationIssue.operatorWakeTitle)
        #expect(banner.actions == [.openOperatorChat, .retryOperatorWake])

        // Once the screen verifies empty, Retry Wake delivers immediately and drops the banner without duplicates.
        r.daemon.deliveries = [Delivery(result: .delivered, reason: nil)]
        let beforeRetry = r.wakes.count
        await r.root.retryWake()
        await r.ports.work.settled()
        #expect(r.wakes.count == beforeRetry + 1)
        #expect(r.root.statusIssue == nil && r.root.waker.state == .none && dropped == 1)

        // Subsequent minute tick must not send a duplicate wake.
        await r.root.reconcile(); await r.ports.work.settled()
        #expect(r.wakes.count == beforeRetry + 1)
    }

    @Test func unreportedDialogRefusalSurfacesWakeBlockerInsteadOfSilentStarvation() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.daemon.deliveries = [Delivery(result: .refused, reason: "a startup prompt is open", code: .prompt)]
        r.root.waker.wake(.workerEnded, id: r.session.id)
        await r.ports.work.settled()
        for _ in 0..<4 {
            await r.root.reconcile(); await r.ports.work.settled()
        }
        #expect(r.root.statusIssue?.contains("A dialog is open") == true)
        var noQuestions = r.h.workspace.state
        noQuestions.operatorSession?.questions = []
        let row = SignalOperatorRowValue.make(state: noQuestions, sessions: r.live.sessions, issue: r.root.statusIssue)
        #expect(row.line.text == "wake blocked · dialog open" && row.line.look == .issue && !row.needsYou)
    }

    @Test func reconnectDeliversQueuedWakeAutomaticallyWithoutDuplicate() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        r.root.handle(.itermDisconnected)
        r.root.waker.wake(.workerEnded, id: r.session.id)
        await r.ports.work.settled()
        #expect(r.wakes.isEmpty && r.root.waker.unread)

        // Snapshot reconnect delivers the queued wake once.
        r.root.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: r.live.sessions, usage: .empty)))
        await r.ports.work.settled()
        #expect(r.wakes.count == 1 && r.root.waker.state == .none)

        // Following reconcile must not duplicate the wake.
        await r.root.reconcile(); await r.ports.work.settled()
        #expect(r.wakes.count == 1)
    }

    @Test func retryWakeDoesNotOverlapInFlightDelivery() async throws {
        let r = try await Rig(); defer { r.cleanUp() }
        let entered = TestLatch(), release = TestLatch()
        r.daemon.beforeReply = { method in
            guard method == "session.deliver" else { return }
            entered.signal()
            await release.wait()
        }
        r.root.waker.wake(.workerEnded, id: r.session.id)
        await entered.wait()
        // Concurrent manual retry while the first delivery is in flight must not start a second delivery.
        await r.root.retryWake()
        release.signal()
        await r.ports.work.settled()
        #expect(r.wakes.count == 1 && r.root.waker.state == .none)
    }

    @Test func delayedWorkerQuestionRemainsVisibleWhenWakeBlockedAndSeparatesAppIssueFromDecisions() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session

        let folder = try ScratchFolder.make("aiterm-wake-incident-"); defer { try? FileManager.default.removeItem(at: folder) }
        let operatorPorts = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: operatorPorts.home) }
        let store = StateStore(url: folder.appendingPathComponent("state.json"))
        let controller = AppController(store: store, preferences: .scratch(), operatorPorts: operatorPorts)
        try controller.workspace.load()
        defer { controller.shutdown() }
        controller.workspace.mutate { $0 = world.state }

        let transcriptDir = operatorPorts.harnessConfig.claude
            .directory(home: operatorPorts.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: transcriptDir, withIntermediateDirectories: true)
        let transcriptFile = transcriptDir.appendingPathComponent("worker-delayed-q.jsonl")
        let interimLine: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": "Checking staging deployment status."]]]]
        try (interimLine.canonicalJSON() + "\n").write(to: transcriptFile, atomically: true, encoding: .utf8)

        let daemon = RecordingDaemon()
        daemon.deliveries = [Delivery(result: .refused, reason: "unsent text waits in its input", code: .unsentInput)]
        controller.helper.setDaemonClient(daemon)
        controller.live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: taskId, state: .done, conversation: "worker-delayed-q"),
        ]
        controller.signalController.sourceRegistrations = { _ in [] }
        controller.signalController.tabsKnown = true
        controller.signalController.start()
        await controller.signalController.ports.work.settled()
        await eventually(describing: "initial reconcile settled") { !controller.signalController.reconciling }

        // First reconcile reads interim line (no question yet).
        await controller.signalController.reconcile()
        await controller.signalController.ports.work.settled()
        #expect(controller.signalController.native.detectedWorkerQuestions().isEmpty)

        // Delayed production approval question flushes to disk while Operator chat holds a draft.
        let prodQuestion = "Question: May I deploy the release build to production?"
        let questionLine: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(prodQuestion)]]]]
        try (interimLine.canonicalJSON() + "\n" + questionLine.canonicalJSON() + "\n").write(to: transcriptFile, atomically: true, encoding: .utf8)

        for _ in 0..<4 {
            await controller.signalController.reconcile()
            await controller.signalController.ports.work.settled()
        }
        controller.rows.refresh()

        // 1. Native approval requirements preserved: run_status shows questionStatus=waiting, waitingOnYou=0, no auto-created decisions.
        let digest = OperatorDigest(state: controller.state, at: world.now, oracleOn: true,
                                    sessions: controller.live.sessions, issues: controller.signalController.log.issues.current,
                                    workerQuestionStatus: { controller.signalController.native.questionStatus($0, tab: $1) })
        #expect(digest.workers.first { $0.task == taskId }?.questionStatus == .waiting)
        #expect(digest.waitingOnYou == 0 && digest.userDecisions.isEmpty && digest.questions.isEmpty)

        // 2. App issue is distinguished from pending user decisions in sidebar & attention counters.
        #expect(controller.rows.signalOperator.line.text == "wake blocked · unsent input")
        #expect(controller.rows.signalOperator.line.look == .issue)
        #expect(controller.rows.signalOperator.hasIssue && !controller.rows.signalOperator.needsYou)
        #expect(controller.rows.operatorHeading.waitingDecisions == 0)
        #expect(controller.rows.operatorHeading.operatorIssue != nil)
        #expect(controller.rows.operatorNeedingAttention.isEmpty)
        #expect(controller.rows.projectsNeedingAttention.isEmpty)
        #expect(controller.rows.operatorHeading.operatorChip?.mark != .status(.needsInput))

        // 3. Detected worker question is visible on the task row and its SignalCard even while Operator cannot be woken.
        let taskRow = try #require(controller.rows.operatorSections.flatMap(\.tasks).first { $0.id == taskId })
        #expect(taskRow.operatorLine?.text == "worker asked · wake blocked")
        #expect(taskRow.operatorLine?.look == .issue)
        #expect(taskRow.operatorLine?.tooltip.contains(prodQuestion) == true)
        #expect(!taskRow.needsYou)
        #expect(controller.rows.signalCards[taskId]?.current.help?.contains(prodQuestion) == true)

        // 4. Actionable recovery banner names the blocker, mentions the waiting worker question, and offers Open + Retry.
        let banner = try #require(controller.issue)
        #expect(banner.title == OperationIssue.operatorWakeTitle)
        #expect(banner.reason?.contains("Unsent text waits") == true)
        #expect(banner.reason?.contains("1 worker question is waiting.") == true)
        #expect(banner.actions == [.openOperatorChat, .retryOperatorWake])

        // 5. Clearing the draft and invoking Retry Wake recovers automatically and drops the banner.
        daemon.deliveries = [Delivery(result: .delivered, reason: nil)]
        await controller.perform(.retryOperatorWake)
        await controller.signalController.ports.work.settled()
        controller.rows.refresh()
        #expect(controller.issue == nil)
        #expect(controller.signalController.statusIssue == nil)
        #expect(controller.signalController.waker.state == .none)
        #expect(controller.rows.signalOperator.line.text == "watching")
        // Worker question stays visible until the Operator answers or refers it.
        let recoveredRow = try #require(controller.rows.operatorSections.flatMap(\.tasks).first { $0.id == taskId })
        #expect(recoveredRow.operatorLine?.text == "worker asked")
        #expect(recoveredRow.operatorLine?.tooltip.contains(prodQuestion) == true)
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

    @Test func retryWakeDoesNotDuplicateAnAlreadyDeliveredUnacknowledgedWake() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: taskId, state: .done, conversation: nil),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }

        root.handle(.workerReport(WorkerReport(reportId: "wr-dup", sessionId: "worker", taskId: taskId.uuidString,
                                               tabKey: nil, conversationId: nil, kind: .question,
                                               text: "Approve production deploy?", fingerprint: "fp-dup")))
        await ports.work.settled()
        #expect(daemon.requests("session.deliver").count == 1)
        #expect(root.waker.awaitingAcknowledgement, "Delivered wake waits for run_status acknowledgement")
        #expect(!root.canRetryWake, "Delivered-but-unacknowledged wake must not offer Retry Wake")

        // Calling retryWake directly while the first wake awaits run_status must not queue a second delivery.
        await root.retryWake()
        #expect(daemon.requests("session.deliver").count == 1)
    }

    @Test func retryWakeAfterCtrlUInQuietWindowUpdatesBannerAndDeliversAutomaticallyWhenQuiet() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        daemon.deliveries = [
            Delivery(result: .refused, reason: "its input could not be verified empty after reconnecting", code: .unsentInput),
        ]
        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: taskId, state: .done, conversation: nil),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.retryQuietDelay = .milliseconds(30)
        var raised: [OperationIssue] = [], refreshed: [OperationIssue] = [], dropped = 0
        root.wakeIssueBanner = .init(raise: { raised.append($0) }, refresh: { refreshed.append($0) }, drop: { dropped += 1 })
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }

        root.waker.wake(.workerEnded, id: taskId)
        await ports.work.settled()
        for _ in 0..<4 { await root.reconcile(countingWakes: true) }
        #expect(raised.count == 1)

        // User pressed Ctrl-U, then clicked Retry Wake within TYPING_QUIET: banner updates immediately,
        // and the scheduled quiet-window retry delivers automatically and drops the banner.
        daemon.deliveries = [Delivery(result: .refused, reason: "you are typing", code: .typing)]
        await root.retryWake()
        #expect(refreshed.last?.reason?.contains("Waiting a few seconds") == true)
        daemon.deliveries = [Delivery(result: .delivered, reason: nil)]
        await eventually { dropped == 1 && root.waker.awaitingAcknowledgement }
        #expect(root.statusIssue == nil)
    }

    @Test func pausingOperatorDropsWakeBanner() async throws {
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
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: taskId, state: .done, conversation: nil),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        var dropped = 0, raised = 0
        root.wakeIssueBanner = .init(raise: { _ in raised += 1 }, refresh: { _ in }, drop: { dropped += 1 })
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }

        root.waker.wake(.workerEnded, id: taskId)
        for _ in 0..<4 { await root.reconcile(countingWakes: true) }
        #expect(raised == 1 && dropped == 0)

        await root.setPaused(true)
        #expect(dropped == 1)
        #expect(!root.canRetryWake)
    }

    @Test func confirmedWorkerQuestionStaysVisibleWithBusySiblingAndCountsMultipleTabsAndIgnoresNonWakeIssues() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        let now = world.now
        world.state.updateSignalTask(taskId) {
            $0.extraTabs = [
                ExtraTab(key: "review", agent: .claude, model: SignalWorld.agent.model,
                         reasoning: SignalWorld.agent.reasoning, modelReason: "Review", brief: "Review.",
                         launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now)),
                ExtraTab(key: "deploy", agent: .claude, model: SignalWorld.agent.model,
                         reasoning: SignalWorld.agent.reasoning, modelReason: "Deploy", brief: "Deploy.",
                         launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now)),
            ]
        }
        world.state.operatorSession = OperatorSession.open(createdAt: now, window: "operator-window", conversation: "operator-conversation")
        let folder = try ScratchFolder.make("aiterm-worker-q-multi-"); defer { try? FileManager.default.removeItem(at: folder) }
        let controller = AppController(store: StateStore(url: folder.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        defer { controller.shutdown() }
        let daemon = RecordingDaemon()
        daemon.deliveries = [Delivery(result: .refused, reason: "unsent text waits in its input", code: .unsentInput)]
        controller.helper.setDaemonClient(daemon)
        controller.signalController.sourceRegistrations = { _ in [] }
        controller.signalController.tabsKnown = true
        controller.workspace.mutate { $0 = world.state }
        controller.live.sessions = [
            SessionInfo.make("main", window: "w", tabIndex: 0, task: taskId, state: .done),
            SessionInfo.make("review", window: "w", tabIndex: 1, task: taskId, state: .working, tabKey: WorkerTab.daemonKey("review")),
            SessionInfo.make("deploy", window: "w", tabIndex: 2, task: taskId, state: .done, tabKey: WorkerTab.daemonKey("deploy")),
        ]
        controller.signalController.start()
        await eventually { !controller.signalController.reconciling }
        await controller.signalController.ports.work.settled()
        controller.signalController.handle(.workerReport(WorkerReport(reportId: "r1", sessionId: "main", taskId: taskId.uuidString,
            tabKey: nil, conversationId: nil, kind: .question, text: "Approve production deploy?", fingerprint: "fp-1")))
        controller.signalController.handle(.workerReport(WorkerReport(reportId: "r2", sessionId: "deploy", taskId: taskId.uuidString,
            tabKey: WorkerTab.daemonKey("deploy"), conversationId: nil, kind: .question, text: "Run database migration?", fingerprint: "fp-2")))
        await controller.signalController.ports.work.settled()

        // Both waiting worker tabs are preserved even while sibling `review` tab is working.
        let detected = controller.signalController.native.detectedWorkerQuestions()
        #expect(detected[taskId]?.count == 2)

        // An unrelated activity-log issue must NOT mark wakes as blocked.
        for _ in 0..<3 { controller.signalController.log.fail(.activity, "disk full") }
        #expect(controller.signalController.statusIssue?.contains("disk full") == true)
        #expect(!controller.signalController.wakeBlocked)
        controller.rows.refresh()
        let unblockedRow = try #require(controller.rows.operatorSections.flatMap(\.tasks).first { $0.id == taskId })
        #expect(unblockedRow.status == .working, "Busy sibling keeps task spinner")
        #expect(unblockedRow.operatorLine?.text == "2 workers asked")
        #expect(unblockedRow.operatorLine?.look == .quiet)
        #expect(TaskRowCaption(removal: nil, missing: false, operatorLine: unblockedRow.operatorLine).note == nil)
        #expect(TaskRowAccessibility(row: unblockedRow, missing: false).help.contains("Approve production deploy?"))

        // Once wake itself is blocked, the task row visibly shows the amber warning caption and SignalCard keeps it.
        for _ in 0..<3 { controller.signalController.log.fail(.wake, "Unsent text waits in the Operator's chat.") }
        #expect(controller.signalController.wakeBlocked)
        controller.rows.refresh()
        let blockedRow = try #require(controller.rows.operatorSections.flatMap(\.tasks).first { $0.id == taskId })
        #expect(blockedRow.status == .working)
        #expect(blockedRow.operatorLine?.text == "2 workers asked · wake blocked")
        #expect(blockedRow.operatorLine?.look == .issue)
        let caption = TaskRowCaption(removal: nil, missing: false, operatorLine: blockedRow.operatorLine)
        #expect(caption.note == .warning("2 workers asked · wake blocked"))
        #expect(TaskRowAccessibility(row: blockedRow, missing: false).help.contains("Run database migration?"))
        #expect(controller.rows.signalCards[taskId]?.current.text == "2 workers asked · wake blocked")
    }

    @Test func approvedOnceDecisionStopsCountingAsWaitingOnYouWhileWakeIsBlocked() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        world.state.operatorSession = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        let folder = try ScratchFolder.make("aiterm-approved-blocked-"); defer { try? FileManager.default.removeItem(at: folder) }
        let controller = AppController(store: StateStore(url: folder.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        defer { controller.shutdown() }
        controller.workspace.mutate { $0 = world.state }
        controller.rows.operatorIssue = { "Waking the Operator: Unsent text waits in the Operator's chat." }
        controller.rows.operatorWakeBlocked = { true }

        let decisions = controller.signalController.userDecisions
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./deploy-prod", directory: "/synthetic", reason: "Deploy.")
        let pending = try decisions.check(candidate)
        controller.rows.refresh()
        #expect(controller.rows.operatorHeading.waitingDecisions == 1)
        #expect(controller.rows.signalOperator.needsYou)
        #expect(controller.rows.signalOperator.line.text == "waiting on you · 1")

        // Approve Once while wake is blocked: waitingDecisions drops to 0, macOS question notification clears,
        // Operator row stops claiming "waiting on you" and surfaces the wake blocker instead, and attention counters drop to 0.
        try #require(decisions.presentation(for: pending.decision.id)).respond(.approve)
        controller.rows.refresh()
        #expect(controller.rows.operatorHeading.waitingDecisions == 0)
        #expect(SignalQuestionNotification.make(state: controller.workspace.state, approvedDecisions: decisions.available) == nil)
        #expect(!controller.rows.signalOperator.needsYou)
        #expect(controller.rows.signalOperator.line.look == .issue)
        #expect(controller.rows.signalOperator.line.text == "wake blocked · unsent input")
        #expect(controller.rows.projectsNeedingAttention.isEmpty)
        #expect(controller.rows.operatorHeading.operatorIssue?.contains("Unsent text waits") == true)
        _ = taskId
    }

    @Test func partialDeliveryWithConcurrentInputWarnsToInspectDraftInsteadOfPressEnter() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        // Realistic daemon sequence: initial concurrent paste holds Enter (`.partial/.unsentInput`), then the daemon
        // marks the input unsent and subsequent attempts return `.refused/.unsentInput`.
        daemon.deliveries = [
            Delivery(result: .partial, reason: "before Enter, unsent text waits in its input", code: .unsentInput),
            Delivery(result: .refused, reason: "unsent text waits in its input", code: .unsentInput),
        ]
        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: taskId, state: .done, conversation: nil),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }

        root.waker.wake(.workerEnded, id: taskId)
        await ports.work.settled()
        for _ in 0..<3 { await root.reconcile(countingWakes: true) }
        let issue = try #require(root.statusIssue)
        #expect(issue.contains("inspect"))
        #expect(!issue.contains("Press Enter"))
    }

    @Test func perTabReferralAndCompletionDecisionDoNotHideSiblingWorkerQuestionAndWorkingOperatorDoesNotOfferRetryWake() async throws {
        var world = SignalWorld(); let signal = world.signal(), taskId = world.workingTask(signal: signal)
        let now = world.now
        world.state.updateSignalTask(taskId) {
            $0.extraTabs = [
                ExtraTab(key: "deploy", agent: .claude, model: SignalWorld.agent.model,
                         reasoning: SignalWorld.agent.reasoning, modelReason: "Deploy", brief: "Deploy.",
                         launch: LaunchAttempt(number: 1, requestedAt: now, openedAt: now)),
            ]
        }
        var session = OperatorSession.open(createdAt: now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        var mainQuestion = OperatorSession.Question(id: "q-main", task: taskId, text: "Approve checkout deploy?", openedAt: now)
        mainQuestion.tab = "main"
        session.questions = [mainQuestion]
        // A task-level completion decision (`tab == nil`, `kind == .completion`) must not hide worker questions either.
        session.userDecisions = [
            OperatorUserDecision(id: "d-complete", scope: "complete:\(taskId.uuidString)", kind: .completion,
                                 action: "Mark done", authority: "auth", title: "Finish?", text: "Finish task?",
                                 details: [], reason: "Check", at: now, task: taskId, stage: 1, ownership: 1, tab: nil),
        ]
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .working, conversation: "operator-conversation"),
            SessionInfo.make("main", window: "w", tabIndex: 0, task: taskId, state: .done),
            SessionInfo.make("deploy", window: "w", tabIndex: 1, task: taskId, state: .done, tabKey: WorkerTab.daemonKey("deploy")),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }

        root.handle(.workerReport(WorkerReport(reportId: "r-main", sessionId: "main", taskId: taskId.uuidString,
            tabKey: nil, conversationId: nil, kind: .question, text: "Approve checkout deploy?", fingerprint: "fp-m")))
        root.handle(.workerReport(WorkerReport(reportId: "r-deploy", sessionId: "deploy", taskId: taskId.uuidString,
            tabKey: WorkerTab.daemonKey("deploy"), conversationId: nil, kind: .question, text: "Run DB migration?", fingerprint: "fp-d")))
        await ports.work.settled()

        // Referral on `main` (and task-level completion decision) leaves sibling `deploy` tab's waiting question visible.
        let unreferred = root.unreferredWorkerQuestions()
        #expect(unreferred[taskId] == ["Question: Run DB migration?"])
        // Rendered task row exposes the sibling question in both amber caption (when wake blocked) and row hover help.
        let entries = SidebarModel.entries(state: h.workspace.state, sessions: live.sessions, branchByCwd: [:], projectBranch: [:])
        let sidebar = SignalSidebar(state: h.workspace.state, entries: entries, workerQuestions: unreferred, operatorBlocked: true)
        let row = try #require(sidebar.operatorSections.flatMap(\.tasks).first { $0.id == taskId })
        #expect(TaskRowCaption(removal: nil, missing: false, operatorLine: row.operatorLine).note == .warning("Other worker asked · wake blocked"))
        #expect(TaskRowAccessibility(row: row, missing: false).help.contains("Run DB migration?"))

        // While the Operator chat is actively working, Retry Wake is neither offered in the row menu nor on the banner.
        #expect(!root.canRetryWake)
        #expect(OperationIssue.operatorWake(reason: "Blocked.", waitingWorkerQuestions: 1, canRetry: false).actions == [.openOperatorChat])
        live.sessions[0].state = .done
        #expect(root.canRetryWake)
    }
}
