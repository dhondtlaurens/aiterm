import Foundation

enum WorkerPrompt {
    nonisolated static func worktreeLine(branch: String, asks: Bool = true) -> String {
        "[AiTerm] You are already in this task's worktree, on branch \(branch). Commit only here, on \(branch). "
            + "Do not create another worktree or branch. Inventories, audits and lists go in your final message, "
            + "never in a new file in the repository. "
            + "Keep each background command's handle/PID, log and exit status." + (asks ? " " + askLine : "")
    }

    nonisolated static let askLine = "Use workflow options named in the signal and use a workflow’s default for any unspecified option. Never open your agent’s question tool. If you need an answer or approval to continue, call the worker_report tool (when available, with kind \"question\" and any choices) and end your last message with a standalone paragraph starting with Question: (put any explanation before the question or inside that paragraph, and any choices under it)."
}
