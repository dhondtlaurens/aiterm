import Foundation
import Synchronization
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor struct SignalFreshSessionTests {
    @Test(arguments: [false, true], [false, true])
    func legacyCleanupWithNoWorkDoesNotNeedACLIVersionOrAnAcknowledgedWake(paused: Bool, refuseClose: Bool) async throws {
        var world = SignalWorld()
        var session = OperatorSession.open(createdAt: world.now, window: "legacy-window", conversation: "legacy-conversation")
        session.launchPolicy = 0; session.paused = paused
        session.lifecycle = .open(since: world.now, wake: .sent); world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        ports.installedAgents = { [] }; ports.installedVersions = { _ in [:] }; ports.operatorVersion = { nil }
        let tab = OperatorServiceFixtures.session("operator", window: "legacy-window", tag: session.id, state: .done, conversation: "legacy-conversation")
        live.sessions = [tab]; daemon.sessionsValue = [tab]
        if refuseClose { daemon.idleClosures = [.init(result: .refused, reason: "Input is unsent.", code: .unsentInput)] }
        else { daemon.onRequest = { [weak daemon] method in if method == "session.closeIdle" { daemon?.sessionsValue = [] } } }
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        #expect(!daemon.requests("session.closeIdle").isEmpty)
        #expect(daemon.requests("operator.register").isEmpty && daemon.requests("window.createTask").isEmpty)
        #expect(daemon.requests("session.deliver").isEmpty, "An unproven legacy chat must not receive a wake.")
        #expect(h.workspace.state.operatorSession?.generation == (refuseClose ? 1 : 2))
        #expect(h.workspace.state.operatorSession?.window == (refuseClose ? "legacy-window" : nil))
        #expect(h.workspace.state.operatorSession?.paused == paused)
        #expect(daemon.requests("operator.revoke").count == (refuseClose ? 0 : 1))
    }
    @Test(arguments: [String?.none, .some("2.1.294"), .some("unreadable")], [false, true])
    func legacyCleanupDoesNotNeedACompatibleCLIOrAnUnpausedOperator(version: String?, paused: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "legacy-window", conversation: "legacy-conversation")
        session.launchPolicy = 0; session.paused = paused; world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        ports.installedVersions = { _ in version.map { [.claude: $0] } ?? [:] }
        ports.operatorVersion = { version }
        ports.installedAgents = { version == nil ? [] : [.claude] }
        let tab = OperatorServiceFixtures.session("operator", window: "legacy-window", tag: session.id, state: .done, conversation: "legacy-conversation")
        live.sessions = [tab]; daemon.sessionsValue = [tab]
        daemon.onRequest = { [weak daemon] method in if method == "session.closeIdle" { daemon?.sessionsValue = [] } }
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        defer { root.stop() }
        let methods = daemon.requests.map(\.method)
        let close = try #require(methods.firstIndex(of: "session.closeIdle"))
        let revoke = try #require(methods.firstIndex(of: "operator.revoke"))
        #expect(close < revoke)
        #expect(!methods.contains("operator.register") && !methods.contains("window.createTask"))
        #expect(h.workspace.state.operatorSession?.generation == 2 && h.workspace.state.operatorSession?.window == nil)
        #expect(h.workspace.state.operatorSession?.launchPolicy == 0 && h.workspace.state.operatorSession?.paused == paused)
        #expect(try h.file.load().operatorSession?.generation == 2)
    }
    @Test func anExplicitRetryCanRecoverAFailedVersionReadBeforeLaunching() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let daemon = RecordingDaemon(); var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let cached = Mutex<[AgentKind: String]>([:])
        let attempts = Mutex(0)
        ports.installedVersions = { _ in cached.withLock { $0 } }
        ports.operatorVersion = {
            guard attempts.withLock({ $0 += 1; return $0 }) > 1 else { return nil }
            return cached.withLock { $0 = [.claude: "2.1.301"]; return $0[.claude] }
        }
        let root = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace), work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        #expect(daemon.requests("window.createTask").isEmpty)
        #expect(cached.withLock { $0.isEmpty })
        // The explicit retry refreshes the failed cache; a real successful read is cached for the subsequent open.
        try await root.chat.open()
        #expect(daemon.requests("window.createTask").count == 1)
        #expect(h.workspace.state.operatorSession?.launchPolicy == OperatorLaunch.userDecisionPolicy)
        root.stop(); await ports.work.settled()
    }
    @Test(arguments: [false, true]) func aPreUpgradeWindowMustRenewAndAnUnfinishedCloseCannotBecomeReady(refuseClose: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "legacy-window", conversation: "legacy-conversation")
        session.launchPolicy = 0
        if refuseClose { session.lifecycle = .open(since: world.now, wake: .sent) }
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let tab = OperatorServiceFixtures.session("operator", window: "legacy-window", tag: session.id, state: .done, conversation: "legacy-conversation")
        live.sessions = [tab]; daemon.sessionsValue = [tab]
        if refuseClose { daemon.idleClosures = [.init(result: .refused, reason: "Input is unsent.", code: .unsentInput)] }
        else { daemon.onRequest = { [weak daemon] method in if method == "session.closeIdle" { daemon?.sessionsValue = [] } } }
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        if refuseClose {
            #expect(h.workspace.state.operatorSession?.launchPolicy == 0)
            #expect(daemon.requests("window.createTask").isEmpty && daemon.requests("operator.revoke").isEmpty)
            #expect(daemon.requests("session.deliver").isEmpty)
            let gate = await root.gate.respond(.init(requestId: "old-gate", operatorId: session.id.uuidString, tool: "gate_command",
                arguments: ["command": "cat README.md", "directory": "/synthetic"], generation: 1))
            #expect(gate["decision"] == "deny")
        } else {
            let methods = daemon.requests.map(\.method)
            let close = try #require(methods.firstIndex(of: "session.closeIdle"))
            let revoke = try #require(methods.firstIndex(of: "operator.revoke"))
            let open = try #require(methods.firstIndex(of: "window.createTask"))
            #expect(close < revoke && revoke < open)
            #expect(h.workspace.state.operatorSession?.generation == 2)
            #expect(h.workspace.state.operatorSession?.launchPolicy == OperatorLaunch.userDecisionPolicy)
        }
        root.stop(); await ports.work.settled()
    }

    @Test(arguments: [String?.none, .some("2.1.294"), .some("unreadable")])
    func anUnknownOrUnsupportedVersionCannotStartTheOperator(version: String?) async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        let session = OperatorSession.open(createdAt: world.now, window: "existing-operator", conversation: "existing-conversation")
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let daemon = RecordingDaemon(); var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        ports.operatorVersion = { version }
        ports.installedVersions = { _ in version.map { [.claude: $0] } ?? [:] }
        let live = LiveSessions(workspace: h.workspace)
        live.sessions = [OperatorServiceFixtures.session("operator", window: "existing-operator", tag: session.id, state: .done, conversation: "existing-conversation")]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        #expect(daemon.requests("window.createTask").isEmpty)
        #expect(daemon.requests("operator.register").isEmpty)
        #expect(!root.chat.versionCompatible)
        let refused = await root.gate.respond(.init(requestId: "unverified", operatorId: session.id.uuidString, tool: "gate_command",
            arguments: ["command": "cat README.md", "directory": "/synthetic"], generation: session.generation))
        #expect(refused["decision"] == "deny")
        #expect(refused["reason"]?.stringValue?.contains("2.1.295") == true && refused["reason"]?.stringValue?.contains("paused") == false)
        #expect(root.log.issues.current.contains { $0.source == .session && $0.text.contains("2.1.295") })
        root.stop(); await ports.work.settled()
    }

    @Test func aScopedStatusCannotAcknowledgeCoalescedUpdatesForOtherTasks() async throws {
        var world = SignalWorld(); let signal = world.signal(), first = world.workingTask(signal: signal)
        let second = world.workingTask(signal: signal)
        let session = OperatorSession.open(createdAt: world.now, conversation: "op")
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "op")]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        root.native.onTurn(first); root.native.onTurn(second)
        await root.reconcile(); await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.lifecycle.wake == .sent)
        root.handle(.operatorRequest(.init(requestId: "scoped", operatorId: session.id.uuidString, tool: "run_status",
            arguments: ["task": .string(first.uuidString)], generation: 1)))
        await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.lifecycle.wake == .sent)
        #expect((daemon.requests("operator.reply").last?.params["error"] as? String)?.contains("without task") == true)
        let recorded = ActivityLogReader.read(folder: OperatorLaunch.folder(home: ports.home)).entries.last { $0.tool == "run_status" }
        #expect(recorded?.outcome != .ok && recorded?.result.contains("without task") == true)
        root.handle(.operatorRequest(.init(requestId: "all", operatorId: session.id.uuidString, tool: "run_status", arguments: [:], generation: 1)))
        await ports.work.settled()
        let result = daemon.requests("operator.reply").last?.params["result"] as? JSONValue
        #expect(result?["tasks"]?.arrayValue?.count == 2)
        #expect(h.workspace.state.operatorSession?.lifecycle == .open(since: world.now, wake: nil))
        root.stop()
    }
    @Test(arguments: [DeliveryCode?.some(.unsentInput), .some(.itermRefused), .some(.sessionClosed), .some(.unknown), nil])
    func freshCloseOnlyRollsBackForAKnownRefusalBeforeTheCloseWasAttempted(code: DeliveryCode?) async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        let session = OperatorSession.open(createdAt: world.now, conversation: "op"); world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let now = world.now; ports.clock.now = { now }
        var tab = OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "op")
        tab.contextTokens = 10_000; live.sessions = [tab]
        daemon.idleClosures = [Delivery(result: .refused, reason: "Idle close refused.", code: code)]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        tab.contextTokens = 150_000; live.sessions = [tab]
        await root.reconcile(); await ports.work.settled()
        let certain = code == .unsentInput
        // A deferred close puts the chat back open, saved; any other refusal leaves the renewal's close for the next pass.
        #expect(try h.file.load().operatorSession?.lifecycle == (certain ? .open(since: now, wake: nil) : .closing(then: .renew)))
        #expect(h.workspace.state.operatorSession?.generation == 1 && h.workspace.state.operatorSession?.window == "operator-window")
        #expect(daemon.requests("operator.revoke").isEmpty)
        let answer = await root.tools.respond(.init(requestId: "reply", operatorId: session.id.uuidString, tool: "run_status", arguments: [:], generation: 1))
        #expect((answer.message == nil) == certain)
        root.stop(); await ports.work.settled()
    }
    @Test func oracleChecksReadStandingInstructionsAndDiscardAnAnswerWhenTheyChange() async throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }; var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }; nonisolated(unsafe) let defaults = ports.preferences
        let profile = OperatorProfile(model: "opus", reasoning: "high", oracle: .init(isOn: true, agent: .claude, model: "oracle", reasoning: nil), instructions: "Never move tickets to Done.")
        OperatorProfileStore.save(profile, defaults); ports.profile = { profile }
        ports.oracle = OracleRunner(locate: { _ in "/synthetic/claude" }, run: { _, arguments, _, _, _ in
            #expect(arguments.joined(separator: " ").contains(profile.instructions))
            await MainActor.run { var changed = profile; changed.instructions = "Ask before any merge."; OperatorProfileStore.save(changed, defaults) }
            return ProcessOutput(status: 0, stdout: #"{"result":"YES"}"#, stderr: "", timedOut: false)
        })
        let root = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace), work: WorkInFlight(), ports: ports,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.start(); await ports.work.settled()
        let session = try #require(h.workspace.state.operatorSession)
        let answer = await root.gate.respond(.init(requestId: "shell", operatorId: session.id.uuidString, tool: "gate_command",
            arguments: ["command": "./deploy", "directory": .string(h.folder.path)], generation: session.generation))
        #expect(answer["decision"] == "deny")
        root.stop(); await ports.work.settled()
    }
    @Test func aLostCloseReplyCanFinishItsSavedHandoverAfterRestart() async throws {
        var world = SignalWorld(); var session = OperatorSession(createdAt: world.now)
        session.window = "already-closed"; session.lifecycle = .closing(then: .renew)
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let root = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace), work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.tabsKnown = true; root.sourceRegistrations = { _ in [] }
        root.start(); await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.generation == 2)
        #expect(h.workspace.state.operatorSession?.lifecycle == .idle)
        #expect(daemon.requests("window.close").isEmpty, "A missing window must be confirmed, never closed by an old number.")
        #expect(daemon.requests("window.createTask").isEmpty, "A recovered handover with no workload retires without opening another chat.")
        root.stop()
    }
    @Test func nativeHandoverClosesRevokesAndOpensOnOneLineWithTheSavedStatus() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, window: "old-window", conversation: "old-conversation")
        session.questions = [.init(id: "scope", task: id, text: "Which scope?", openedAt: world.now)]
        session.oracleRounds = [OracleRound(id: "waiting-round", tool: "answer_worker", stage: .delivered,
                                            critique: "Check the original scope before answering.", askedAt: world.now)]
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let now = world.now; ports.clock.now = { now }
        var tab = OperatorServiceFixtures.session("operator", window: "old-window", tag: session.id, state: .done, conversation: "old-conversation")
        tab.contextTokens = 50_000; live.sessions = [tab]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        #expect(daemon.requests("session.closeIdle").isEmpty)
        tab.contextTokens = 150_000; live.sessions = [tab]
        await root.reconcile(); await ports.work.settled()
        let names = daemon.requests.map(\.method)
        let close = try #require(names.firstIndex(of: "session.closeIdle")), revoke = try #require(names.firstIndex(of: "operator.revoke"))
        let open = try #require(names.firstIndex(of: "window.createTask"))
        #expect(close < revoke && revoke < open)
        #expect(h.workspace.state.operatorSession?.generation == 2)
        let folder = OperatorLaunch.folder(home: ports.home)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let text = try files.filter { $0.pathExtension == "json" || $0.pathExtension == "md" }.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        #expect(!text.contains("old-conversation"))
        // The fresh chat is launched with no message; its first is the chat_opened wake, typed once its tools connect,
        // and its first run_status reads the question and round the renewal kept.
        let launch = try #require(daemon.requests("window.createTask").last?.params["agentCommand"] as? String)
        #expect(!launch.contains("first-message") && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("first-message.md").path))
        #expect(root.waker.state == .pending(.chatOpened, session.id) && root.waker.waitsForTools)
        let status = OperatorDigest(state: h.workspace.state, at: now, oracleOn: true)
        #expect(status.questions.map(\.id) == ["scope"] && status.oracleRounds.map(\.id) == ["waiting-round"])
        root.stop()
    }
    @Test(arguments: [false, true]) func anOracleOffOnCycleDiscardsTheEarlierAnswer(shell: Bool) async throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        world.state.operatorSession?.launchPolicy = OperatorLaunch.userDecisionPolicy
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        nonisolated(unsafe) let defaults = ports.preferences
        let profile = OperatorProfile(model: "opus", reasoning: "high", oracle: .init(isOn: true, agent: .claude, model: "oracle", reasoning: nil))
        OperatorProfileStore.save(profile, defaults)
        ports.profile = { profile }
        ports.oracle = OracleRunner(locate: { _ in "/synthetic/claude" }, run: { _, _, _, _, _ in
            await MainActor.run {
                var changed = profile; changed.oracle.isOn = false
                OperatorProfileStore.save(changed, defaults)
                OperatorProfileStore.save(profile, defaults)
            }
            return ProcessOutput(status: 0, stdout: #"{"result":"YES"}"#, stderr: "", timedOut: false)
        })
        let root = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace), work: WorkInFlight(), ports: ports,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.start(); await ports.work.settled()
        await root.chat.ensure()
        let session = try #require(h.workspace.state.operatorSession)
        let request = OperatorRequest(requestId: "opinion", operatorId: session.id.uuidString,
            tool: shell ? "gate_command" : "ask_oracle", arguments: shell
                ? ["command": "./deploy", "directory": .string(h.folder.path)]
                : ["key": "check", "question": "Is this sound?", "context": "Inspect the current head."], generation: 1)
        if shell { #expect(await root.gate.respond(request)["decision"] == "deny") }
        else { #expect(await root.tools.respond(request).value?["status"] == "retry") }
        root.stop(); await ports.work.settled()
    }
    @Test func acceptingAWakeDoesNotMakeItsStillIdleSnapshotSafeToRotate() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let session = OperatorSession.open(createdAt: world.now, conversation: "op")
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let now = world.now; ports.clock.now = { now }
        var tab = OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "op")
        live.sessions = [tab]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        tab.contextTokens = 150_000; live.sessions = [tab]
        root.native.onTurn(id)
        await root.reconcile(); await ports.work.settled()
        #expect(!daemon.requests("session.deliver").isEmpty)
        #expect(daemon.requests("session.closeIdle").isEmpty, "The delivered wake has not been read yet.")
        root.handle(.operatorRequest(.init(requestId: "read", operatorId: session.id.uuidString, tool: "run_status", arguments: [:], generation: 1)))
        await ports.work.settled(); await root.reconcile(); await ports.work.settled()
        #expect(!daemon.requests("session.closeIdle").isEmpty)
        root.stop()
    }
}
