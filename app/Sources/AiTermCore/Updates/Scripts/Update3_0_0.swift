import Foundation

extension UpdateScript {
    static let update3_0_0 = UpdateScript(
        version: ReleaseVersion(major: 3, minor: 0, patch: 0),
        summary: "Requires native approval for user decisions and renews the Operator's shell gate."
    ) { context in
        context.state.edit("operatorSession") { session in
            session.fill("userDecisions", with: [])
            session.fill("launchPolicy", with: 0)
            let legacyQuestions = session["questions"]?.arrayValue ?? []
            var decisions = session["userDecisions"]?.arrayValue ?? []
            func retain(_ source: JSONValue, kind: String, binding: String, action: String = "") {
                guard let id = source["id"]?.stringValue, !decisions.contains(where: { $0["id"] == .string("legacy-referral-" + id) }) else { return }
                let at = source["openedAt"] ?? source["askedAt"] ?? .string("1970-01-01T00:00:00Z")
                var decision: JSONValue = ["id": .string("legacy-referral-" + id), "scope": .string(kind + ":" + binding),
                    "kind": .string(kind), "action": .string(action), "authority": "", "title": "Review legacy decision",
                    "text": "Propose the current action for native confirmation.", "details": [],
                    "reason": "The previous build did not authenticate this decision. A fresh native decision is required.",
                    "state": source["withdrawn"] == nil ? "invalidated" : "withdrawn", "openedAt": at, "updatedAt": at, "reported": true]
                for key in ["task", "stage", "ownership", "tab"] { decision[key] = source[key] }
                decision["candidateAnswer"] = source["answer"]; decision["withdrawalReason"] = source["withdrawn"]
                if kind == "shell", source["resolvedAt"] != nil || source["gateConsumedAt"] != nil {
                    decision["state"] = "withdrawn"
                    decision["withdrawalReason"] = source["withdrawn"] ?? "The previous command attempt is closed. A new attempt needs a fresh decision."
                }
                if kind == "worker" { decision["workerBinding"] = .string(binding) }
                if source["openedAt"] != nil { decision["chatQuestion"] = .string(id) }
                else if kind == "completion", legacyQuestions.contains(where: { $0["id"] == .string("done-" + id) }) {
                    decision["chatQuestion"] = .string("done-" + id)
                }
                decisions.append(decision)
            }
            for question in legacyQuestions {
                if let gate = question["gate"], let binding = try? gate.canonicalJSON() { retain(question, kind: "shell", binding: binding, action: binding) }
                else if let binding = question["workerBinding"]?.stringValue, question["deliveredAt"] == nil { retain(question, kind: "worker", binding: binding) }
            }
            for round in session["oracleRounds"]?.arrayValue ?? [] where round["stage"] == "unanswered" || round["stage"] == "ready" {
                guard let binding = round["askedEvidence"]?.stringValue,
                      let bytes = binding.data(using: .utf8), let identity = try? JSONDecoder().decode(JSONValue.self, from: bytes) else { continue }
                var source = round
                for key in ["task", "stage", "ownership", "tab"] { source[key] = identity[key] }
                if round["tool"] == "answer_worker" { retain(source, kind: "worker", binding: binding) }
                else if round["tool"] == "finish_stage" { retain(source, kind: "completion", binding: binding) }
            }
            session["userDecisions"] = .array(decisions)
            let represented = Set(decisions.compactMap { $0["chatQuestion"]?.stringValue })
            session.edit("questions") { questions in
                questions.editEach { question in
                    if question["gate"] != nil || represented.contains(question["id"]?.stringValue ?? ""), question["withdrawn"] == nil {
                        question["withdrawn"] = "The previous build did not authenticate this decision. Ask again."
                        if question["resolvedAt"] == nil { question["resolvedAt"] = question["openedAt"] ?? .int(0) }
                    }
                }
            }
        }
    }
}
