#if DEBUG
import Foundation
import SwiftUI
import AiTermCore

@MainActor enum OperatorDecisionSnapshots {
    static var all: [Snapshot] {
        ["shell", "worker-long", "completion", "approved", "none", "paused", "declined", "declined-stale", "escaped", "rtl"].map { pose in
            Snapshot("operator-decision-" + pose + ".png", hostedOnly: true) { make(pose) }
        }
    }
    static func make(_ pose: String) -> DecisionsPane {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = StateStore(url: folder.appendingPathComponent("state.json"))
        var state = AppState.empty; state.operatorSession = OperatorSession(createdAt: Snapshots.clock.now)
        try! file.save(state)
        let workspace = WorkspaceStore(file: file); try! workspace.load()
        var context = "original"
        let decisions = OperatorUserDecisions(workspace: workspace, now: { Snapshots.clock.now }, context: { context })
        var candidate = OperatorUserDecisions.Candidate.shell(command: "./scripts/inspect --output summary.json", directory: "~/code/atlas/.worktrees/retry-safety",
            reason: "The Oracle referred this action to you. Review the exact command and directory.")
        if pose == "rtl" {
            candidate = .shell(command: "./scripts/inspect --label \u{05D0}\u{05D1}", directory: "/synthetic/shop/.worktrees/text-labels",
                reason: "Review the command’s original characters and directory.")
        }
        if pose == "worker-long" {
            candidate.kind = .worker; candidate.title = "Answer worker"; candidate.text = "Send this reply to the worker?"
            candidate.reason = "The Oracle referred this action to you. Review the exact reply."
            candidate.details = [.init("Task", "Make retries safe"), .init("Current worker question", "Should retries stop after three attempts?"),
                .init("Reply proposed by the Operator", (1...14).map { "Step \($0): Keep the same request key across retries and stop after the third attempt. Report the final result with the observed failure." }.joined(separator: "\n\n"))]
        } else if pose == "escaped" {
            candidate.kind = .worker; candidate.title = "Answer worker"; candidate.text = "Send this reply to the worker?"
            candidate.reason = "The Operator referred this reply to you. Review its original characters before deciding."
            candidate.details = [.init("Task", "Inspect text handling"), .init("Current worker question", "Which label should the report use?"),
                .init("Reply proposed by the Operator", "Use café \u{202E}summary\u{2069}. Literal escape: \\u{202E}.\nHidden marker: \u{E0061}.")]
        } else if pose == "completion" {
            candidate.kind = .completion; candidate.title = "Finish stage"; candidate.text = "Mark this stage done?"
            candidate.reason = "The Oracle referred this action to you."
            candidate.details = [.init("Task", "Make retries safe"), .init("Configured Done criteria", "The retry check passes and the worker explains the remaining limit."),
                .init("Evidence reported by the Operator", "The focused retry check passed. The worker reports three attempts with a stable request key."),
                .init("Current worker report", "The retry check passes. The cap remains three attempts.")]
        }
        let pending = try! decisions.check(candidate)
        decisions.selected = pending.decision.id
        if pose == "approved" { decisions.presentation(for: pending.decision.id)?.respond(.approve) }
        if pose == "none" { try! decisions.withdraw(key: pending.decision.id, reason: "Dropped."); decisions.selected = nil }
        if pose == "paused" { workspace.mutate { $0.operatorSession?.paused = true } }
        if pose == "declined" || pose == "declined-stale" { decisions.presentation(for: pending.decision.id)?.respond(.decline) }
        if pose == "declined-stale" { context = "changed"; decisions.refresh() }
        return DecisionsPane(decisions: decisions)
    }
}
#endif
