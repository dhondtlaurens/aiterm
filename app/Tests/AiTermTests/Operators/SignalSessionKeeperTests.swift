import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor @Suite struct SignalSessionKeeperTests {
    @Test func anIdleSessionSavesItsNextOpeningBeforeCallingTheDaemon() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        world.state.operatorSession?.generation = 2
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { _ in }, revoke: { _ in }, open: { session in
                let saved = try h.file.load().operatorSession
                #expect(session.generation == 2 && saved?.generation == 2)
                #expect(saved?.lifecycle == .opening)
                throw ActionUnavailable("The opening reply was lost")
            }))
        await keeper.ensure()
        #expect(h.workspace.state.operatorSession?.lifecycle == .opening)
    }

    /// An opening whose reply was lost is still saved as opening; after a restart the same generation opens,
    /// and the chat is saved open since then.
    @Test func aLostOpeningOpensTheSameGenerationAfterARestart() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let lost = FixtureValue(true)
        var opened: [Int] = []
        let ports = OperatorSessionKeeper.Ports(canOpen: { true }, close: { _ in Issue.record("Nothing to close") },
            revoke: { _ in Issue.record("Nothing to revoke") }, open: { session in
                opened.append(session.generation)
                if lost.value { throw ActionUnavailable("The opening reply was lost") }
                return "chat-window"
            })
        await OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: ports).ensure()
        lost.value = false; try h.workspace.load()
        #expect(h.workspace.state.operatorSession?.lifecycle == .opening)
        await OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: ports).ensure()
        #expect(opened == [1, 1])
        let saved = try h.file.load().operatorSession
        #expect(saved?.window == "chat-window" && saved?.lifecycle == .open(since: world.now, wake: nil))
    }

    @Test func retirementAdoptsAnUnrecordedOpeningBeforeClosingAndRevoking() async throws {
        var world = SignalWorld()
        var session = OperatorSession(createdAt: world.now); session.lifecycle = .opening
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var events: [String] = []
        let keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { window in
                let saved = try h.file.load().operatorSession
                #expect(saved?.window == window && saved?.lifecycle == .closing(then: .retire))
                events.append("close " + window)
            }, revoke: { _ in events.append("revoke") }, open: { _ in
                Issue.record("Recovery must adopt and retire, not create a chat"); return "unexpected"
            }, existingWindow: { saved in
                #expect(saved.id == session.id && saved.lifecycle == .opening)
                events.append("adopt"); return "orphan-window"
            }))
        await keeper.finishIfIdle(idle: true)
        #expect(events == ["adopt", "close orphan-window", "revoke"])
        #expect(h.workspace.state.operatorSession?.generation == 2 && h.workspace.state.operatorSession?.window == nil)
        #expect(h.workspace.state.operatorSession?.lifecycle == .idle)
    }

    @Test func aRealGlobalQuestionKeepsItsChatUntilAnswered() async throws {
        var world = SignalWorld()
        var session = OperatorSession.open(createdAt: world.now, window: "question-window")
        session.questions = [.init(id: "global", task: nil, text: "Which project should future signals use?", openedAt: world.now)]
        world.state.operatorSession = session
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var closed = 0
        let keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { _ in closed += 1 }, revoke: { _ in },
            open: { _ in Issue.record("No chat is needed after the answer"); return "unexpected" }))
        await keeper.finishIfIdle(idle: true)
        #expect(closed == 0 && SignalQuestionNotification.make(state: h.workspace.state) != nil)
        let answeredAt = world.now
        h.workspace.mutate { $0.operatorSession?.questions[0].resolvedAt = answeredAt }
        await keeper.finishIfIdle(idle: true)
        #expect(closed == 1 && h.workspace.state.operatorSession?.window == nil)
    }

    @Test func retirementSurvivesAFailedRevokeAndRestartWithoutOpeningAnotherChat() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        world.state.updateSignalTask(task) { $0.phase = .done; $0.thenApplied = true }
        world.state.operatorSession = .open(createdAt: world.now, window: "old-window")
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let fail = FixtureValue(true)
        var events: [String] = []
        let ports = OperatorSessionKeeper.Ports(canOpen: { true },
            close: { _ in events.append("close") }, revoke: { _ in
                #expect(try h.file.load().operatorSession?.lifecycle == .revoking(then: .retire))
                if fail.value { throw ActionUnavailable("Revoke failed") }; events.append("revoke")
            }, open: { _ in Issue.record("A finished workload must not open a chat"); return "unexpected" })
        let first = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: ports)
        await first.finishIfIdle(idle: true)
        #expect(h.workspace.state.operatorSession?.lifecycle == .revoking(then: .retire))
        #expect(h.workspace.state.operatorSession?.window == nil)
        fail.value = false; try h.workspace.load()
        let restarted = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: ports)
        await restarted.finishIfIdle(idle: false)
        #expect(events == ["close", "revoke"])
        #expect(h.workspace.state.operatorSession?.generation == 2)
        #expect(try h.file.load().operatorSession?.lifecycle == .idle)
    }

    @Test func aFreshSessionClosesBeforeRevokingAndCarriesOpenQuestions() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        world.state.operatorSession = .open(createdAt: world.now, window: "old-window", conversation: "old-conversation")
        let asked = OperatorSession.Question(id: "q", task: task, text: "Choose the scope", openedAt: world.now)
        world.state.operatorSession?.questions = [asked]
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var events: [String] = []
        let keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { window in events.append("close " + window) },
            revoke: { _ in events.append("revoke") }, open: { session in
                events.append("open")
                #expect(session.generation == 2 && session.conversation == nil)
                // What the fresh chat's first run_status reads.
                let status = OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: true)
                #expect(status.waitingOnYou == 1 && status.questions.first?.id == "q")
                let saved = try h.file.load()
                #expect(saved.operatorSession?.generation == 2)
                return "fresh-window"
            }))
        await keeper.freshIfDue(contextTokens: 150_000, idle: false)
        #expect(events.isEmpty)
        await keeper.freshIfDue(contextTokens: 150_000, idle: true)
        #expect(events == ["close old-window", "revoke", "open"])
        #expect(h.workspace.state.operatorSession?.window == "fresh-window")
        #expect(try h.file.load().operatorSession?.lifecycle == .open(since: world.now, wake: nil))
    }

    /// Only the chat that tried a gated command can retry it: when its generation ends, its open gate
    /// questions close as withdrawn, never as allowed, and the fresh chat inherits only real questions.
    @Test func aRenewalWithdrawsTheOldChatsGateQuestions() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        world.state.operatorSession = .open(createdAt: world.now, window: "old-window", conversation: "old-conversation")
        let at = world.now
        var gated = OperatorSession.Question(id: "gate-1", task: nil, text: "May the Operator run this command?", openedAt: at)
        gated.gate = GateRequest(command: "./deploy", directory: "/synthetic")
        world.state.operatorSession?.questions = [gated, .init(id: "q", task: task, text: "Choose the scope", openedAt: at)]
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let workerQuestion = QuestionRounds.Question(session: "worker", tab: "main", text: "Which cap?", message: "Question: Which cap?")
        let binding = QuestionRounds.binding(task: task, stage: 1, ownership: 0, question: workerQuestion)
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, workerBinding: { _, _ in binding })
        let shell = OperatorUserDecisions.Candidate.shell(command: "./deploy", directory: "/synthetic", reason: "Review.")
        let shellPending = try decisions.check(shell)
        let oldNative = try #require(decisions.presentation(for: shellPending.decision.id)); oldNative.respond(.approve)
        let item = try #require(h.workspace.state.task(id: task))
        let worker = OperatorUserDecisions.Candidate.worker(task: item, question: workerQuestion, binding: binding, proposal: "Three retries.", reason: "Review.")
        let workerPending = try decisions.check(worker)
        let workerNative = try #require(decisions.presentation(for: workerPending.decision.id)); workerNative.respond(.decline)
        let keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { _ in }, revoke: { _ in }, open: { _ in
                let status = OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: true)
                #expect(status.waitingOnYou == 1 && status.questions.map(\.id) == ["q"])
                return "fresh-window"
            }))
        await keeper.freshIfDue(contextTokens: 150_000, idle: true)
        let saved = try #require(try h.file.load().operatorSession)
        #expect(saved.generation == 2 && saved.waitingOnYou == 1)
        let gate = try #require(saved.questions.first { $0.id == "gate-1" })
        #expect(gate.resolvedAt == world.now && gate.withdrawn != nil && gate.answer == nil && gate.gateConsumedAt == nil)
        #expect(saved.userDecisions.allSatisfy { $0.kind != .shell })
        #expect(!decisions.hasReferral(shell.scope) && decisions.available.isEmpty)
        oldNative.respond(.approve)
        #expect(decisions.available.isEmpty)
        #expect(try decisions.check(worker).decision.state == .declined)
        var consults = 0
        let freshGate = SignalShellGate(workspace: h.workspace, folder: h.folder, now: { world.now }, validate: { request in
            guard request.generation == h.workspace.state.operatorSession?.generation else { throw ActionUnavailable("Old authority.") }
        }, consult: { _ in consults += 1; return .agreed("YES", round: 1) }, decisions: decisions)
        let fresh = OperatorRequest(requestId: "fresh", operatorId: saved.id.uuidString, tool: "gate_command",
            arguments: ["command": "./deploy", "directory": "/synthetic"], generation: saved.generation)
        #expect(await freshGate.respond(fresh)["decision"] == "allow" && consults == 1)
    }

    @Test func aFailedCloseKeepsTheOldTokenAndTheIntentSurvivesARestart() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        world.state.operatorSession = .open(createdAt: world.now, window: "old-window")
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let fail = FixtureValue(true)
        var revoked = 0, opened = 0
        let ports = OperatorSessionKeeper.Ports(canOpen: { true },
            close: { _ in if fail.value { throw ActionUnavailable("Couldn’t close") } }, revoke: { _ in revoked += 1 },
            open: { _ in opened += 1; return "new-window" })
        let first = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: ports)
        await first.freshIfDue(contextTokens: 150_000, idle: true)
        #expect(revoked == 0 && opened == 0)
        fail.value = false
        try h.workspace.load()
        #expect(h.workspace.state.operatorSession?.window == "old-window" && h.workspace.state.operatorSession?.lifecycle == .closing(then: .renew))
        let restarted = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: ports)
        await restarted.ensure()
        #expect(revoked == 1 && opened == 1 && h.workspace.state.operatorSession?.generation == 2)
    }

    /// An established chat whose window was closed stays closed until it is asked back: the person
    /// choosing its row, or the Operator having something to type into it. Then it opens once, resuming
    /// its conversation in the same generation.
    @Test func anEstablishedChatWithoutAWindowOpensOnlyWhenAskedBack() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        world.state.operatorSession = .open(createdAt: world.now, window: nil, conversation: "chat-conversation")
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var opened: [OperatorSession] = [], reports: [String] = []
        let keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { _ in Issue.record("Nothing to close") }, revoke: { _ in Issue.record("Nothing to revoke") },
            open: { session in opened.append(session); return "chat-window" }))
        keeper.failed = { reports.append("failed " + $0) }
        keeper.succeeded = { reports.append("succeeded") }

        await keeper.ensure()
        #expect(opened.isEmpty && reports.isEmpty, "it opens nothing and reports nothing")
        #expect(h.workspace.state.operatorSession?.window == nil && h.workspace.state.operatorSession?.lifecycle.isOpen == true)

        await keeper.ensure(reopen: true)
        #expect(opened.map(\.conversation) == ["chat-conversation"] && opened.map(\.generation) == [1])
        #expect(h.workspace.state.operatorSession?.window == "chat-window" && reports == ["succeeded"])

        await keeper.ensure(reopen: true)
        #expect(opened.count == 1, "a chat with its window is left be")
    }

    /// A new generation, the first chat of a workload or a renewal, opens whether or not it was asked back.
    @Test func aNewGenerationOpensWhateverReopenSays() async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        world.state.operatorSession?.lifecycle = .opening
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var opened = 0
        let keeper = OperatorSessionKeeper(workspace: h.workspace, now: { world.now }, ports: .init(
            canOpen: { true }, close: { _ in }, revoke: { _ in }, open: { _ in opened += 1; return "new-window" }))
        await keeper.ensure()
        #expect(opened == 1 && h.workspace.state.operatorSession?.window == "new-window")
    }
}
