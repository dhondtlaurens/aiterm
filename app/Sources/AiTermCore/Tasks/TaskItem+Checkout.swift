import Foundation

public extension TaskItem {
    /// Whether the row has a worktree to scan, open a window in or remove. Every task made in a sheet
    /// has one from its first save; an operator's planned or queued task gets its worktree only when
    /// AiTerm starts it, and until then its path is empty.
    var hasCheckout: Bool { !worktreePath.isEmpty }
}

/// A full replacement for tasks.setWorktrees. Project membership authorizes a task's helpers
/// to run in another active checkout of that project. Both maps use the task ID tagged on its tab.
public struct TaskWorktrees: Encodable, Equatable, Sendable {
    public private(set) var worktrees: [String: String] = [:]
    public private(set) var projectIds: [String: String] = [:]

    init(tasks: [TaskItem]) {
        for task in tasks where task.hasCheckout {
            let id = task.id.uuidString
            guard worktrees[id] == nil else { continue }
            worktrees[id] = task.worktreePath
            projectIds[id] = task.projectId.uuidString
        }
    }
}

public extension AppState {
    var taskWorktrees: TaskWorktrees { TaskWorktrees(tasks: tasks) }
}
