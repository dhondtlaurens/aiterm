import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor @Suite struct SignalOperatorLifetimeTests {
    @Test(.blocking) func reopeningTheOperatorClearsItsLegacyClientNotice() async throws {
        var world = SignalWorld()
        var session = OperatorSession.open(createdAt: world.now, window: nil, conversation: "saved-chat")
        session.questions = [.init(id: "global", task: nil, text: "Which project?", openedAt: world.now)]
        world.state.operatorSession = session
        let saved = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let home = h.folder.appendingPathComponent("home")
        let resources = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provider = HookClientRuntimeProvider(resources: resources, findPython: { HookClientRuntime.fixture.python })
        var shown: OperationIssue?
        let defaults = ScratchDefaults.make()
        let agents = AgentIntegrations(harnessHome: home, bundledResourcesURL: resources, locateAgents: { [.claude] },
                                       rememberedModels: { [:] }, defaults: defaults, clientRuntime: provider,
                                       upgradeNotice: { names, needsOperator in shown = AgentIntegrations.upgradeIssue(names, operatorNeedsReload: needsOperator) })
        let prepared = try await BackgroundWork.run {
            try OperatorLaunch.prepare(session: saved, profile: OperatorServiceFixtures.profile(), runtime: .fixture, home: home)
        }
        try Data("synthetic legacy client".utf8).write(to: prepared.folder.appendingPathComponent("mcp.json"))
        await agents.refreshUpgradeNotice()
        #expect(shown?.reason?.contains("Operator: close and reopen") == true)
        var ports = OperatorPorts.live(home: home, git: GitRunner.hermetic(), jiraSettings: { nil }, agents: agents, preferences: defaults)
        ports.notifications = RecordingNotifications(); ports.pause = .never; ports.network = .none
        ports.profile = { OperatorServiceFixtures.profile() }; ports.installedVersions = { _ in [:] }
        ports.operatorVersion = { "2.1.301" }
        let daemon = RecordingDaemon()
        let root = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace), work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        defer { root.stop() }
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start()
        try await root.chat.open(); await ports.work.settled()
        #expect(!daemon.requests("window.createTask").isEmpty)
        #expect(shown == nil, "the real reopen path must clear the notice without a test-only refresh")
    }

    @Test func aFreshChatNeverReadsQuestionsFromCompletedWorkInItsFirstStatus() async throws {
        var world = SignalWorld(); let signal = world.signal(), done = world.workingTask(signal: signal)
        _ = world.workingTask(signal: signal)
        world.state.updateSignalTask(done) { $0.phase = .done; $0.thenApplied = true }
        let askedAt = world.now
        world.state.operatorSession?.questions = [.init(id: "obsolete", task: done, text: "Old scope?", openedAt: askedAt)]
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let ports = OperatorPorts.scratch(); defer { try? FileManager.default.removeItem(at: ports.home) }
        let root = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace), work: WorkInFlight(), ports: ports,
            daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        var counts: [Int] = []
        root.chat.keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { _ in }, revoke: { _ in },
            open: { _ in
                counts.append(OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: false).waitingOnYou); return "operator-window"
            }))
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        #expect(counts == [0])
        root.stop()
    }

    @Test func configuredSignalsPollWithoutOpeningAnEmptyChat() async throws {
        var world = SignalWorld(); _ = world.signal()
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        let reader = EmptySignalReader()
        root.sourceRegistrations = { signals in signals.map { signal in
            SignalPoller.Registration(id: signal.id, sourceHost: "jira.example", readKey: "tickets", isJira: true, reader: reader)
        } }
        root.tabsKnown = true; root.start(); await ports.work.settled()
        await root.reconcile(); await ports.work.settled()
        #expect(await reader.reads > 0)
        #expect(daemon.requests("window.createTask").isEmpty)
        #expect(!SignalOperatorRowValue.make(state: h.workspace.state, sessions: []).shown)
        root.stop()
    }

    @Test func theLastTaskDoneClosesRevokesAndLeavesSignalsWatching() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        var session = OperatorSession.open(createdAt: world.now, conversation: "old-chat")
        session.questions = [.init(id: "old-question", task: task, text: "Already finished?", openedAt: world.now)]
        world.state.operatorSession = session
        world.state.updateSignalTask(task) { $0.phase = .done; $0.thenApplied = true }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "old-chat")]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        await root.reconcile(); await ports.work.settled()
        let names = daemon.requests.map(\.method)
        let close = try #require(names.firstIndex(of: "session.closeIdle"))
        let revoke = try #require(names.firstIndex(of: "operator.revoke"))
        #expect(close < revoke)
        #expect(daemon.requests("window.createTask").isEmpty)
        #expect(h.workspace.state.operatorSession?.window == nil)
        #expect(h.workspace.state.operatorSession?.conversation == nil)
        #expect(h.workspace.state.operatorSession?.waitingOnYou == 0)
        #expect(h.workspace.state.operatorSession?.lifecycle == .idle && h.workspace.state.operatorSession?.generation == 2)
        #expect(h.workspace.state.signals.count == 1 && h.workspace.state.tasks.count == 1)
        #expect(!SignalOperatorRowValue.make(state: h.workspace.state, sessions: live.sessions).shown)
        root.stop()
    }

    @Test(arguments: [TaskPhase.done, .archived])
    func completedTasksAndTheirOldQuestionsCannotKeepNeedsYouVisible(phase: TaskPhase) {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        world.state.updateSignalTask(task) { $0.phase = phase; $0.thenApplied = true }
        let askedAt = world.now
        world.state.operatorSession?.questions = [.init(id: "obsolete", task: task, text: "A finished question", openedAt: askedAt)]
        let row = SignalOperatorRowValue.make(state: world.state, sessions: [])
        #expect(!row.shown && row.status != .needsInput)
        #expect(SignalQuestionNotification.make(state: world.state) == nil)
    }

    @Test func aMatchDuringTheLastChatsCloseStartsFreshAndIsNotLost() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let session = OperatorSession.open(createdAt: world.now, conversation: "old-chat")
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "old-chat")]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        h.workspace.mutate { $0.updateSignalTask(task) { $0.phase = .done; $0.thenApplied = true } }
        let closing = TestLatch(), release = TestLatch()
        daemon.beforeReply = { method in if method == "session.closeIdle" { closing.signal(); await release.wait() } }
        let pass = Task { await root.reconcile() }
        await closing.wait()
        let newIDs = root.router.apply(signals: [signal], read: SignalRead(items: [world.ticket("PAY-2")], complete: true))
        #expect(newIDs.count == 1)
        release.signal(); await pass.value; await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.generation == 2)
        #expect(h.workspace.state.operatorSession?.conversation == nil)
        #expect(h.workspace.state.operatorSession?.window == "reopened" && h.workspace.state.operatorSession?.lifecycle.isOpen == true)
        // The retired generation's token is revoked for good: the next chat registers as the next generation.
        #expect(daemon.requests("operator.revoke").map { $0.params["generation"] as? Int } == [1])
        #expect(daemon.requests("operator.register").last?.params["generation"] as? Int == 2)
        #expect(h.workspace.state.task(id: newIDs[0])?.signalTask?.keepsOperatorSession == true)
        let names = daemon.requests.map(\.method)
        #expect(try #require(names.firstIndex(of: "session.closeIdle")) < #require(names.firstIndex(of: "operator.revoke")))
        #expect(try #require(names.firstIndex(of: "operator.revoke")) < #require(names.firstIndex(of: "window.createTask")))
        root.stop()
    }

    @Test func aScheduledRealCadenceReconcileRetiresAfterTheLastTask() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let session = OperatorSession.open(createdAt: world.now, conversation: "chat")
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch(); let clock = TestClock(world.now)
        ports.clock.now = { clock.now }
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let tab = OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "chat")
        live.sessions = [tab]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        h.workspace.mutate { $0.updateSignalTask(task) { $0.phase = .done; $0.thenApplied = true } }
        clock.advance(by: 60)
        root.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [tab], usage: .empty)))
        await ports.work.settled()
        #expect(daemon.requests("session.closeIdle").count == 1)
        #expect(h.workspace.state.operatorSession?.window == nil)
        root.stop()
    }

    @Test func anIdlePausedOperatorCanResumeWithoutCreatingAnEmptyChat() async throws {
        var world = SignalWorld(); _ = world.signal()
        var session = OperatorSession.open(createdAt: world.now, conversation: "chat"); session.paused = true
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon(), ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        live.sessions = [OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, state: .done, conversation: "chat")]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.window == nil && h.workspace.state.operatorSession?.paused == true)
        await root.setPaused(false); await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.paused == false)
        #expect(daemon.requests("window.createTask").isEmpty)
        root.stop()
    }

    @Test func switchingOperatorAgentClosesRevokesOldHarnessAndOpensReplacement() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        let session = OperatorSession.open(createdAt: world.now, conversation: "claude-chat")
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        nonisolated(unsafe) let defaults = ports.preferences
        let claudeProfile = OperatorProfile(agent: .claude, model: "claude-opus-5-5", reasoning: "high")
        OperatorProfileStore.save(claudeProfile, defaults)
        ports.profile = { OperatorProfileStore.saved(defaults) ?? claudeProfile }
        ports.installedVersions = { _ in [.claude: "2.1.301", .codex: "0.174.0"] }
        let claudeTab = OperatorServiceFixtures.session("operator", window: "operator-window", tag: session.id, agent: .claude, state: .done, conversation: "claude-chat")
        live.sessions = [claudeTab]
        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.agent == .claude && h.workspace.state.operatorSession?.generation == 1)

        // Switch Settings › Operator to Codex while Claude is open.
        OperatorProfileStore.save(OperatorProfile(agent: .codex, model: "gpt-6-astra", reasoning: "medium"), defaults)
        await ports.work.settled()

        let updated = try #require(h.workspace.state.operatorSession)
        #expect(updated.agent == .codex)
        #expect(updated.generation == 2)
        #expect(updated.lifecycle.isOpen)
        let names = daemon.requests.map(\.method)
        #expect(try #require(names.firstIndex(of: "session.closeIdle")) < #require(names.firstIndex(of: "operator.revoke")))
        #expect(try #require(names.firstIndex(of: "operator.revoke")) < #require(names.firstIndex(of: "window.createTask")))
        let createdCommand = try #require(daemon.requests("window.createTask").last?.params["agentCommand"] as? String)
        #expect(createdCommand.hasPrefix(". "))
        root.stop()
    }

    @Test func switchingOperatorAgentRecoversFromFailedOpeningSession() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        var session = OperatorSession(createdAt: world.now, agent: .claude)
        session.lifecycle = .opening
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        try FileManager.default.createDirectory(at: ports.home, withIntermediateDirectories: true)
        // Corrupt Claude's trust file so Claude preparation fails and leaves lifecycle in `.opening`.
        try Data("{not json".utf8).write(to: ports.home.appendingPathComponent(".claude.json"))
        nonisolated(unsafe) let defaults = ports.preferences
        let claudeProfile = OperatorProfile(agent: .claude, model: "claude-opus-5-5", reasoning: "high")
        OperatorProfileStore.save(claudeProfile, defaults)
        ports.profile = { OperatorProfileStore.saved(defaults) ?? claudeProfile }
        ports.installedVersions = { _ in [.claude: "2.1.301", .codex: "0.174.0"] }

        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()
        #expect(h.workspace.state.operatorSession?.lifecycle == .opening)
        #expect(h.workspace.state.operatorSession?.agent == .claude)
        #expect(daemon.requests("window.createTask").isEmpty)

        // Switching Settings › Operator to Codex hands over the failed `.opening` generation and launches Codex.
        OperatorProfileStore.save(OperatorProfile(agent: .codex, model: "gpt-6-astra", reasoning: "medium"), defaults)
        await ports.work.settled()

        let updated = try #require(h.workspace.state.operatorSession)
        #expect(updated.agent == .codex)
        #expect(updated.generation == 2)
        #expect(updated.lifecycle.isOpen)
        let names = daemon.requests.map(\.method)
        #expect(try #require(names.firstIndex(of: "operator.revoke")) < #require(names.firstIndex(of: "window.createTask")))
        let createdCommand = try #require(daemon.requests("window.createTask").last?.params["agentCommand"] as? String)
        #expect(createdCommand.hasPrefix(". "))
        root.stop()
    }

    @Test func claudeOperatorOpenForwardsStatusLineResourceIntoGateSettings() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let live = LiveSessions(workspace: h.workspace), daemon = RecordingDaemon()
        var ports = OperatorPorts.scratch()
        defer { try? FileManager.default.removeItem(at: ports.home) }
        try FileManager.default.createDirectory(at: ports.home, withIntermediateDirectories: true)
        let shim = ports.home.appendingPathComponent("aiterm-statusline.sh")
        try "#!/bin/sh\n# AiTerm status-line schema: 2\nexit 0\n".write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        let transport = ports.home.appendingPathComponent("hook-transport.sh")
        try "#!/bin/sh\n# AiTerm hook transport schema: 1\n".write(to: transport, atomically: true, encoding: .utf8)
        ports.operatorResources = { [.claude: shim.path] }
        nonisolated(unsafe) let defaults = ports.preferences
        let claudeProfile = OperatorProfile(agent: .claude, model: "claude-opus-5-5", reasoning: "high")
        OperatorProfileStore.save(claudeProfile, defaults)
        ports.profile = { OperatorProfileStore.saved(defaults) ?? claudeProfile }
        ports.installedVersions = { _ in [.claude: "2.1.301"] }

        let root = SignalOperatorController(workspace: h.workspace, live: live, work: WorkInFlight(), ports: ports,
            daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }; root.tabsKnown = true; root.start(); await ports.work.settled()

        let session = try #require(h.workspace.state.operatorSession)
        #expect(session.lifecycle.isOpen)
        let gateFile = OperatorLaunch.clientFolder(for: session, in: OperatorLaunch.folder(home: ports.home))
            .appendingPathComponent(OperatorLaunch.gateFile)
        let gateJSON = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: gateFile)) as? [String: Any])
        let statusLine = try #require(gateJSON["statusLine"] as? [String: Any])
        #expect((statusLine["command"] as? String)?.contains(shim.path) == true)
        root.stop()
    }
}

private actor EmptySignalReader: SignalSourceReader {
    var reads = 0
    func poll(since: Date?, full: Bool) async throws -> SignalRead {
        reads += 1
        return SignalRead(items: [], complete: true)
    }
}
