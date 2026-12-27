import Foundation
import SwiftUI
import AiTermCore

/// Why the last create failed: `reason` is what the footer always shows, `detail` everything else
/// that was said — for a git failure, the command and its whole stderr, in the tooltip —
/// `recovery` the action the footer offers for it, when there is one.
struct CreationFailure: Equatable {
    /// A recovery for a refused create, offered as a button that then creates again. A case,
    /// not a closure, as `OperationIssue.Action` is: the app maps it to its call, and a failure
    /// stays `Equatable`.
    enum Recovery: Equatable {
        /// The project's own folder, named `folder`, switched off the branch a review or task checks out, onto `to`, its
        /// default.
        case switchProjectFolder(off: String, to: String, folder: String)
        /// The diverged branch a review or task checks out, rebased onto origin's.
        case rebase(String)
        /// Explicit consent to an empty first commit on the task's unborn base; `answer` is who it is by, once the
        /// footer asked.
        case initializeRepository(on: String, answer: GitIdentityAnswer? = nil)

        var title: String {
            switch self {
            case .switchProjectFolder(_, let target, let name): "Switch \(Self.short(name)) to \(Self.short(target))"
            case .rebase: "Rebase onto Origin"
            case .initializeRepository: "Create Empty Commit"
            }
        }

        /// A name with its middle left out past what the footer's one line has room for in the narrowest pane.
        private static func short(_ name: String) -> String {
            let most = 18
            return name.count > most ? "\(name.prefix(most / 2))…\(name.suffix(most / 2 - 1))" : name
        }

        var help: String {
            switch self {
            case .switchProjectFolder(_, let target, let name): "Switches the project’s folder, \(name), to \(target), then tries again."
            case .rebase(let branch): "Rebases your \(branch) onto origin’s, then tries again."
            case .initializeRepository(let branch, _): "Creates an empty first commit on \(branch), then retries task creation. Your staged and unstaged files stay uncommitted in the project folder."
            }
        }
    }

    let reason: String, detail: String?
    let recovery: Recovery?
    /// A line under the reason, where one sentence leaves something out.
    var note: String?
    /// Set when the first commit waits for who it is by: the footer asks it (`IdentityEntry`).
    private(set) var question: GitIdentityNeeded?
    /// What the footer asked was not saved: the same question stands, as it was filled in.
    private(set) var asksAgain = false

    init(reason: String, detail: String?, recovery: Recovery? = nil, note: String? = nil) {
        self.reason = reason; self.detail = detail; self.recovery = recovery; self.note = note
    }

    /// The error as a sentence, by the banner's rule (`OperationIssue.reason(of:)`): git's failure
    /// lines tidied into one (`GitError.sentence`), any other error's own description. A review's
    /// branch in the project's folder offers the switch while the folder has no changes, and a
    /// diverged one the rebase, which its sentence says, as the banner's does for the default branch.
    init(_ error: Error) {
        let initialization = error as? RepositoryInitializationError
        let gitError = initialization?.cause ?? (error as? GitError)
        if case .rebaseConflicted(_, let gitWords) = error as? WorktreeError {
            detail = gitWords
        } else {
            detail = gitError.map { "git \($0.args.joined(separator: " ")) failed:\n\($0.stderr)" }
        }
        switch error as? WorktreeError {
        case .branchInProjectFolder(let branch, let path, let target, hasChanges: false)?:
            recovery = .switchProjectFolder(off: branch, to: target, folder: folder(path))
        case .branchDiverged(let branch, _, _)?:
            recovery = .rebase(branch)
        default:
            if let unborn = error as? UnbornBranchError {
                recovery = .initializeRepository(on: unborn.branch)
            } else {
                recovery = (initialization?.branch ?? (error as? GitIdentityNeeded)?.branch).map { .initializeRepository(on: $0) }
            }
        }
        if let needed = error as? GitIdentityNeeded {
            question = needed
            note = IdentityEntry.note(needed.question)
        } else if case .identityUnsaved(_, _, _, let left) = initialization {
            asksAgain = true
            note = left.isEmpty ? "Nothing was changed or committed."
                : "The \(left.map(\.word).joined(separator: " and ")) stayed in this project’s Git config. Nothing was committed."
        }
        reason = Self.words(for: error) ?? OperationIssue.reason(of: error)
    }

    /// A refusal as the form says it, short enough for one line over the buttons: the fix, when there is one, is a
    /// button there, so the words say what is wrong and what stays as it is. Nil for any other error.
    private static func words(for error: Error) -> String? {
        if let needed = error as? GitIdentityNeeded { return IdentityEntry.title(needed.question) }
        if let unborn = error as? UnbornBranchError {
            return "“\(unborn.branch)” has no commits yet, so a task can’t start from it. Your files stay uncommitted."
        }
        switch error as? WorktreeError {
        case .branchInProjectFolder(let branch, let path, _, hasChanges: false)?:
            return "“\(branch)” is checked out in \(folder(path)) itself, so it can’t get its own worktree."
        case .branchInProjectFolder(let branch, let path, _, hasChanges: true)?:
            return "“\(branch)” has uncommitted changes in \(folder(path)). Commit or stash them, then try again."
        case .branchDiverged(let branch, let local, let remote)?:
            let apart = if let local, let remote { ": \(local) \(local == 1 ? "commit" : "commits") here, \(remote) there" } else { "" }
            return "“\(branch)” and origin have diverged\(apart). A rebase pushes nothing."
        case .rebaseConflicted(let branch, _)?:
            return "The rebase hit a conflict and changed nothing. Rebase “\(branch)” by hand, then try again."
        default: return nil
        }
    }
}

/// The branch a task asks for is the one the project folder is on, which has no commits yet.
struct UnbornBranchTaken: LocalizedError {
    let branch: String
    var errorDescription: String? { "“\(branch)” is the project folder’s own branch. Give the task another one." }
}

/// A checkout as the form names it: by its folder.
private func folder(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }

/// What one kind of creation form brings to `CreationModel`: what it searches and builds, and what
/// it adds around the draft. `TaskCreation` searches Jira tickets and `ReviewCreation` merge
/// requests. The model calls these at the points where the two forms differ.
@MainActor
protocol CreationKind {
    associatedtype Draft: AgentDraft & Equatable
    associatedtype Item: Equatable & Sendable
    /// The worktree directory `draft` would get, before `BranchNaming.unused` makes it one not taken.
    func slug(for draft: Draft) -> String
    /// The branch `draft` works on.
    func branch(of draft: Draft) -> String
    /// Told after anything in the draft but its prompt changed, with what the draft was before.
    func draftChanged(from old: Draft, in model: CreationModel<Self>)
    /// The fix a failure offered (`CreationFailure.recovery`), run before the create is tried again.
    func recover(_ recovery: CreationFailure.Recovery) async throws
    /// The form's name and its steps', as its cover and its draft's row say them.
    static var formName: String { get }
    static var stepNames: [String] { get }
    /// What the thing it creates is called so far.
    func name(of draft: Draft) -> String
    /// Whether something is typed in a search of its own, beside the model's one.
    var isSearching: Bool { get }
    /// Lets its own searches go, as its form closes.
    func stop()
}

extension CreationKind {
    /// New Task and New Review have three steps — what and where from, the agent, the prompt — and
    /// the prompt's, the last, creates and sums up where the window opens. The agent comes first so
    /// the prompt's `/` completions are the chosen agent's own, never a default's.
    static var agentStep: Int { 2 }
    static var promptStep: Int { 3 }
    static var lastStep: Int { 3 }

    func draftChanged(from old: Draft, in model: CreationModel<Self>) {}
    var isSearching: Bool { false }
    func stop() {}
    /// Kinds with no recovery effects need no implementation.
    func recover(_ recovery: CreationFailure.Recovery) async throws {}
}

/// The dependencies shared by New Task and New Review; disk and preference sources are explicit.
@MainActor
struct CreationContext {
    var home: URL
    var harnessConfig = HarnessConfig()
    var nativeSkills: NativeSkills = .filesystem
    var availableAgents: @MainActor () -> Set<AgentKind> = { Set(AgentKind.allCases) }
    var rememberedModels: [AgentKind: String] = [:]
    var catalogue: @Sendable (AgentKind) throws -> [AgentModel]
    var initialCatalogue: [AgentModel]? = nil
    var initialCatalogueFailure: String? = nil
    var defaults: UserDefaults
    var git: any GitRunning
    var reservedSlugs: Set<String> = []
    var canChangeWorkspace: @MainActor () -> Bool = { true }
}

/// What the New Task and New Review forms share: the draft, the chosen agent's model catalogue and
/// prompt completions, the branch list, a debounced search whose stale answers are dropped, and the
/// one create call. `Kind` is the rest (`TaskCreationModel`, `ReviewCreationModel`).
///
/// Observed per property, so a view redraws only for what it reads. The draft's prompt is kept
/// apart from the rest of it for that reason: the editor writes it on every keystroke, and only the
/// prompt step and the command preview draw it.
@MainActor
@Observable
final class CreationModel<Kind: CreationKind> {
    typealias Draft = Kind.Draft
    typealias Item = Kind.Item

    /// The form's own id: a draft's in the pane window, its row's too.
    nonisolated let id: UUID
    let project: Project
    let kind: Kind
    /// The agent CLIs this machine has, read live: one Settings installs while the form is up is
    /// offered at once, and the views that read this redraw for it.
    var availableAgents: Set<AgentKind> { context.availableAgents() }
    /// Everything in the draft but its prompt, which reads as empty here.
    private var fields: Draft
    /// The prompt as typed. Observed under its own name, and not through `draft`.
    @ObservationIgnored private var prompt: String
    /// Its form closed: a read still on its way starts nothing for it again.
    var stopped = false
    /// The picker's field: its query, the rows it found and why it failed, searched for a pause after each keystroke.
    let itemSearch: DebouncedSearch<Item>
    var query: String {
        get { itemSearch.query }
        set { itemSearch.query = newValue }
    }
    var results: [Item] {
        get { itemSearch.results }
        set { itemSearch.results = newValue }
    }
    var searchError: String? {
        get { itemSearch.error }
        set { itemSearch.error = newValue }
    }
    var branchesLoaded = false
    var branches: [String] = [] {
        didSet { filterBranches() }
    }
    private(set) var unavailableModel: String?
    var branchQuery = "" { didSet { if branchQuery != oldValue { filterBranches() } } }
    private(set) var branchMatches: [String] = []
    var models: [AgentModel] = []
    private(set) var catalogueLoaded = false
    /// Why the chosen agent has no models to offer, when its catalogue could not be read: PI's own
    /// complaint, shown where the model picker would be.
    private(set) var catalogueFailure: String?
    private(set) var creating = false
    private(set) var error: CreationFailure?
    /// Who the first commit is by, as the footer asks it; nil while it does not.
    private(set) var identity: IdentityEntry?
    /// The step the form is on, from 1: the form's, kept here so a draft's row can say it and the form comes back on
    /// it.
    var step = 1
    /// The draft as the form opened on it, for `isEdited`.
    @ObservationIgnored private let opened: Draft
    /// Whether the opening search has answered: a form brought back is not searched again from empty over what was
    /// typed into it.
    @ObservationIgnored private var openingSearchDone = false
    let completions = PromptCompletions()
    private let context: CreationContext
    var canChangeWorkspace: @MainActor () -> Bool { context.canChangeWorkspace }
    /// The catalogue the draft was built from, for the first load of the draft's own agent — and
    /// why it has no models, when it could not be read, so a failed read is not tried twice.
    @ObservationIgnored private var initialCatalogue: (agent: AgentKind, models: [AgentModel], failure: String?)?
    /// Lists the project's branches, and a review's checkouts.
    var git: any GitRunning { context.git }
    private let submit: @MainActor (Draft) async throws -> Void
    @ObservationIgnored private var catalogueGeneration = 0
    @ObservationIgnored private var skillGeneration = 0
    @ObservationIgnored private var resetModel = false
    /// Read with the memo below, so the form draws again once the folders are to be read again.
    private var foldersRead = 0
    /// Written while a body reads `worktreeSlug`, so it must not count as a change to the model.
    @ObservationIgnored private var unusedSlugMemo: (slug: String, unused: String)?

    init(id: UUID = UUID(), kind: Kind, project: Project, draft: Draft, context: CreationContext,
         search: @escaping @MainActor (String) async throws -> [Item], submit: @escaping @MainActor (Draft) async throws -> Void) {
        self.id = id
        var fields = draft
        fields.promptText = ""
        self.kind = kind; self.project = project; self.fields = fields; self.prompt = draft.promptText; self.opened = draft
        self.context = context
        self.initialCatalogue = context.initialCatalogue.map { (draft.agent, $0, context.initialCatalogueFailure) }
        itemSearch = DebouncedSearch(lookup: search); self.submit = submit
    }

    /// The draft as create submits it, prompt included. A view reading it is not redrawn as the
    /// prompt is typed — that is what keeps a keystroke from redrawing the whole form — so one
    /// that draws the prompt reads `promptText`. `TaskCreationModelTests.aPromptKeystrokeRedrawsOnlyWhatDrawsThePrompt`
    /// guards it.
    var draft: Draft {
        get {
            var draft = fields
            draft.promptText = prompt
            return draft
        }
        set {
            let old = draft
            promptText = newValue.promptText
            var changed = newValue
            changed.promptText = ""
            guard changed != fields else { return }
            fields = changed
            kind.draftChanged(from: old, in: self)
        }
    }

    /// The prompt as typed, which the prompt step edits; also `draft.promptText`.
    var promptText: String {
        get {
            access(keyPath: \.promptText)
            return prompt
        }
        set {
            guard newValue != prompt else { return }
            withMutation(keyPath: \.promptText) { prompt = newValue }
        }
    }

    /// The worktree directory the form names: the one create will make.
    var worktreeSlug: String { unusedSlug(kind.slug(for: fields)) }

    /// `slug` as create will make it, through `BranchNaming.unused`. Remembered per slug, so a
    /// render stats the worktree directory only after the branch changed.
    func unusedSlug(_ slug: String) -> String {
        guard !slug.isEmpty else { return "" }
        _ = foldersRead
        if let memo = unusedSlugMemo, memo.slug == slug { return memo.unused }
        let unused = BranchNaming.unused(slug, in: project.path, reserved: context.reservedSlugs)
        unusedSlugMemo = (slug, unused)
        return unused
    }

    /// Another draft closed, which can have made the folder this one names: it is looked for again.
    func readFoldersAgain() {
        unusedSlugMemo = nil
        foldersRead += 1
    }

    var selectedModelIsCurrent: Bool {
        catalogueLoaded && models.contains { $0.id == draft.model }
    }

    /// Whether the draft's agent can run: its CLI is installed and its model is one the catalogue
    /// still offers. Both forms' agent and prompt steps ask it, and so does `create`.
    var agentIsReady: Bool { availableAgents.contains(draft.agent) && selectedModelIsCurrent }

    /// What the form's agent step has chosen, in one line: "Claude Code · Opus · High".
    var runs: String {
        let picked = models.first { $0.id == draft.model }
        return [draft.agent.displayName, picked?.label ?? draft.model, (draft.reasoning ?? picked?.defaultEffort)?.capitalized ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The segmented picker sets its binding even for a click on the already-selected segment,
    /// and the `.task(id: agent)` reload only re-fires when the agent actually changes.
    func selectAgent(_ agent: AgentKind) {
        guard agent != draft.agent else { return }
        draft.agent = agent
        skillGeneration += 1
        completions.all = []
        completions.close()
        models = []
        catalogueLoaded = false
        catalogueFailure = nil
        unavailableModel = nil
        resetModel = true
    }

    /// The agent's models, read again each time the form is shown (a draft brought back included). A model the
    /// catalogue still offers stays picked: only one it no longer offers, or a new agent's, falls back to the default.
    func loadAgentCatalogue() async {
        catalogueGeneration += 1
        let generation = catalogueGeneration, agent = draft.agent
        let remembered = context.rememberedModels[agent], catalogueProvider = context.catalogue
        // UserDefaults is documented as thread-safe; the SDK just does not mark it `Sendable`.
        nonisolated(unsafe) let defaults = context.defaults
        let handed = initialCatalogue?.agent == agent ? initialCatalogue : nil
        initialCatalogue = nil
        let catalogue = await BackgroundWork.run {
            var models = handed?.models ?? [], failure = handed?.failure
            if handed == nil {
                do { models = try catalogueProvider(agent) } catch { failure = error.localizedDescription }
            }
            return (models: models, failure: failure,
                    resolution: ModelSettings.resolution(for: agent, catalog: models, remembered: remembered, defaults: defaults))
        }
        guard !Task.isCancelled, generation == catalogueGeneration, agent == draft.agent else { return }
        models = catalogue.models
        catalogueFailure = catalogue.failure
        catalogueLoaded = true
        let preference: ModelPreference
        switch catalogue.resolution {
        case .valid(let value): preference = value; unavailableModel = nil
        case .missing(let value): preference = ModelPreference(model: "", reasoning: nil); unavailableModel = value.model
        case .empty: preference = ModelPreference(model: "", reasoning: nil); unavailableModel = nil
        }
        if resetModel || !models.contains(where: { $0.id == draft.model }) {
            draft.model = preference.model
            draft.reasoning = preference.reasoning
            resetModel = false
        }
    }

    /// The prompt step's skills: a review's existing checkout, else the repository's own files.
    /// The list already offered stays until this one lands; `selectAgent` empties it, because
    /// another agent's names are not this one's.
    func loadSkills(existingWorktree: String? = nil) async {
        skillGeneration += 1
        let generation = skillGeneration
        let agent = draft.agent, skills = context.nativeSkills, home = context.home, config = context.harnessConfig
        let projectPath = existingWorktree ?? project.path
        let found = await BackgroundWork.run {
            skills.discover(agent: agent, projectPath: projectPath, home: home, config: config)
        }
        guard !Task.isCancelled, generation == skillGeneration, agent == draft.agent else { return }
        completions.all = found
        completions.refreshSkills?()
    }

    /// Filter only when the typed query or branch list changes, preserving the repository’s order.
    private func filterBranches() { branchMatches = filteredBranches(query: branchQuery) }

    func filteredBranches(query: String) -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return branches }
        return branches.filter { $0.range(of: query, options: .caseInsensitive) != nil }
    }

    func loadBranches() async {
        let path = project.path
        let git = git
        let found = await BackgroundWork.run { Repository(path, git: git).branches() }
        guard !Task.isCancelled else { return }
        branches = found
        branchesLoaded = true
    }

    /// The project's files and folders, read once when the form opens, off the main actor as the
    /// branches are, for the prompt's `@` completions.
    func loadProjectFiles() async {
        let path = project.path, git = git
        let found = await BackgroundWork.run { ProjectFiles.list(in: path, git: git) }
        guard !Task.isCancelled else { return }
        completions.files = found
    }

    /// What the project's `.worktreeinclude` selects, read when the form opens, off the main actor
    /// as the branches are: the files step 1's checkbox copies and its tooltip names. Empty — and
    /// the checkbox absent — when the project has no such file, nothing matches, or git could not
    /// say. Create reads them again (`TaskCreator`), so this is only what the form offers.
    var worktreeIncludes: [String] = []

    func loadWorktreeIncludes() async {
        let repository = Repository(project.path, git: git)
        let found = await BackgroundWork.run {
            Log.git.attempt("Listing what \(WorktreeInclude.fileName) selects in \(repository.path)") {
                try WorktreeInclude.matches(in: repository)
            } ?? []
        }
        guard !Task.isCancelled else { return }
        worktreeIncludes = found
    }

    /// Whether anything was typed or picked since the form opened, its searches aside (`isEdited`).
    var isDraftEdited: Bool { draft != opened }

    /// The picker's first results, as the form first appears: once. A form left and brought back keeps its query and
    /// what was found for it; a first search cut short by leaving runs again, unless a search was typed meanwhile.
    func openingSearch() async {
        guard !openingSearchDone else { return }
        guard query.isEmpty else { openingSearchDone = true; return }
        await search(text: "")
        if !Task.isCancelled { openingSearchDone = true }
    }

    /// Lets the picker's search go: an answer still to come is dropped.
    func cancelSearch() { itemSearch.cancel() }

    /// The search field's text as it is typed: kept, and searched for after a pause.
    func setQuery(_ text: String) { itemSearch.type(text) }

    /// Back to the default list, as clearing a pick does: an empty query, searched at once.
    func reopenSearch() { setQuery("") }

    /// An answer that arrives after a newer search, or after the search was abandoned, is dropped.
    /// A failure clears the list: rows from an earlier query beside an error about this one would
    /// read as its answer. One source failed and another answered: its rows, and the line saying which failed.
    func search(text: String, debounce: Bool = false) async { await itemSearch.search(text, debounce: debounce) }

    /// The accounts changed in Settings beside the form: it goes on searching with the ones connected now, for what is
    /// typed. What was picked stays.
    func reconnect(search: @escaping @MainActor (String) async throws -> [Item]) async {
        guard !stopped else { return }
        itemSearch.lookup = search
        cancelSearch()
        await self.search(text: query)
    }

    /// The draft moved off the branch the last failure was about.
    func dropFailure() {
        guard error != nil else { return }
        show(nil)
    }

    /// False means nothing was created and the same draft can be corrected — notably when git
    /// refuses the branch. Once a checkout exists, the workspace owns its recovery and the form closes.
    func create() async -> Bool { await create(after: nil) }

    /// The footer's fix for the last failure, then the create it stopped: one press, since the fix
    /// is only ever wanted for the create. A fix that fails says why in the failure's place, and
    /// nothing is created.
    func recoverAndCreate() async -> Bool {
        guard var recovery = error?.recovery else { return false }
        if let identity, case .initializeRepository(let branch, _) = recovery {
            guard let answer = identity.answer else { return false }
            recovery = .initializeRepository(on: branch, answer: answer)
        }
        return await create(after: recovery)
    }

    /// The footer's question as it is filled in: nothing once it is gone, which a field's last edit can come after.
    func fill(_ entry: IdentityEntry) {
        guard identity != nil, !creating else { return }
        identity = entry
    }

    private func create(after recovery: CreationFailure.Recovery?) async -> Bool {
        guard !creating, canChangeWorkspace(), agentIsReady else { return false }
        // What was approved, whatever becomes of the draft while the fix runs.
        let draft = self.draft, asked = identity
        creating = true; show(nil)
        defer { creating = false }
        if let recovery {
            // The fix changes the repository, and a create git refuses by its name alone would leave only that.
            let branch = kind.branch(of: draft), git = context.git
            do {
                // The first commit makes that branch, in the project folder: no worktree can have it too.
                if case .initializeRepository(branch, _) = recovery { throw UnbornBranchTaken(branch: branch) }
                guard try await BackgroundWork.run({ try BranchNaming.isValid(branch, git: git) }) else { throw TaskCreator.Failure.invalidBranch(branch) }
                try await kind.recover(recovery)
            } catch { show(CreationFailure(error), asked: asked); return false }
        }
        do { try await submit(draft); return true }
        catch { show(CreationFailure(error)) }
        return false
    }

    private func show(_ failure: CreationFailure?, asked: IdentityEntry? = nil) {
        error = failure
        identity = failure?.question.map { IdentityEntry($0.question) } ?? (failure?.asksAgain == true ? asked : nil)
    }
}
