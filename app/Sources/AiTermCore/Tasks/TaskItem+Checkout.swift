import Foundation

public extension TaskItem {
    /// Whether the row has a worktree to scan, open a window in or remove. Every task made in a sheet
    /// has one from its first save; an operator's planned or queued task gets its worktree only when
    /// AiTerm starts it, and until then its path is empty.
    var hasCheckout: Bool { !worktreePath.isEmpty }
}

public extension AppState {
    /// Each task with a checkout, by task id as its window is tagged, and its worktree: what the daemon bounds a
    /// task's own helper tabs by (`DaemonCommands.setTaskWorktrees`). A task still waiting for its checkout has none.
    var taskWorktrees: [String: String] {
        Dictionary(tasks.filter(\.hasCheckout).map { ($0.id.uuidString, $0.worktreePath) }, uniquingKeysWith: { first, _ in first })
    }
}
