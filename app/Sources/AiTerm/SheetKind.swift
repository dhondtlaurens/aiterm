import Foundation
import AiTermCore

/// What the sidebar presents as a sheet, and the values those sheets are opened with.
extension AppController {
    /// What a rename sheet is pointed at. Each case carries its own copy so the sheet keeps showing
    /// the name it opened with while the workspace changes underneath it.
    enum RenameTarget: Identifiable, Equatable {
        case divider(SidebarDivider), task(TaskItem), terminal(TerminalItem)
        var id: UUID {
            switch self {
            case .divider(let d): return d.id
            case .task(let t): return t.id
            case .terminal(let t): return t.id
            }
        }
        var name: String {
            switch self {
            case .divider(let d): return d.name
            case .task(let t): return t.title
            case .terminal(let t): return t.name
            }
        }
        var title: String {
            switch self {
            case .divider: return "Rename divider"
            case .task: return "Rename task"
            case .terminal: return "Rename terminal"
            }
        }
        var fieldLabel: String {
            switch self {
            case .divider: return "Divider name"
            case .task: return "Task name"
            case .terminal: return "Terminal name"
            }
        }
        /// The sentence under the title: what the new name changes, and what keeps its own.
        var subtitle: String {
            switch self {
            case .divider: return "Changes the heading over the projects under it."
            case .task: return "The branch and worktree keep their names."
            // The row's name only: a tab is titled with its branch (`sessions.setTitles`), and
            // the window's profile name is set once, when it opens.
            case .terminal: return "Renames the row in the sidebar; its iTerm2 tabs keep their branch titles."
            }
        }
    }

    /// A case carries its model where building one costs a read: SwiftUI re-creates a sheet's root view on every state
    /// change of the presenting view, so the model is built once, by `SheetCoordinator`. New Task and New Review are
    /// drafts in the pane window (`PaneCoordinator`).
    enum SheetKind: Identifiable {
        case newTerminal(Project, name: String, branch: String)
        /// Add Divider…, between projects.
        case newDivider, rename(RenameTarget)
        var id: String {
            switch self {
            case .newTerminal(let p, _, _): return "terminal-\(p.id)"
            case .newDivider: return "divider-new"
            case .rename(let target): return "rename-\(target.id)"
            }
        }
    }
}
