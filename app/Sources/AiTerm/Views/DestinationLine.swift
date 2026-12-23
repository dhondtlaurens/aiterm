import SwiftUI
import AiTermUI
import AiTermCore

/// Where a form's window opens, in one line of what follows from it: `New worktree ~/code/atlas/.worktrees/x from main`
/// (or `on` the branch it checks out), or, for one that opens where something is already, `Opens in iTerm2 · task
/// “<title>” · <branch>`. A branch not known (none named yet, or a detached checkout New Terminal asked git about before
/// the checkout monitor's first pass) is left out rather than drawn empty.
struct Destination: Equatable {
    /// What stands before the branch, and how the branch follows from it.
    private enum Lead: Equatable { case worktree(path: String, joint: String), opens(String) }
    private let lead: Lead
    let branch: String

    /// A new worktree, `slug`, in the project's worktree directory: New Task and New Review. `base` is the branch a new
    /// one starts from; without one the worktree has `branch` itself.
    static func worktree(project: Project, slug: String, branch: String, base: String? = nil) -> Destination {
        let path = "\(project.path)/\(Worktree.directoryName)/\(slug)".abbreviatedHome
        return Destination(lead: .worktree(path: path, joint: base == nil ? "on" : "from"), branch: base ?? branch)
    }

    /// The project folder itself: New Terminal.
    static func projectFolder(_ project: Project, branch: String) -> Destination {
        Destination(lead: .opens(project.name), branch: branch)
    }

    /// A new tab in the window of the task — or review — whose worktree has `branch` now, whatever it was made on.
    static func existing(_ owner: TaskItem, branch: String) -> Destination {
        Destination(lead: .opens("\(owner.kind == .review ? "review" : "task") “\(owner.title)”"), branch: branch)
    }

    /// The line as its parts, those that name a path or a branch marked.
    private var parts: [(String, isName: Bool)] {
        switch lead {
        case .worktree(let path, let joint):
            [("New worktree ", false), (path, true)] + (branch.isEmpty ? [] : [(" \(joint) ", false), (branch, true)])
        case .opens(let place):
            [("Opens in iTerm2 · " + place, false)] + (branch.isEmpty ? [] : [(" · ", false), (branch, true)])
        }
    }

    var text: String { parts.map(\.0).joined() }

    /// The line drawn: its words muted, a path and a branch in the mono face and the ink.
    @MainActor var styled: Text {
        parts.reduce(Text("")) { line, part in
            Text("\(line)\(part.isName ? Text(part.0).font(Typography.mono.font).foregroundStyle(Palette.text) : Text(part.0).foregroundStyle(Palette.muted))")
        }
    }
}

/// The line of what follows that says where the window opens, whole however long its path is.
struct DestinationLine: View {
    let destination: Destination
    init(_ destination: Destination) { self.destination = destination }

    var body: some View {
        destination.styled.font(Typography.caption).fixedSize(horizontal: false, vertical: true).accessibilityLabel(destination.text)
    }
}

extension String {
    /// A path as the person writes it, their home folder as `~`.
    var abbreviatedHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
