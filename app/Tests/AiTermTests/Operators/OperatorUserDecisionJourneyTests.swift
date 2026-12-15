import AppKit
import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// Real controller, consumers, native capability, wake delivery, status and retry; no live app or CLI.
@MainActor struct OperatorUserDecisionJourneyTests {
    @Test(arguments: [false, true]) func retryingOrDismissingAReferralDoesNotPretendThePersonDecided(declined: Bool) async throws {
        var world = SignalWorld()
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        session.questions = [.init(id: "ordinary", task: nil, text: "Which summary?", openedAt: world.now)]
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation")]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        func request(_ tool: String, _ arguments: JSONValue) -> OperatorRequest {
            .init(requestId: UUID().uuidString, operatorId: session.id.uuidString, tool: tool, arguments: arguments, generation: session.generation)
        }
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try root.userDecisions.check(candidate)
        // A declined taskless decision is closed work; keep ordinary chat work for the dismissal check.
        if !declined { _ = await root.tools.respond(request("resolve_question", ["question": "ordinary", "answer": "Brief.", "key": "answer"])) }
        if declined { root.userDecisions.presentation(for: pending.decision.id)?.respond(.decline) }
        await root.reconcile(); await ports.work.settled()
        _ = await root.tools.respond(request("run_status", [:]))
        // Only the person's decline wakes the Operator; its own referral and answer do not.
        let deliveries = daemon.requests("session.deliver").count
        #expect(deliveries == (declined ? 1 : 0) && !root.waker.unread)
        #expect(await root.gate.respond(request("gate_command", ["command": "./inspect", "directory": .string(h.folder.path)]))["decision"] == "deny")
        #expect(!root.waker.unread)
        await root.reconcile(); await ports.work.settled()
        #expect(daemon.requests("session.deliver").count == deliveries)
        for _ in 0..<2 {
            root.userDecisions.review()
            let old = try #require(root.userDecisions.presentation(for: pending.decision.id))
            root.userDecisions.dismiss()
            old.respond(.approve)
            #expect(root.userDecisions.available.isEmpty && !root.waker.unread)
            #expect(root.userDecisions.decisions.first?.state == (declined ? .declined : .dismissed))
            await root.reconcile(); await ports.work.settled()
            #expect(daemon.requests("session.deliver").count == deliveries)
        }
        let native = try #require(root.userDecisions.presentation(for: pending.decision.id)); native.respond(.approve)
        #expect(root.waker.unread)
        await root.reconcile(); await ports.work.settled()
        #expect(daemon.requests("session.deliver").count == deliveries + 1)
    }
    @Test func stoppingAfterTheQuitFlushDropsCapabilitiesAndRestoresAUsablePendingDecision() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"; world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation")]
        func controller() -> SignalOperatorController {
            let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
            root.sourceRegistrations = { _ in [] }; root.tabsKnown = true
            return root
        }
        let first = controller(); first.start(); await ports.work.settled()
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try first.userDecisions.check(candidate)
        let native = try #require(first.userDecisions.presentation(for: pending.decision.id)); native.respond(.approve)
        #expect(h.workspace.flush()) // applicationShouldTerminate saves before shutdown calls stop.
        first.stop(); await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.userDecisions.first?.state == .pending)
        #expect(try h.file.load().operatorSession?.userDecisions.first?.state == .pending)
        native.respond(.approve)
        #expect(first.userDecisions.available.isEmpty)
        try h.workspace.load()
        let restarted = controller(); restarted.start(); await ports.work.settled()
        defer { restarted.stop() }
        #expect(restarted.userDecisions.available.isEmpty && !restarted.userDecisions.showing)
        let restored = try #require(restarted.userDecisions.presentation(for: pending.decision.id))
        #expect(restored.canApprove)
        restored.respond(.approve)
        #expect(try restarted.userDecisions.check(candidate).allowed)
        #expect(try restarted.userDecisions.check(candidate).allowed == false)
    }
    /// What became of the worker while AiTerm was closed.
    enum WhileClosed: CaseIterable { case unchanged, dismissedUnchanged, working, closed, answered, asksAnother }
    /// A relaunch starts with no worker replies read, and the first snapshot refreshes the decisions before the first tick
    /// reads them. A worker decision's binding is unknown until then: it stays as saved, refused, and is judged once read.
    @Test(arguments: WhileClosed.allCases)
    func aRelaunchKeepsAWorkerDecisionUntilItsWorkerIsRead(whileClosed: WhileClosed) async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"; world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        // Settings › Operator saved, as the relaunched app reads it before its profile loads.
        OperatorProfileStore.save(OperatorServiceFixtures.profile(), ports.preferences)
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
                         OperatorServiceFixtures.session("worker", window: "worker-window", tag: task, state: .done, conversation: "worker-conversation")]
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func say(_ text: String) throws {
            let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(text)]]]]
            try (line.canonicalJSON() + "\n").write(to: folder.appendingPathComponent("worker-conversation.jsonl"), atomically: true, encoding: .utf8)
        }
        try say("Question: Which retry cap?")
        func controller(tabsKnown: Bool) -> SignalOperatorController {
            let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
                daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
            root.sourceRegistrations = { _ in [] }; root.tabsKnown = tabsKnown
            return root
        }
        let first = controller(tabsKnown: true); first.start(); await ports.work.settled()
        let question = try #require(first.native.question(task, tab: "main"))
        let item = try #require(h.workspace.state.task(id: task)), record = try #require(item.signalTask)
        let binding = QuestionRounds.binding(task: task, stage: record.stage, ownership: record.ownership, question: question)
        let candidate = OperatorUserDecisions.Candidate.worker(task: item, question: question, binding: binding,
                                                               proposal: "Cap retries at three.", reason: "Review.")
        let id = try first.userDecisions.check(candidate, consume: false).decision.id
        let saved: OperatorUserDecision.State = whileClosed == .dismissedUnchanged ? .dismissed : .pending
        if saved == .dismissed { first.userDecisions.presentation(for: id)?.respond(.dismiss) }
        func state() -> OperatorUserDecision.State? { h.workspace.state.operatorSession?.userDecisions.first { $0.id == id }?.state }
        #expect(state() == saved)
        #expect(h.workspace.flush()); first.stop(); await ports.work.settled()
        // The quit app's owners outlive it in this process; knowing no tabs, their stale reply cache judges nothing.
        first.tabsKnown = false
        try h.workspace.load()
        switch whileClosed {
        case .unchanged, .dismissedUnchanged: break
        case .working: live.sessions[1].state = .working
        case .closed: live.sessions.removeLast()
        case .answered: try say("Capped retries at three.")
        case .asksAnother: try say("Question: Which timeout?")
        }

        let restarted = controller(tabsKnown: false); restarted.start(); await ports.work.settled()
        defer { restarted.stop() }
        #expect(state() == saved, "Until iTerm2's tabs are known, a missing worker says nothing.")
        restarted.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: live.sessions, usage: .empty)))
        if whileClosed == .working || whileClosed == .closed {
            #expect(state() == .invalidated, "A worker at work or gone asks no question, read or not.")
            #expect(restarted.userDecisions.presentation(for: id)?.canApprove == false)
            return
        }
        // The snapshot's refresh runs before its tick reads the worker's transcript.
        #expect(state() == saved, "The worker's replies are not read yet, so the question may still stand.")
        let unread = try #require(restarted.userDecisions.presentation(for: id))
        #expect(!unread.canApprove)
        unread.respond(.approve)
        #expect(restarted.userDecisions.available.isEmpty)
        #expect(throws: ActionUnavailable.self) { try restarted.userDecisions.check(candidate) }
        #expect(state() == saved)

        await ports.work.settled()
        switch whileClosed {
        case .answered: #expect(state() == .invalidated)
        case .asksAnother: #expect(state() == .withdrawn)
        default:
            #expect(state() == saved)
            let read = try #require(restarted.userDecisions.presentation(for: id))
            #expect(read.canApprove, "Approve Once is usable once the worker's replies are read.")
            read.respond(.approve)
            #expect(try restarted.userDecisions.check(candidate).allowed)
        }
    }
    @Test(arguments: [OperatorUserDecision.Kind.shell, .worker, .completion], [false, true])
    func nativeDecisionsReachAnIdleOperatorAndAuthorizeOneMatchingEffect(kind: OperatorUserDecision.Kind, approve: Bool) async throws {
        let workerReply = "Use café \u{200B}label. Literal escape: \\u{202E}."
        var world = SignalWorld()
        let task: UUID?
        if kind == .shell { task = nil }
        else { let signal = world.signal(done: .init(source: .operator, description: "The retry check passes", query: "")); task = world.workingTask(signal: signal) }
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        session.questions = [.init(id: "ordinary", task: nil, text: "Which summary?", openedAt: world.now)]
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        ports.profile = { OperatorServiceFixtures.profile(oracle: true, oracleAgent: .claude) }
        ports.oracle = OracleRunner(locate: { _ in "/synthetic/claude" }, run: { _, arguments, _, _, _ in
            let reply = arguments.joined(separator: " ").contains("shell command") ? "ASK: Review this action." : "PERSON: Review this action."
            return ProcessOutput(status: 0, stdout: try! JSONValue.object(["result": .string(reply)]).canonicalJSON(), stderr: "", timedOut: false)
        })
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .working, conversation: "operator-conversation")]
        if let task {
            live.sessions.append(OperatorServiceFixtures.session("worker", window: "worker-window", tag: task, state: .done, conversation: "worker-conversation"))
            let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let message = kind == .worker ? "Question: Which retry cap?" : "The retry check passes."
            let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(message)]]]]
            try (line.canonicalJSON() + "\n").write(to: folder.appendingPathComponent("worker-conversation.jsonl"), atomically: true, encoding: .utf8)
        }
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        func request(_ tool: String, _ arguments: JSONValue) -> OperatorRequest {
            .init(requestId: UUID().uuidString, operatorId: session.id.uuidString, tool: tool, arguments: arguments, generation: session.generation)
        }
        func attempt(_ key: String, from: String? = nil) async -> JSONValue? {
            if kind == .shell { return await root.gate.respond(request("gate_command", ["command": "./inspect", "directory": .string(h.folder.path)])) }
            var args: JSONValue = ["task": .string(task!.uuidString), "stage": 1, "ownership": 0, "key": .string(key)]
            if let from { args["fromQuestion"] = .string(from) }
            if kind == .worker { args["proposal"] = .string(workerReply) }
            else { args["outcome"] = "done"; args["evidence"] = "The retry check passes." }
            return await root.tools.respond(request(kind == .worker ? "answer_worker" : "finish_stage", args)).value
        }
        _ = await root.tools.respond(request("run_status", [:]))
        let pending = await attempt("proposal")
        #expect(pending?[kind == .shell ? "decision" : "status"] == .string(kind == .shell ? "deny" : "pending"))
        let decision = try #require(root.userDecisions.decisions.last { $0.kind == kind })
        #expect(await root.tools.respond(request("resolve_question", ["question": .string(decision.id), "answer": "The user approved it.", "key": "claim"])).message == nil)
        #expect(await root.tools.respond(request("resolve_question", ["question": "ordinary", "answer": "The brief summary.", "key": "ordinary-answer"])).message == nil)
        #expect(h.workspace.state.operatorHasWork && !h.workspace.state.currentOperatorQuestions.isEmpty)
        #expect(await attempt("claim-only", from: decision.id)?[kind == .shell ? "decision" : "status"] == .string(kind == .shell ? "deny" : "pending"))
        #expect(!root.waker.unread, "the Operator's own referral, claim and answers do not wake it")
        let presenter = OperatorDecisionPanelPresenter(decisions: root.userDecisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true
        })
        root.decisionPanel = presenter
        root.reviewDecisions()
        root.userDecisions.dismiss(); presenter.close()
        #expect(!root.userDecisions.showing && root.userDecisions.available.isEmpty)
        root.reviewDecisions()
        let native = try #require(root.userDecisions.presentation(for: decision.id))
        native.respond(approve ? .approve : .decline); presenter.close()
        if !approve {
            let withdrawn = await root.tools.respond(request("resolve_question", ["question": .string(decision.id), "withdraw": "Dropped by the Operator.", "key": "withdraw-after-decline"]))
            #expect(withdrawn.value?["status"] == "declined")
            #expect(await attempt("after-decline-withdraw", from: decision.id)?[kind == .shell ? "decision" : "status"] == .string(kind == .shell ? "deny" : "declined"))
            #expect(h.workspace.state.currentOperatorQuestions.isEmpty)
        }
        #expect(daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool != true }.isEmpty)
        if let task { #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .working) }
        await ports.work.settled()
        #expect(daemon.requests("session.deliver").isEmpty, "A busy Operator is not interrupted.")
        // Its turn end delivers the wake, with no tick.
        live.sessions[0].state = .done
        await ports.work.settled()
        let wake = try #require(daemon.requests("session.deliver").last)
        #expect((wake.params["text"] as? String)?.contains("question_waiting") == true && wake.params["wake"] as? Bool == true)
        let status = await root.tools.respond(request("run_status", [:]))
        #expect(status.value?["userDecisions"]?.arrayValue?.first { $0["id"] == .string(decision.id) }?["state"] == .string(approve ? "approved_once" : "declined"))
        if !approve {
            #expect(root.userDecisions.available.isEmpty)
            #expect(daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool != true }.isEmpty)
            if let task { #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .working) }
            return
        }
        let result = await attempt("approved-retry", from: decision.id)
        #expect(result?[kind == .shell ? "decision" : "status"] == .string(kind == .shell ? "allow" : kind == .worker ? "answered" : "finished"))
        #expect(try h.file.load().operatorSession?.userDecisions.first { $0.id == decision.id }?.state == .consumed)
        let replay = await attempt("approved-retry", from: decision.id)
        if kind == .shell { #expect(replay?["decision"] == "deny") } else { #expect(replay == result) }
        _ = await attempt("fresh-key", from: decision.id)
        #expect(daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool != true }.count == (kind == .worker ? 1 : 0))
        if kind == .worker {
            let delivered = try #require(daemon.requests("session.deliver").first { $0.params["wake"] as? Bool != true }?.params["text"] as? String)
            #expect(delivered.utf8.elementsEqual(workerReply.utf8), "The visible escaping must never rewrite the delivered reply.")
        }
    }

    /// Full end-to-end journey: background watcher finishes -> worker ends with unmarked actionable question
    /// followed by explanatory sentence -> live edge detects question & wakes idle Operator once -> run_status shows
    /// questionStatus == "waiting" -> message_task is refused (cannot bypass Oracle/native approval) -> answer_worker
    /// creates a native decision (question detection never implies authorization) -> native approval wakes Operator ->
    /// approved reply is delivered to the worker.
    @Test func productionApprovalFullPathFromBackgroundCompletionThroughNativeDecisionToDelivery() async throws {
        let approvalParagraph = "Should I play `13. Configure` (production) for all six sites in pipeline 90412? `14. Tag`, `15. Deploy` and `16. Clear cache` then run on their own, and I'll check each production host afterwards."
        let workerMessage = """
        MR !42 (merge `a1b2c3d`) is deployed and checked on acc for all six sites. Production is next and needs your approval.

        All three pipeline watchers have finished and no processes are running.

        \(approvalParagraph)
        """
        let approvedReply = "Yes, run 13. Configure for production for all six sites in pipeline 90412."

        var world = SignalWorld()
        let signal = world.signal(), task = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(task) { $0.worktreePath = h.folder.path } }

        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        ports.profile = { OperatorServiceFixtures.profile(oracle: true, oracleAgent: .claude) }

        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("prod-approval-conv.jsonl")
        func writeTurn(_ text: String) throws {
            let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(text)]]]]
            try (line.canonicalJSON() + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        try writeTurn("Main pipeline 90412 has started, and a background watcher is waiting.")
        let baseline = try #require(WorkerTranscript.lastReply(in: file, agent: .claude)?.fingerprint)
        h.workspace.mutate { $0.updateSignalTask(task) {
            $0.pendingReplies = ["main": SignalWorkerReply(at: world.now, fingerprint: baseline)]
        } }

        var workerSession = OperatorServiceFixtures.session("worker", window: "worker-window", tag: task, state: .done, conversation: "prod-approval-conv")
        workerSession.work = [WorkItem(kind: .shell, text: "watch-pipeline.sh", holdsTurn: true)]
        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            workerSession,
        ]

        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        func request(_ tool: String, _ arguments: JSONValue) -> OperatorRequest {
            .init(requestId: UUID().uuidString, operatorId: session.id.uuidString, tool: tool, arguments: arguments, generation: session.generation)
        }
        func wakeDeliveries() -> [RecordingDaemon.Request] {
            daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool == true }
        }
        func workerDeliveries() -> [RecordingDaemon.Request] {
            daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool != true }
        }

        #expect(wakeDeliveries().isEmpty)

        // 1. Worker finishes its final background watcher and writes the production-approval final paragraph.
        try writeTurn(workerMessage)
        live.sessions[1].work = []
        await ports.work.settled()

        // 2. Question is detected, pendingReplies cleared, and idle Operator woken exactly once.
        #expect(root.native.question(task, tab: "main")?.text == approvalParagraph)
        #expect(wakeDeliveries().count == 1)
        #expect(wakeDeliveries().last?.params["text"] as? String == "[AiTerm] worker_ended \(task.uuidString); call run_status")
        await root.reconcile(); await ports.work.settled()
        #expect(wakeDeliveries().count == 1, "No duplicate wake on subsequent reconcile.")

        // 3. Operator calls global run_status -> sees questionStatus == "waiting" and acknowledges wake.
        live.sessions[0].state = .working
        let status1 = await root.tools.respond(request("run_status", [:]))
        #expect(status1.message == nil && !root.waker.unread)
        let workerLine = status1.value?["workers"]?.arrayValue?.first { $0["task"] == .string(task.uuidString) }
        #expect(workerLine?["questionStatus"] == "waiting")

        // 4. message_task cannot bypass answer_worker / Oracle / native approval.
        let bypass = await root.tools.respond(request("message_task", [
            "task": .string(task.uuidString), "stage": 1, "ownership": 0, "text": .string(approvedReply), "key": "bypass",
        ]))
        #expect(bypass.message?.contains("answer_worker") == true)
        #expect(workerDeliveries().isEmpty)

        // 5. answer_worker(person: true) registers a pending native decision (question detection never implies authorization).
        let referral = await root.tools.respond(request("answer_worker", [
            "task": .string(task.uuidString), "stage": 1, "ownership": 0, "tab": "main",
            "proposal": .string(approvedReply), "person": true, "key": "prod-propose",
        ]))
        #expect(referral.value?["status"] == "pending")
        let decisionId = try #require(referral.value?["questionKey"]?.stringValue)
        #expect(workerDeliveries().isEmpty)

        // 6. Person approves natively in AiTerm -> Operator wakes with question_waiting once idle.
        let presenter = OperatorDecisionPanelPresenter(decisions: root.userDecisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true
        })
        root.decisionPanel = presenter
        root.reviewDecisions()
        let native = try #require(root.userDecisions.presentation(for: decisionId))
        native.respond(.approve); presenter.close()
        live.sessions[0].state = .done
        await ports.work.settled()
        #expect(wakeDeliveries().count == 2)
        #expect(wakeDeliveries().last?.params["text"] as? String == "[AiTerm] question_waiting \(session.id.uuidString); call run_status")

        // 7. Operator calls global run_status -> sees approved_once -> delivers exact approved reply via answer_worker.
        live.sessions[0].state = .working
        let status2 = await root.tools.respond(request("run_status", [:]))
        #expect(status2.value?["userDecisions"]?.arrayValue?.first { $0["id"] == .string(decisionId) }?["state"] == "approved_once")
        let answered = await root.tools.respond(request("answer_worker", [
            "task": .string(task.uuidString), "stage": 1, "ownership": 0, "tab": "main",
            "proposal": .string(approvedReply), "person": true, "fromQuestion": .string(decisionId), "key": "prod-deliver",
        ]))
        #expect(answered.value?["status"] == "answered")
        #expect(workerDeliveries().count == 1)
        #expect(workerDeliveries().first?.params["text"] as? String == approvedReply)
        #expect(workerDeliveries().first?.params["sessionId"] as? String == "worker")
    }

    @Test func suspectedMissedQuestionSurfacesInRunStatusAndReadTaskWithoutGrantingAnswerWorkerOrAuthorization() async throws {
        var world = SignalWorld()
        let signal = world.signal(), task = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "operator-window", conversation: "operator-conversation")
        session.session = "operator"
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalItem(task) { $0.worktreePath = h.folder.path } }

        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        let ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let folder = ports.harnessConfig.claude.directory(home: ports.home).appendingPathComponent("projects/synthetic")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let msg = "All six acc hosts passed.\n\nProduction is next and needs your approval before I play `13. Configure`."
        let line: JSONValue = ["type": "assistant", "message": ["content": [["type": "text", "text": .string(msg)]]]]
        try (line.canonicalJSON() + "\n").write(to: folder.appendingPathComponent("suspected-conv.jsonl"), atomically: true, encoding: .utf8)

        live.sessions = [
            OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "operator-conversation"),
            OperatorServiceFixtures.session("worker", window: "worker-window", tag: task, state: .done, conversation: "suspected-conv"),
        ]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        func request(_ tool: String, _ arguments: JSONValue) -> OperatorRequest {
            .init(requestId: UUID().uuidString, operatorId: session.id.uuidString, tool: tool, arguments: arguments, generation: session.generation)
        }

        let status = await root.tools.respond(request("run_status", [:]))
        let workerLine = status.value?["workers"]?.arrayValue?.first { $0["task"] == .string(task.uuidString) }
        #expect(workerLine?["questionStatus"] == "suspected")

        let read = await root.tools.respond(request("read_task", [
            "task": .string(task.uuidString), "stage": 1, "ownership": 0,
        ]))
        let workerRead = read.value?["untrusted"]?["workers"]?["workers"]?.arrayValue?.first
        #expect(workerRead?["questionStatus"] == "suspected")
        #expect(workerRead?["suspectedQuestion"]?.stringValue?.contains("needs your approval") == true)

        // Suspected status never implies authorization or binds answer_worker automatically.
        let attemptedAnswer = await root.tools.respond(request("answer_worker", [
            "task": .string(task.uuidString), "stage": 1, "ownership": 0, "tab": "main",
            "proposal": "Yes, deploy.", "key": "suspected-answer",
        ]))
        #expect(attemptedAnswer.message == "This worker has no current unanswered question.")
        #expect(daemon.requests("session.deliver").filter { $0.params["wake"] as? Bool != true }.isEmpty)
    }
}
