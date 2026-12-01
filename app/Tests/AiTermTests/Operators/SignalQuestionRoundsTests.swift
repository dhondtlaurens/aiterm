import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor @Suite struct SignalQuestionRoundsTests {
    private let question = QuestionRounds.Question(session: "s1", tab: "main", text: "Which retry key?", message: "Question: Which retry key?")

    @Test func aReplacedAndRestoredWorkerCannotReviveANativeApproval() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var current = question, deliveries = 0
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }, on: false)
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult,
            ports: .init(question: { _, _ in current }, deliver: { _, _, _ in deliveries += 1 }))
        let pending = try await rounds.answer(task: task, proposal: "Use A.")
        let key = try #require(pending["questionKey"]?.stringValue)
        let native = try #require(rounds.decisions.presentation(for: key)); native.respond(.approve)
        current.session = "replacement"; rounds.decisions.refresh()
        current = question; rounds.decisions.refresh()
        native.respond(.approve)
        #expect(try await rounds.answer(task: task, proposal: "Use A.")["status"] == "pending")
        #expect(deliveries == 0)
    }

    @Test(arguments: [false, true], [false, true])
    func referredWorkerAndCompletionObligationsSurviveWithdrawalDeclineAndChatPruning(completion: Bool, decline: Bool) async throws {
        var world = SignalWorld()
        let signal = world.signal(done: .init(source: .operator, description: "The retry check passes", query: ""))
        let task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var deliveries = 0
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in .critique("PERSON: Review the exact action.") }
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult,
            ports: .init(question: { _, _ in question }, deliver: { _, _, _ in deliveries += 1 }))
        func attempt(_ proposal: String) async throws -> JSONValue {
            if completion {
                switch try await rounds.complete(task: task, evidence: proposal, workerTurn: "The check passes.") {
                case .reply(let reply): return reply
                case .finish: return ["status": "finished"]
                }
            }
            return try await rounds.answer(task: task, proposal: proposal)
        }
        let first = try await attempt("Original proposal")
        let key = try #require(first["questionKey"]?.stringValue)
        let oldNative = try #require(rounds.decisions.presentation(for: key))
        if decline { oldNative.respond(.decline) }
        else { try rounds.withdrawQuestion(key: key, reason: "Dropped this attempt.") }
        for n in 0..<55 {
            try rounds.askYou(key: "ordinary-\(n)", task: nil, text: "Which summary?")
            try rounds.resolveQuestion(key: "ordinary-\(n)", answer: "The brief one.")
        }
        h.workspace.mutate { $0.pruneOperator(at: world.now) }
        let changed = try await attempt("Changed proposal")
        #expect(changed["status"] == .string(decline ? "declined" : "pending"))
        #expect(oracle.prompts.count == 1 && deliveries == 0)
        #expect(!rounds.decisions.showing)
        oldNative.respond(.approve)
        #expect(rounds.decisions.available.isEmpty)
        let next = try #require(changed["questionKey"]?.stringValue)
        let native = try #require(rounds.decisions.presentation(for: next))
        #expect(native.decision.details.contains { $0.text == "Changed proposal" })
        native.respond(.approve)
        let result = try await attempt("Changed proposal")
        #expect(result["status"] == .string(completion ? "finished" : "answered"))
        #expect(deliveries == (completion ? 0 : 1))
        #expect(try await attempt("Changed proposal")["status"] == "pending")
        #expect(oracle.prompts.count == 1)
    }

    @Test(arguments: [false, true]) func aRecordedAnswerCannotCrossToANewQuestionWithTheSameCaption(newSession: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var current = question, deliveries = 0
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }, on: false)
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult, ports: .init(
            question: { _, _ in current }, deliver: { _, _, _ in deliveries += 1 }))
        try rounds.askYou(key: "scope", task: task, text: current.text)
        try rounds.resolveQuestion(key: "scope", answer: "Use the payment ID.")
        if newSession { current.session = "replacement-session" } else { current.message += " A different tail beyond the caption." }
        await #expect(throws: (any Error).self) {
            try await rounds.answer(task: task, proposal: "Use the payment ID.", fromQuestion: "scope")
        }
        #expect(deliveries == 0)
    }

    @Test func disagreementStopsAfterThreeRoundsAndOnlyARecordedChatQuestionCounts() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var deliveries = 0
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in .critique("NO. IMPORTANT: that key changes.") }
        var calls: Int { oracle.prompts.count }
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult, ports: .init(
            question: { _, _ in question }, deliver: { _, _, _ in deliveries += 1 }))
        var challenge: String?
        for number in 1...3 {
            let result = try await rounds.answer(task: task, proposal: "Proposal \(number)", challenge: challenge)
            if number < 3 {
                #expect(result["status"] == "challenged")
                challenge = result["challengeId"]?.stringValue
            } else { #expect(result["status"] == "pending") }
        }
        let repeated = try await rounds.answer(task: task, proposal: "Try a different key.")
        #expect(repeated["status"] == "pending")
        #expect(calls == 3 && deliveries == 0)
        #expect(h.workspace.state.operatorSession?.waitingOnYou == 1)
        let key = try #require(repeated["questionKey"]?.stringValue)
        try rounds.askYou(key: key, task: task, text: question.text)
        try rounds.askYou(key: key, task: task, text: question.text)
        #expect(h.workspace.state.operatorSession?.waitingOnYou == 1)
        try rounds.resolveQuestion(key: key, answer: "Use the payment ID.")
        #expect(h.workspace.state.operatorSession?.waitingOnYou == 1)
        let candidate = try await rounds.answer(task: task, proposal: "Use the payment ID.", fromQuestion: key)
        let current = try #require(candidate["questionKey"]?.stringValue)
        let native = try #require(rounds.decisions.presentation(for: current))
        native.respond(.approve)
        let answer = try await rounds.answer(task: task, proposal: "Use the payment ID.", fromQuestion: current)
        #expect(answer["status"] == "answered" && calls == 3 && deliveries == 1)
        #expect(h.workspace.state.operatorSession?.userDecisions.contains { $0.state == .consumed } == true)
        #expect(OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: true).questions.isEmpty)
    }

    @Test(arguments: [false, true]) func theOracleBeingOffOrCallingItThePersonsDecisionAsksInChat(oracleOn: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var delivered = false
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }, on: oracleOn) { _ in .critique("PERSON This is a product decision.") }
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult, ports: .init(
            question: { _, _ in question }, deliver: { _, _, _ in delivered = true }))
        let result = try await rounds.answer(task: task, proposal: "Choose A.")
        #expect(result["status"] == "pending" && !delivered && oracle.prompts.count == (oracleOn ? 1 : 0))
        #expect(result["reason"]?.stringValue == (oracleOn ? "PERSON This is a product decision." : "The Oracle is off."))
    }

    @Test func parallelKeysCannotAnswerTheSameWorkerQuestionTwice() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let entered = TestLatch(), release = TestLatch()
        var calls = 0, deliveries = 0
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in
            calls += 1
            if calls == 1 { entered.signal(); await release.wait() }
            return .critique("YES. Fine.")
        }
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult, ports: .init(
            question: { _, _ in question }, deliver: { _, _, _ in deliveries += 1 }))
        let first = Task { try await rounds.answer(task: task, proposal: "Use A.") }
        await entered.wait()
        let second = try await rounds.answer(task: task, proposal: "Use B.")
        #expect(second["status"] == "pending")
        release.signal(); _ = try await first.value
        #expect(calls == 1 && deliveries == 1)
    }

    @Test func replacingTheOperatorSessionDuringAnOracleReadCannotDeliverAnOldAnswer() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var delivered = false
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in
            h.workspace.mutate { $0.operatorSession?.generation += 1 }
            return .critique("YES. Fine.")
        }
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult, ports: .init(
            question: { _, _ in question }, deliver: { _, _, _ in delivered = true }))
        await #expect(throws: ActionUnavailable.self) { try await rounds.answer(task: task, proposal: "Answer.") }
        #expect(!delivered)
    }

    @Test func aTakeoverDuringTheOracleReadPreventsBothDeliveryAndAQuestion() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var delivered = false
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in
            h.workspace.mutate { $0.takeOver(task) }
            return .critique("YES. Fine.")
        }
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult, ports: .init(
            question: { _, _ in question }, deliver: { _, _, _ in delivered = true }))
        await #expect(throws: ActionUnavailable.self) { try await rounds.answer(task: task, proposal: "Answer.") }
        #expect(!delivered && h.workspace.state.operatorSession?.waitingOnYou == 0)
    }

    /// A check whose Oracle settings changed while it ran is discarded: the Operator proposes again, and nothing
    /// goes to the worker or the person.
    @Test func aWorkerAnswerWhoseSettingsChangedReturnsRetryAndDeliversNothing() async throws {
        var world = SignalWorld(); let signal = world.signal(), task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var delivered = false
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now })
        oracle.answer = { [unowned oracle] _ in oracle.settings.instructions = "Ask before any merge."; return .critique("YES. Fine.") }
        let rounds = QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult, ports: .init(
            question: { _, _ in question }, deliver: { _, _, _ in delivered = true }))
        let result = try await rounds.answer(task: task, proposal: "Answer.")
        #expect(result["status"] == "retry")
        #expect(result["next"] == "The Oracle's settings or the standing instructions changed during its check. Call run_status and propose again without challengeId, with a new key.")
        #expect(!delivered && h.workspace.state.operatorSession?.oracleRounds.isEmpty == true)
        oracle.answer = { _ in .critique("YES. Fine.") }
        #expect(try await rounds.answer(task: task, proposal: "Answer.")["status"] == "answered" && delivered)
    }
}
