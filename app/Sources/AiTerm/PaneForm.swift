import Foundation
import AiTermCore

/// Where a draft's row stands: where what it creates will land.
enum DraftPlace: Hashable {
    /// Under a project's tasks.
    case project(UUID)
    /// At the top of a section: a signal, whose tasks can land in any project of it.
    case section(SidebarSection)
    /// After the last project: one being added.
    case newProject
    /// Over the projects, also while they are folded: Settings with something unsaved.
    case settings
}

/// What the panes know of a form left open beside the sidebar, whichever it is: what its row, its window and the question
/// on discarding it say, and how to let it go. A form's model answers it.
@MainActor
protocol PaneForm: AnyObject {
    /// The draft's own id, its row's too.
    nonisolated var id: UUID { get }
    var place: DraftPlace { get }
    /// Whether what it is for has gone: its project, or the record it edits. The draft goes with it.
    func isOrphaned(in state: AppState) -> Bool
    /// The form's name, as its row says it until something is typed: "New task".
    var formName: String { get }
    /// The form's title, as its window and the question on discarding it have it.
    var title: String { get }
    /// What was typed as the name of what it creates; nil until then.
    var typedName: String? { get }
    var stepNames: [String] { get }
    /// The step it is on, from 1.
    var step: Int { get }
    /// What its row's second line says: the step, unless the form has only one.
    var stepLine: String { get }
    /// Whether anything was typed or picked into it: discarding it asks first then.
    var isEdited: Bool { get }
    /// Whether its create is running: it cannot be discarded meanwhile.
    var creating: Bool { get }
    /// Lets its searches go, as it closes.
    func stop()
}

extension PaneForm {
    /// The project what it creates lands in, when it is one project's.
    var projectId: UUID? { if case .project(let id) = place { id } else { nil } }
    /// The step it is on, as its row's second line says it: "Agent · 2 of 3".
    var stepLine: String {
        let names = stepNames, step = min(max(step, 1), names.count)
        return "\(names[step - 1]) · \(step) of \(names.count)"
    }
}

extension CreationModel: PaneForm {
    var place: DraftPlace { .project(project.id) }
    func isOrphaned(in state: AppState) -> Bool { state.project(id: project.id) == nil }
    var formName: String { Kind.formName }
    var title: String { "\(Kind.formName) in \(project.name)" }
    var stepNames: [String] { Kind.stepNames }
    var typedName: String? {
        let name = kind.name(of: draft).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
    /// Since the form opened, a search included.
    var isEdited: Bool { isDraftEdited || !query.isEmpty || kind.isSearching }
    func stop() { stopped = true; cancelSearch(); kind.stop() }
}

extension SignalModel: PaneForm {
    var place: DraftPlace { .section(isProject ? .projects : .operator) }
    func isOrphaned(in state: AppState) -> Bool { editedSignal.map { state.signal(id: $0) == nil } ?? false }
    var formName: String { title }
    var typedName: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
    var creating: Bool { starting }
    /// Nothing to let go: what it reads, it reads while it is drawn.
    func stop() {}
}

extension ProjectSheetModel: PaneForm {
    var place: DraftPlace { editing ? .project(preparation.project.id) : .newProject }
    func isOrphaned(in state: AppState) -> Bool { editing && state.project(id: preparation.project.id) == nil }
    var formName: String { editing ? "Edit project" : "Add project" }
    /// A project being added is called after its folder.
    var typedName: String? { editing ? nil : preparation.project.name }
    var stepNames: [String] { [] }
    var stepLine: String { editing ? "" : preparation.project.path.abbreviatedHome }
    var creating: Bool { saving }
    /// Nothing to let go: what it reads, it reads while it is drawn.
    func stop() {}
}
