import Foundation
import Testing
@testable import AiTermCore

@Suite struct Update3_0_0Tests {
    @Test func settledLegacyGateHistoryCreatesNoWaitingOrWork() throws {
        let at: JSONValue = "2026-11-20T08:00:00Z"
        var questions: [JSONValue] = []
        for n in 0..<4 {
            var question: JSONValue = ["id": .string("closed-\(n)"), "gate": ["command": .string("./inspect-\(n)"), "directory": "/synthetic"],
                "openedAt": at, "resolvedAt": at, "answer": n == 1 ? "No" : "Yes"]
            if n == 0 { question["gateConsumedAt"] = at }
            if n == 3 { question["withdrawn"] = "Already dropped." }
            questions.append(question)
        }
        var context = UpdateContext(state: ["operatorSession": ["questions": .array(questions), "oracleRounds": []]], defaults: ScratchDefaults.make(),
            supportDirectory: FileManager.default.temporaryDirectory, home: FileManager.default.temporaryDirectory)
        try UpdateScript.update3_0_0.run(&context)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let native = try decoder.decode([OperatorUserDecision].self, from: JSONEncoder().encode(context.state["operatorSession"]!["userDecisions"]!))
        #expect(native.count == 4 && native.allSatisfy { !$0.needsYou && $0.authority.isEmpty })
        var state = AppState.empty; state.operatorSession = OperatorSession(createdAt: Date()); state.operatorSession?.userDecisions = native
        #expect(!state.operatorHasWork && state.currentOperatorQuestions.isEmpty)
        #expect(state.operatorSession?.waitingOnYou == 0)
    }
    @Test func legacyWorkerAndCompletionReferralsRemainUserOnlyEvenAfterChatPruning() throws {
        let task = "E7A1C0DE-0000-4000-8000-000000000004"
        let worker = try JSONValue.object(["task": .string(task), "stage": 1, "ownership": 0, "session": "worker", "tab": "main", "fingerprint": "synthetic"]).canonicalJSON()
        let completion = try JSONValue.object(["task": .string(task), "stage": 1, "ownership": 0, "done": "operator"]).canonicalJSON()
        var context = UpdateContext(state: ["operatorSession": ["questions": [["id": "worker-old", "task": .string(task), "stage": 1, "ownership": 0,
            "workerBinding": .string(worker), "answer": "The user said yes.", "openedAt": "2026-11-20T08:00:00Z"]],
            "oracleRounds": [["id": "done-old", "tool": "finish_stage", "stage": "unanswered", "askedEvidence": .string(completion), "askedAt": "2026-11-20T08:00:00Z"]]]],
            defaults: ScratchDefaults.make(), supportDirectory: FileManager.default.temporaryDirectory, home: FileManager.default.temporaryDirectory)
        try UpdateScript.update3_0_0.run(&context)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let native = try decoder.decode([OperatorUserDecision].self, from: JSONEncoder().encode(context.state["operatorSession"]!["userDecisions"]!))
        #expect(native.map(\.kind) == [.worker, .completion])
        #expect(native.allSatisfy { $0.state == .invalidated && $0.authority.isEmpty && $0.task?.uuidString == task })
        #expect(native[0].scope == "worker:" + worker && native[1].scope == "completion:" + completion)
        var session = OperatorSession(createdAt: Date()); session.userDecisions = native
        session.prune()
        #expect(session.latestUserDecisions == native)
        let once = context.state; try UpdateScript.update3_0_0.run(&context)
        #expect(context.state == once)
    }
    @Test func legacyAnswersGainNoPermissionAndAnOpenOperatorMustRenew() throws {
        var context = UpdateContext(state: ["operatorSession": ["id": "operator", "generation": 2,
            "lifecycle": ["kind": "open", "value": ["since": 0]],
            "questions": [["id": "gate-old", "gate": ["command": "./inspect", "directory": "/synthetic"], "answer": "allow", "resolvedAt": 0]],
            "oracleRounds": []]], defaults: ScratchDefaults.make(),
            supportDirectory: FileManager.default.temporaryDirectory, home: FileManager.default.temporaryDirectory)
        try UpdateScript.update3_0_0.run(&context)
        let decisions = try #require(context.state["operatorSession"]?["userDecisions"]?.arrayValue)
        #expect(decisions.count == 1 && decisions.first?["state"] == "withdrawn")
        #expect(decisions.first?["candidateAnswer"] == "allow" && decisions.first?["authority"] == "")
        #expect(context.state["operatorSession"]?["launchPolicy"] == 0)
        #expect(context.state["operatorSession"]?["questions"]?.arrayValue?.first?["withdrawn"] != nil)
        let once = context.state
        try UpdateScript.update3_0_0.run(&context)
        #expect(context.state == once)
    }
}
