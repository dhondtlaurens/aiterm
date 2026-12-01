import Foundation
import AiTermCore

/// The private PreToolUse route always returns a gate decision. A stale token, paused session or
/// malformed call denies; the daemon also denies when it cannot obtain a valid app decision.
@MainActor final class SignalShellGate {
    let workspace: WorkspaceStore, folder: URL
    let now: () -> Date
    let validate: (OperatorRequest) throws -> Void
    let consult: @MainActor (OracleLaunch.Question) async -> OracleConsult.Outcome
    let decisions: OperatorUserDecisions
    init(workspace: WorkspaceStore, folder: URL, now: @escaping () -> Date,
         validate: @escaping (OperatorRequest) throws -> Void, consult: @escaping @MainActor (OracleLaunch.Question) async -> OracleConsult.Outcome,
         decisions: OperatorUserDecisions? = nil) {
        self.workspace = workspace; self.folder = folder; self.now = now; self.validate = validate; self.consult = consult
        self.decisions = decisions ?? OperatorUserDecisions(workspace: workspace, now: now)
    }
    func respond(_ request: OperatorRequest) async -> JSONValue {
        func answer(_ decision: String, _ reason: String, rewrite: String? = nil) -> JSONValue {
            ["decision": .string(decision), "reason": .string(reason), "rewrite": rewrite.map(JSONValue.string) ?? .null]
        }
        do { try validate(request) } catch { return answer("deny", OperationIssue.reason(of: error)) }
        guard let command = request.arguments["command"]?.stringValue, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let directory = request.arguments["directory"]?.stringValue, !directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return answer("deny", "The shell check needs its exact command and directory.")
        }
        if let denial = ShellGate.hardDenial(command) { return answer("deny", denial) }
        let state = workspace.state, gate = GateRequest(command: command, directory: directory)
        let candidate = OperatorUserDecisions.Candidate.shell(command: command, directory: directory, reason: "")
        func userDecision(_ candidate: OperatorUserDecisions.Candidate) -> JSONValue {
            do {
                let result = try decisions.check(candidate)
                defer { decisions.finishEffect(scope: candidate.scope) }
                try validate(request)
                return answer(result.allowed ? "allow" : "deny", result.allowed ? "Allowed once by the person in AiTerm."
                    : "Native approval is required in AiTerm’s Review Decisions…. Decision: \(result.decision.id). A reported chat answer is not permission.")
            } catch { return answer("deny", OperationIssue.reason(of: error)) }
        }
        if decisions.hasReferral(candidate.scope) { return userDecision(candidate) }
        if state.operatorSession?.questions.contains(where: { $0.gate == gate && $0.resolvedAt == nil && $0.withdrawn == nil }) == true {
            return userDecision(candidate)
        }
        let roots = state.projects.map(\.path) + state.tasks.map(\.worktreePath).filter { !$0.isEmpty } + [folder.path]
        let hosts = Set(state.projects.compactMap { ProviderDetector.detect(remoteUrl: $0.remoteUrl).host })
        if case .read(let rewrite) = ShellGate.route(command, in: directory, roots: roots, hosts: hosts) {
            return answer("allow", "A plain read.", rewrite: rewrite)
        }
        let outcome = await consult(.shellGate(command: command, directory: directory, reason: request.arguments["description"]?.stringValue,
                                               status: OperatorDigest(state: state, at: now(), oracleOn: true)))
        if outcome != .retry {
            do { try validate(request) } catch { return answer("deny", OperationIssue.reason(of: error)) }
        }
        // Another in-flight check may have referred this exact action while this one waited.
        if decisions.hasReferral(candidate.scope) { return userDecision(candidate) }
        switch outcome {
        case .retry: return answer("deny", "The Oracle settings changed. Check this command again.")
        case .agreed: return answer("allow", "The Oracle said yes.")
        case .unavailable(.off): return answer("allow", "unchecked: the Oracle is off")
        case .unavailable(.failed(let reason)), .unavailable(.unclear(let reason)):
            return answer("deny", "The Oracle could not judge this command. " + reason + " Check this command again after the reviewer recovers.")
        case .critique(let reason, _, _): return answer("deny", "Send this to a worker with message_task. " + reason)
        case .person(let reason):
            return userDecision(.shell(command: command, directory: directory, reason: reason))
        }
    }
}
