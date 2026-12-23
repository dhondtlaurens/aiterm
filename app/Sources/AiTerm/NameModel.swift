import Foundation
import AiTermCore

/// What Rename is pointed at. Each case carries its own copy, so the form keeps showing the name it opened with while the
/// workspace changes underneath it.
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

/// One field, one name: New Terminal, Add Divider, and the renames of a task, a review, a terminal and a divider. Every
/// flow whose whole question is "what should this be called?". Made as its pane opens, and gone with it
/// (`PaneCoordinator`): asked for again, it starts afresh.
@MainActor
@Observable
final class NameModel {
    enum Question: Equatable {
        /// A terminal opens in the project folder and starts no agent. `branch` is the one checked out there, for the line
        /// that says where it opens; empty when there is none.
        case newTerminal(Project, branch: String)
        /// Between projects.
        case newDivider
        case rename(RenameTarget)
    }

    let question: Question
    var name: String
    /// The name the primary button was pressed with. Its pane closes first, and then it is carried out.
    private(set) var confirmed: String?
    @ObservationIgnored private let mayConfirm: @MainActor () -> Bool

    init(_ question: Question, name: String = "", canConfirm: @escaping @MainActor () -> Bool) {
        self.question = question
        self.name = name
        mayConfirm = canConfirm
    }

    /// Off while the workspace cannot change.
    var canConfirm: Bool { mayConfirm() }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The primary button: true once, when it may. The name is kept trimmed. What an empty one means is up to what is asked:
    /// a new terminal falls back to its suggestion, a divider draws a plain rule, a renamed task or terminal keeps its name.
    func confirm() -> Bool {
        guard canConfirm, confirmed == nil else { return false }
        confirmed = trimmed
        return true
    }

    /// What it is about is gone, and the form with it.
    func isOrphaned(in state: AppState) -> Bool {
        switch question {
        case .newTerminal(let project, _): state.project(id: project.id) == nil
        case .newDivider: false
        case .rename(.divider(let divider)): !state.items.contains { if case .divider(let item) = $0 { item.id == divider.id } else { false } }
        case .rename(.task(let task)): state.task(id: task.id) == nil
        case .rename(.terminal(let terminal)): state.terminal(id: terminal.id) == nil
        }
    }

    // -- its words ------------------------------------------------------------------------
    var title: String {
        switch question {
        case .newTerminal: "New terminal"
        case .newDivider: "Add divider"
        case .rename(let target): target.title
        }
    }
    /// The project it is for, said after the title.
    var place: String? { if case .newTerminal(let project, _) = question { project.name } else { nil } }
    var summary: String? { if case .rename(let target) = question { target.subtitle } else { nil } }
    var fieldLabel: String {
        switch question {
        case .newTerminal: "Name"
        case .newDivider: "Name (optional)"
        case .rename(let target): target.fieldLabel
        }
    }
    var placeholder: String {
        switch question {
        case .newTerminal: TerminalItem.defaultName
        case .newDivider: "Heading for the projects under it"
        case .rename(let target): target.name
        }
    }
    var help: String? { question == .newDivider ? "Empty: a plain line." : nil }
    var confirmLabel: String {
        switch question {
        case .newTerminal: "Create Terminal"
        case .newDivider: "Add Divider"
        case .rename: "Rename"
        }
    }
    /// What the primary button does, for the two that make something.
    var closing: String? {
        switch question {
        case .newTerminal: "Opens a shell in iTerm2. No agent starts."
        case .newDivider: trimmed.isEmpty ? "Adds a plain line between projects." : "Adds a heading over the projects under it."
        case .rename: nil
        }
    }
    var destination: Destination? { if case .newTerminal(let project, let branch) = question { .projectFolder(project, branch: branch) } else { nil } }
}
