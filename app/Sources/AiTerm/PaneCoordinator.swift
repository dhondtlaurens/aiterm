import Foundation
import AiTermCore

/// The forms left open beside the sidebar: each a draft in the pane window, with a row of its own under its project,
/// kept until it is created, discarded or its project goes. Any number at once, across projects. Which one the pane
/// window shows is the selection's (`RowFocus`): choosing a draft's row brings its form back as it was left, and
/// choosing any other row orders the pane window out, the drafts kept. Drafts live for the session only: nothing of
/// them is saved, so the workspace's format does not change.
///
/// A form reads something off the main actor before it opens (`SheetCoordinator.prepareNewTask`). A preparation that
/// finishes adds its draft, but takes the selection only if nothing was chosen since it began: the person may have
/// moved on to a task meanwhile.
@MainActor
@Observable
final class PaneCoordinator {
    /// One open form.
    @MainActor
    struct Draft: @MainActor Identifiable {
        enum Form {
            case newTask(TaskCreationModel)
        }
        let form: Form

        var id: UUID {
            switch form {
            case .newTask(let model): model.id
            }
        }

        /// The project what it creates lands in.
        var projectId: UUID {
            switch form {
            case .newTask(let model): model.project.id
            }
        }

        /// What its row and its question call it.
        var name: String {
            switch form {
            case .newTask: "New task"
            }
        }

        /// The form's title, as its card has it.
        var title: String {
            switch form {
            case .newTask(let model): "New task in \(model.project.name)"
            }
        }

        /// The step it is on, as its row's second line says it: "Step 2 of 3 · Agent".
        var stepLine: String {
            switch form {
            case .newTask(let model):
                let names = TaskCreation.stepNames, step = min(max(model.step, 1), names.count)
                return "Step \(step) of \(names.count) · \(names[step - 1])"
            }
        }

        /// Whether anything was typed or picked into it: discarding it asks first then.
        var isEdited: Bool {
            switch form {
            case .newTask(let model): model.isEdited
            }
        }

        /// Whether its create is running: it cannot be discarded meanwhile.
        var creating: Bool {
            switch form {
            case .newTask(let model): model.creating
            }
        }

        /// Lets its searches go, as it closes.
        func stop() {
            switch form {
            case .newTask(let model): model.cancelSearch()
            }
        }
    }

    /// The open drafts, in the order they were opened.
    private(set) var drafts: [Draft] = []
    /// The preparations on their way to a draft, by a key of their own; tests await them.
    @ObservationIgnored private var preparations: [UUID: Task<Void, Never>] = [:]
    var preparing: [Task<Void, Never>] { Array(preparations.values) }

    private let sheets: SheetCoordinator
    private let focus: RowFocus
    private let workspace: WorkspaceStore
    private let prompter: any Prompter
    @ObservationIgnored private let changeHooks = HookList<Void>()
    @ObservationIgnored private let closeHooks = HookList<UUID>()
    @ObservationIgnored private var workspaceHook: WorkspaceStore.Hook?

    init(sheets: SheetCoordinator, focus: RowFocus, workspace: WorkspaceStore, prompter: any Prompter) {
        self.sheets = sheets
        self.focus = focus
        self.workspace = workspace
        self.prompter = prompter
        // A draft whose project went goes with it, in the same change.
        workspaceHook = workspace.onChange { [weak self] in self?.dropOrphans() }
        focus.isDraft = { [weak self] id in self?.draft(id) != nil }
    }

    isolated deinit {
        if let workspaceHook { workspace.removeHook(workspaceHook) }
    }

    /// Adds `hook` to what hears that a draft was opened or closed: the sidebar's rows are derived again.
    @discardableResult
    func onChanged(_ hook: @escaping @MainActor () -> Void) -> HookList<Void>.Token {
        changeHooks.add { _ in hook() }
    }

    /// Adds `hook` to what hears that a draft closed, whichever way: the pane window lets its form go.
    @discardableResult
    func onClosed(_ hook: @escaping @MainActor (UUID) -> Void) -> HookList<UUID>.Token {
        closeHooks.add(hook)
    }

    func draft(_ id: UUID) -> Draft? { drafts.first { $0.id == id } }

    /// The project's drafts, as its section draws them under its tasks.
    func drafts(in project: UUID) -> [Draft] { drafts.filter { $0.projectId == project } }

    /// The project's drafts as the sidebar's projection places them.
    var rows: [UUID: [DraftRow]] {
        Dictionary(grouping: drafts, by: \.projectId).mapValues { $0.map { DraftRow(id: $0.id, form: $0.name) } }
    }

    /// Ends every preparation still on its way, as the app stops.
    func cancelPreparations() {
        for preparation in preparations.values { preparation.cancel() }
        preparations = [:]
    }

    // -- opening ----------------------------------------------------------------------
    /// A New Task draft in `project`, always a new one beside any already open. Selected and given the keyboard once
    /// its form is ready, unless something else was chosen, or a sheet opened, while it was read: then its row waits
    /// in the sidebar.
    func newTask(project: Project) {
        guard workspace.canChangeWorkspace, workspace.state.project(id: project.id) != nil else { return }
        // What the person asked for last is the form they will type into: a sheet still being prepared is dropped, as
        // opening another sheet drops it.
        sheets.cancelPreparation()
        let key = UUID(), chosen = focus.generation, sheetsBefore = sheets.presentations
        preparations[key] = Task { [weak self] in
            guard let self else { return }
            defer { preparations[key] = nil }
            guard let model = await sheets.prepareNewTask(project: project), !Task.isCancelled else { return }
            open(Draft(form: .newTask(model)), select: focus.generation == chosen && sheets.presentations == sheetsBefore)
        }
    }

    private func open(_ draft: Draft, select: Bool) {
        guard workspace.state.project(id: draft.projectId) != nil else { return }
        drafts.append(draft)
        changeHooks(())
        if select { focus.select(.draft(draft.id)) }
    }

    #if DEBUG
    /// A draft put straight in, its form already made: the snapshots' sidebar, which cannot wait on a preparation.
    func seedSnapshotDraft(_ form: Draft.Form) {
        drafts.append(Draft(form: form))
        changeHooks(())
    }
    #endif

    // -- closing ----------------------------------------------------------------------
    /// Cancel, ⌘W and the row's Discard Draft: the draft goes, after asking when something was typed into it. Not
    /// while its create runs.
    func discard(_ id: UUID) async {
        guard let draft = draft(id), !draft.creating else { return }
        if draft.isEdited {
            let answer = await prompter.ask(AlertPrompt(
                message: "Discard “\(draft.title)”?",
                detail: "What you typed into it is lost.",
                buttons: ["Discard", "Keep Editing"], escape: 1))
            guard answer.button == 0, self.draft(id) != nil else { return }
        }
        close(id)
    }

    /// The draft goes without a question: its create went through, or its project went.
    func close(_ id: UUID) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        let draft = drafts.remove(at: index)
        draft.stop()
        focus.draftClosed(id)
        closeHooks(id)
        changeHooks(())
    }

    private func dropOrphans() {
        let state = workspace.state
        for draft in drafts where state.project(id: draft.projectId) == nil { close(draft.id) }
    }
}
