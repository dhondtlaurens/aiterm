import Foundation
import AiTermCore

/// The forms left open beside the sidebar: each a draft in the pane window, with a row of its own under its project,
/// kept until it is created, discarded or its project goes. Any number at once, across projects. Which one the pane
/// window shows is the selection's (`RowFocus`): choosing a draft's row brings its form back as it was left, and
/// choosing any other row orders the pane window out, the drafts kept. Drafts live for the session only: nothing of
/// them is saved, so the workspace's format does not change.
///
/// The Archive, the two sections' signals, Settings and Backpack Mode stand in the same window, one of each, without a row: such a list
/// is selected as a draft is, and stays open, as it was left, until it is closed. Settings has a row while something in it
/// is not saved, and asks before that is lost. Review Decisions, New Terminal, Add Divider and Rename stand there too, and are not kept:
/// another row chosen, they are gone.
///
/// A form reads something off the main actor before it opens (`FormPreparation.prepareNewTask`). A preparation that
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
            case newReview(ReviewCreationModel)
            case signal(SignalModel)
            case project(ProjectSheetModel)
        }
        let form: Form
        /// The list it was opened from, shown again when it closes while that list is still open.
        fileprivate(set) var from: PaneList? = nil

        /// The form's model, for everything the panes ask of any form.
        var model: any PaneForm {
            switch form {
            case .newTask(let model): model
            case .newReview(let model): model
            case .signal(let model): model
            case .project(let model): model
            }
        }
        var id: UUID { model.id }
    }

    /// One open list, and the row to go back to when it closes.
    @MainActor
    struct OpenList {
        enum Model {
            case archive(ArchiveSheetModel)
            case signals(SignalsSheetModel)
            case settings(SettingsModel)
            case backpack(BackpackSheetModel)
            case decisions(OperatorUserDecisions)
            case name(NameModel)

            /// Closed to open a terminal's window.
            @MainActor var opensWindow: Bool {
                if case .name(let model) = self, model.confirmed != nil, case .newTerminal = model.question { true } else { false }
            }
        }
        let model: Model
        fileprivate(set) var before: RowSelection?
    }

    /// What the pane window shows: a draft's form or a list.
    enum Content {
        case draft(Draft), list(OpenList.Model)

        /// The window's name in the Window list and Mission Control.
        @MainActor var title: String {
            switch self {
            case .draft(let draft): draft.model.title
            case .list(.archive): "Archive"
            case .list(.signals(let model)): model.title
            case .list(.settings): "Settings"
            case .list(.backpack): BackpackSheetPresentation.title
            case .list(.decisions): DecisionsPane.title
            case .list(.name(let model)): model.title
            }
        }
    }

    /// The lists open now, shown or not.
    private(set) var lists: [PaneList: OpenList] = [:]
    /// The open drafts, in the order they were opened.
    private(set) var drafts: [Draft] = []
    /// The preparations on their way to a draft, by a key of their own; tests await them.
    @ObservationIgnored private var preparations: [UUID: Task<Void, Never>] = [:]
    /// The one of them reading the folder of a project to add.
    @ObservationIgnored private var adding: UUID?
    var preparing: [Task<Void, Never>] { Array(preparations.values) }
    /// The open forms being given the accounts Settings last saved; a test awaits it.
    @ObservationIgnored private(set) var reconnecting: Task<Void, Never>?

    private let forms: FormPreparation
    private let focus: RowFocus
    private let workspace: WorkspaceStore
    private let projects: ProjectActions
    private let terminals: TerminalActions
    private let prompter: any Prompter
    @ObservationIgnored private let changeHooks = HookList<Void>()
    @ObservationIgnored private let closeHooks = HookList<UUID>()
    @ObservationIgnored private var workspaceHook: WorkspaceStore.Hook?

    init(forms: FormPreparation, projects: ProjectActions, terminals: TerminalActions, focus: RowFocus, workspace: WorkspaceStore, prompter: any Prompter) {
        self.forms = forms
        self.projects = projects
        self.terminals = terminals
        self.focus = focus
        self.workspace = workspace
        self.prompter = prompter
        // A form whose project or record went goes with it, in the same change.
        workspaceHook = workspace.onChange { [weak self] in self?.dropOrphans() }
        // What is not kept goes as another row is chosen.
        focus.onSelectionChanged { [weak self] row in
            guard let self else { return }
            for (list, open) in lists where !list.isKept && row != .list(list) {
                lists[list] = nil
                ended(list, open)
            }
        }
        focus.paneRow = { [weak self] id in
            guard let self else { return nil }
            return draft(id) != nil ? .draft(id) : lists.keys.first { $0.id == id }.map { .list($0) }
        }
    }

    isolated deinit {
        if let workspaceHook { workspace.removeHook(workspaceHook) }
    }

    /// Settings saved other accounts: each open form that searches with them goes on with the new ones. A signal's form
    /// reads them itself.
    func accountsChanged() {
        reconnecting?.cancel()
        reconnecting = Task { [weak self] in
            guard let self else { return }
            // All at once: a slow search in one leaves no other on the accounts from before.
            let reads = drafts.map { draft in
                Task { [forms] in
                    switch draft.form {
                    case .newTask(let model): await forms.reconnect(model)
                    case .newReview(let model): await forms.reconnect(model)
                    case .project(let model): await model.loadProjects()
                    case .signal: break
                    }
                }
            }
            await withTaskCancellationHandler { for read in reads { await read.value } } onCancel: { reads.forEach { $0.cancel() } }
        }
    }

    /// Adds `hook` to what hears that a draft was opened or closed: the sidebar's rows are derived again.
    @discardableResult
    func onChanged(_ hook: @escaping @MainActor () -> Void) -> HookList<Void>.Token {
        changeHooks.add { _ in hook() }
    }

    /// Adds `hook` to what hears that a draft or a list closed, whichever way: the pane window lets it go.
    @discardableResult
    func onClosed(_ hook: @escaping @MainActor (UUID) -> Void) -> HookList<UUID>.Token {
        closeHooks.add(hook)
    }

    func draft(_ id: UUID) -> Draft? { drafts.first { $0.id == id } }

    /// The open draft or list with this id, as the pane window draws it.
    func content(_ id: UUID) -> Content? {
        draft(id).map { .draft($0) } ?? lists.first { $0.key.id == id }.map { .list($0.value.model) }
    }

    /// The project's drafts, as its section draws them under its tasks.
    func drafts(in project: UUID) -> [Draft] { drafts.filter { $0.model.projectId == project } }

    /// The drafts as the sidebar's projection places them, and Settings while something in it is not saved.
    var rows: [DraftPlace: [DraftRow]] {
        var rows = Dictionary(grouping: drafts, by: \.model.place).mapValues { $0.map { DraftRow(id: $0.id, form: $0.model.formName) } }
        if settings?.differs == true { rows[.settings] = [DraftRow(id: PaneList.settings.id, form: "Settings")] }
        return rows
    }

    /// Ends every preparation still on its way, as the app stops.
    func cancelPreparations() {
        for preparation in preparations.values { preparation.cancel() }
        preparations = [:]
        reconnecting?.cancel()
    }

    // -- opening ----------------------------------------------------------------------
    /// A New Task draft in `project`, always a new one beside any already open.
    func newTask(project: Project) {
        guard workspace.state.project(id: project.id) != nil else { return }
        prepare { [forms] in await forms.prepareNewTask(project: project).map { .newTask($0) } }
    }

    /// A New Review draft in `project`, as `newTask`'s.
    func newReview(project: Project) {
        guard workspace.state.project(id: project.id) != nil else { return }
        prepare { [forms] in await forms.prepareNewReview(project: project).map { .newReview($0) } }
    }

    /// Edit Project on the project as it is now, ready at once: one draft for each project, brought back while it is open.
    func edit(project: Project) {
        guard workspace.canChangeWorkspace, let current = workspace.state.project(id: project.id) else { return }
        forms.cancelPreparation()
        let open = drafts(in: project.id).first { if case .project = $0.form { true } else { false } }
        if let open { focus.select(.draft(open.id)) }
        else { self.open(Draft(form: .project(projects.makeProjectSheet(ProjectPreparation(project: current), editing: true))), select: true) }
    }

    /// Add Project on the folder at `path`, or on one chosen first, once it is read. Asked again meanwhile, only the later
    /// one opens. A folder that cannot be added is said instead.
    func addProject(path: String? = nil) async {
        guard workspace.canChangeWorkspace else { return }
        if let adding { preparations.removeValue(forKey: adding)?.cancel() }
        let key = prepare { [projects, workspace] in
            var picked = path
            if picked == nil { picked = await projects.chooseProjectFolder()?.path }
            guard let picked, !Task.isCancelled, workspace.canChangeWorkspace else { return nil }
            do { return .project(projects.makeProjectSheet(try await projects.prepareProject(path: picked), editing: false)) }
            catch {
                if !Task.isCancelled { await projects.reportAddFailure(error) }
                return nil
            }
        }
        adding = key
        if let key { await preparations[key]?.value }
    }

    /// The draft editing this signal, if one is open.
    func draft(editing signal: UUID) -> Draft? {
        drafts.first { if case .signal(let model) = $0.form { model.editedSignal == signal } else { false } }
    }

    /// New or Edit Signal on `model`, ready at once. A signal already being edited has its draft brought back instead: one
    /// draft for each, so no save can undo another's.
    func open(signal model: SignalModel) {
        guard workspace.canChangeWorkspace else { return }
        forms.cancelPreparation()
        let from: PaneList? = if case .list(let list)? = focus.selection { list } else { nil }
        if let edited = model.editedSignal, let index = drafts.firstIndex(where: { $0.id == draft(editing: edited)?.id }) {
            if let from { drafts[index].from = from }
            focus.select(.draft(drafts[index].id))
        } else { open(Draft(form: .signal(model), from: from), select: true) }
    }

    /// Adds the draft `form` reads its way to: selected and given the keyboard once it is ready, unless something else
    /// was chosen, or asked for, while it was read. Then its row waits in the sidebar.
    @discardableResult
    private func prepare(_ form: @escaping @MainActor () async -> Draft.Form?) -> UUID? {
        guard workspace.canChangeWorkspace else { return nil }
        // What the person asked for last is the form they will type into: Settings or New Terminal still being read is
        // dropped, another draft only waits in the sidebar.
        forms.cancelPreparation()
        let key = UUID(), chosen = focus.choices, asked = forms.asked
        preparations[key] = Task { [weak self] in
            guard let self else { return }
            defer { preparations[key] = nil }
            guard let form = await form(), !Task.isCancelled, workspace.canChangeWorkspace else { return }
            open(Draft(form: form), select: focus.choices == chosen && forms.asked == asked)
        }
        return key
    }

    func open(_ draft: Draft, select: Bool) {
        guard !draft.model.isOrphaned(in: workspace.state) else { return }
        drafts.append(draft)
        changeHooks(())
        if select { focus.select(.draft(draft.id)) }
    }

    // -- lists ------------------------------------------------------------------------
    /// Opens `list` on `model`, or brings it back as it was left while it is still open. Closing it goes back to the row
    /// selected now; from another list, to the row that one would have gone back to. What is not kept goes back to a list
    /// that is, which is still open.
    func open(_ list: PaneList, _ model: () -> OpenList.Model) {
        forms.cancelPreparation()
        var before = focus.selection
        while case .list(let front)? = before, list.isKept || !front.isKept { before = lists[front]?.before }
        lists[list] = OpenList(model: lists[list]?.model ?? model(), before: before)
        focus.select(.list(list))
    }

    /// ⎋ with no search, Done and ⌘W: the list goes, and the row selected before it is selected again as an arrow key
    /// selects it, its window or draft shown and nothing marked seen. What Settings has unsaved goes with it,
    /// and a connect under way in Backpack Mode is cancelled. `byItself`: it was done, and nobody closed it.
    func close(_ list: PaneList, byItself: Bool = false) {
        byItself ? focus.onItsOwn { leave(list) } : leave(list)
    }

    private func leave(_ list: PaneList) {
        guard let open = lists.removeValue(forKey: list) else { return }
        if focus.selection == .list(list) {
            let before = open.before.flatMap { focus.row(id: $0.id) }
            // A new terminal's window is on its way: another one raised meanwhile would come over it.
            if open.model.opensWindow, before?.pane == nil { focus.browse(before) } else { focus.peek(before, force: true) }
        }
        ended(list, open)
    }

    /// `list` is gone, and another row selected if it was: what it was doing ends, and the name it was confirmed with is
    /// carried out.
    private func ended(_ list: PaneList, _ open: OpenList) {
        closeHooks(list.id)
        switch open.model {
        case .settings(let model): model.stop(); changeHooks(())
        case .backpack(let model): model.close()
        // Left without an answer, whichever way: Not Now. One given has already ended the showing.
        case .decisions(let decisions): if decisions.showing { decisions.dismiss() }
        case .name(let model): if let name = model.confirmed { carryOut(model.question, name: name) }
        case .archive, .signals: break
        }
    }

    /// Whether `list` may close: Settings asks first while something in it is not saved.
    func mayClose(_ list: PaneList) async -> Bool {
        guard list == .settings, let open = settings, open.differs else { return true }
        let answer = await prompter.ask(AlertPrompt(message: "Discard your changes to Settings?", detail: "What you changed and did not save is lost.",
                                                    buttons: ["Discard", "Keep Editing"], escape: 1))
        return answer.button == 0 && settings === open
    }

    // -- Settings -----------------------------------------------------------------------
    /// Settings while it is open, shown or not.
    var settings: SettingsModel? {
        if case .settings(let model)? = lists[.settings]?.model { model } else { nil }
    }

    /// Settings, at `tab` or `agent`'s card when asked: brought back as it was left while it is open, else opened on the
    /// saved connections once they are read. Not once something else was chosen meanwhile.
    func openSettings(tab: SettingsTab? = nil, agent: AgentKind? = nil, _ make: @escaping (SettingsConnections) -> SettingsModel) {
        if let settings {
            settings.ask(tab: tab, card: agent)
            return open(.settings) { .settings(settings) }
        }
        let chosen = focus.choices
        forms.prepareSettings { [weak self] connections in
            guard let self, focus.choices == chosen else { return }
            let model = make(connections)
            open(.settings) { .settings(model) }
            followSettings(model)
        }
    }

    /// The sidebar's row for unsaved Settings comes and goes with `differs`, whether Settings is shown or not.
    private func followSettings(_ model: SettingsModel) {
        follow({ [weak model] in _ = model?.differs }) { [weak self, weak model] in
            guard let self, let model, settings === model else { return false }
            changeHooks(())
            return true
        }
    }

    // -- Backpack Mode ------------------------------------------------------------------
    /// Backpack Mode's form while it is open, shown or not.
    var backpack: BackpackSheetModel? {
        if case .backpack(let model)? = lists[.backpack]?.model { model } else { nil }
    }

    /// Backpack Mode's form: brought back while it is open, a connect under way included, else opened. It
    /// closes on its own once there is nothing left to show, also behind another row, which then stays in front.
    func openBackpack(_ controller: BackpackController) {
        if let backpack { return open(.backpack) { .backpack(backpack) } }
        let model = BackpackSheetModel(backpack: controller)
        open(.backpack) { .backpack(model) }
        model.watch { [weak self] in self?.close(.backpack, byItself: true) }
    }

    // -- Review Decisions ---------------------------------------------------------------
    /// The first decision that waits, or the first declined one. It closes once the one shown is answered or gone.
    func openDecisions(_ decisions: OperatorUserDecisions) {
        decisions.review()
        open(.decisions) { .decisions(decisions) }
        follow({ [weak decisions] in _ = decisions?.showing }) { [weak self, weak decisions] in
            guard let self, let decisions, lists[.decisions] != nil else { return false }
            if !decisions.showing { close(.decisions, byItself: true) }
            return decisions.showing
        }
    }

    // -- one field ----------------------------------------------------------------------
    /// New Terminal in `project`, on the next free name. It opens in the project folder and starts no agent. One that waited
    /// for git does not open once something else was chosen meanwhile.
    func newTerminal(project: Project) {
        let chosen = focus.choices
        forms.prepareNewTerminal(project: project) { [weak self] name, branch in
            guard let self, focus.choices == chosen else { return }
            ask(.newTerminal(project, branch: branch), name: name)
        }
    }

    /// Add Divider, between projects.
    func addDivider() { ask(.newDivider) }

    func rename(divider: SidebarDivider) { ask(.rename(.divider(divider)), name: divider.name) }
    func rename(task: TaskItem) { ask(.rename(.task(task)), name: task.title) }
    func rename(terminal: TerminalItem) {
        guard let current = workspace.state.terminal(id: terminal.id) else { return }
        ask(.rename(.terminal(current)), name: current.name)
    }

    /// The one-field form open now, if one is.
    var name: NameModel? {
        for case .name(let model) in lists.values.map(\.model) { return model }
        return nil
    }

    private func ask(_ question: NameModel.Question, name: String = "") {
        guard workspace.canChangeWorkspace else { return }
        let model = NameModel(question, name: name) { [workspace] in workspace.canChangeWorkspace }
        open(.name(UUID())) { .name(model) }
    }

    private func carryOut(_ question: NameModel.Question, name: String) {
        switch question {
        case .newTerminal(let project, _): terminals.newTerminal(project: project, name: name)
        case .newDivider: projects.addDivider(name: name)
        case .rename(.divider(let divider)): projects.rename(divider: divider, to: name)
        case .rename(.task(let task)): projects.rename(task: task, to: name)
        case .rename(.terminal(let terminal)): projects.rename(terminal: terminal, to: name)
        }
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
        guard let draft = draft(id), !draft.model.creating else { return }
        if draft.model.isEdited {
            let answer = await prompter.ask(AlertPrompt(
                message: "Discard “\(draft.model.title)”?",
                detail: "What you typed into it is lost.",
                buttons: ["Discard", "Keep Editing"], escape: 1))
            guard answer.button == 0, self.draft(id) != nil else { return }
        }
        close(id)
    }

    /// The draft goes without a question: its create went through, or what it is for went. Closed while it is shown, the
    /// list it was opened from is shown again, with the keyboard only if the form had it: a save can end once the person
    /// is in Settings.
    func close(_ id: UUID) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        let draft = drafts.remove(at: index)
        draft.model.stop()
        // What it made can have taken the folder another draft names.
        for other in drafts {
            switch other.form {
            case .newTask(let model): model.readFoldersAgain()
            case .newReview(let model): model.readFoldersAgain()
            case .project, .signal: break
            }
        }
        let shown = focus.selection == .draft(id), hadKey = focus.pane?.isKey ?? true
        focus.draftClosed(id)
        closeHooks(id)
        changeHooks(())
        if shown, focus.selection == nil, let list = draft.from, lists[list] != nil {
            focus.onItsOwn { if hadKey { focus.select(.list(list)) } else { focus.peek(.list(list)) } }
        }
    }

    private func dropOrphans() {
        let state = workspace.state
        for draft in drafts where draft.model.isOrphaned(in: state) { close(draft.id) }
        for (list, open) in lists { if case .name(let model) = open.model, model.isOrphaned(in: state) { close(list, byItself: true) } }
    }
}
