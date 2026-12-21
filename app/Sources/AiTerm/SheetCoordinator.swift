import Foundation
import AiTermCore

/// The sidebar's one sheet slot, and every way into it: what is presented, the preparation still
/// on its way to the slot, and the models the New Task and New Review sheets are opened with.
///
/// New Task, New Review, Settings — and New Terminal before the checkout monitor's first pass —
/// read something off the main actor before they open, and the menu stays enabled meanwhile. Two
/// rules keep a late preparation from replacing what the person opened since: every presentation
/// cancels the preparation still pending, and a preparation that finishes fills the slot only if it
/// is still empty.
@MainActor
@Observable
final class SheetCoordinator {
    typealias SheetKind = AppController.SheetKind

    var sheet: SheetKind? {
        didSet { if sheet != nil, sheet?.id != oldValue?.id { presentations += 1 } }
    }
    /// How many sheets have filled the slot: a draft read while one opened, even one closed again since, does not take
    /// the keyboard when it is ready (`PaneCoordinator.newTask`).
    @ObservationIgnored private(set) var presentations = 0
    /// The preparation on its way to the slot, if any; tests await it.
    @ObservationIgnored private(set) var preparingSheet: Task<Void, Never>?

    private let projects: ProjectActions
    private let workspace: WorkspaceStore
    private let checkouts: CheckoutMonitor
    private let agents: AgentIntegrations
    private let git: any GitRunning
    /// Where the sheets read and remember their agent and model choices: the app's own defaults, a
    /// test's scratch suite.
    private let defaults: UserDefaults
    /// The home whose agent configuration the sheets read — models, skills, commands. The
    /// person's own in the app; a test's is a bare directory of its own.
    private let harnessHome: URL
    /// Read the saved Jira, GitLab and GitHub connections. Each reads the Keychain (Jira and GitLab
    /// also UserDefaults), so they are called off the main actor.
    private let jiraSettings: @Sendable () -> JiraConfig?
    private let gitLabSettings: @Sendable () -> GitLabConfig?
    private let gitHubSettings: @Sendable () -> GitHubConfig?
    private let integrationSettings: @Sendable () -> IntegrationSettingsState
    /// What the creation sheets' Create runs.
    private let launcher: TaskLauncher

    init(projects: ProjectActions, workspace: WorkspaceStore, checkouts: CheckoutMonitor, agents: AgentIntegrations, git: any GitRunning, harnessHome: URL,
         jiraSettings: @escaping @Sendable () -> JiraConfig?,
         gitLabSettings: @escaping @Sendable () -> GitLabConfig?,
         gitHubSettings: @escaping @Sendable () -> GitHubConfig?,
         integrationSettings: @escaping @Sendable () -> IntegrationSettingsState,
         launcher: TaskLauncher, defaults: UserDefaults) {
        self.projects = projects
        self.defaults = defaults
        self.workspace = workspace
        self.checkouts = checkouts
        self.agents = agents
        self.git = git
        self.harnessHome = harnessHome
        self.jiraSettings = jiraSettings
        self.gitLabSettings = gitLabSettings
        self.gitHubSettings = gitHubSettings
        self.integrationSettings = integrationSettings
        self.launcher = launcher
    }

    private var canChangeWorkspace: Bool { workspace.canChangeWorkspace }
    private var state: AppState { workspace.state }

    /// Ends the preparation still pending, as the app shuts down.
    func cancelPreparation() {
        preparingSheet?.cancel()
        preparingSheet = nil
    }

    /// Puts `kind` in the sheet slot straight away, and ends any preparation still on its way to
    /// the slot: what the person opened since is the sheet they are typing into. The preparations
    /// check the slot is empty as they finish too, for a sheet put there by other means.
    private func present(_ kind: SheetKind) {
        cancelPreparation()
        sheet = kind
    }

    func present(signal: SignalModel) {
        guard canChangeWorkspace, sheet == nil else { return }; present(.signal(signal))
    }

    // -- sheets that open at once -------------------------------------------------------
    /// The sheet that edits the project's linked Jira projects, opened on the list as it is now.
    func presentJiraProjects(for project: Project) {
        guard canChangeWorkspace, let current = state.project(id: project.id) else { return }
        present(.project(projects.makeProjectSheet(ProjectPreparation(project: current), editing: true)))
    }

    func presentAddProject(path: String? = nil) {
        guard sheet == nil, canChangeWorkspace else { return }
        cancelPreparation()
        preparingSheet = Task {
            let picked: String
            if let path { picked = path }
            else { guard let folder = await projects.chooseProjectFolder() else { return }; picked = folder.path }
            guard !Task.isCancelled, sheet == nil, canChangeWorkspace else { return }
            do {
                let prepared = try await projects.prepareProject(path: picked)
                guard !Task.isCancelled, sheet == nil, canChangeWorkspace else { return }
                sheet = .project(projects.makeProjectSheet(prepared, editing: false))
            } catch {
                guard !Task.isCancelled, sheet == nil, canChangeWorkspace else { return }
                await projects.reportAddFailure(error)
            }
        }
    }

    func presentNewDivider() {
        guard canChangeWorkspace else { return }
        present(.newDivider)
    }

    func presentRename(divider: SidebarDivider) {
        guard canChangeWorkspace else { return }
        present(.rename(.divider(divider)))
    }

    func presentRename(task: TaskItem) {
        guard canChangeWorkspace else { return }
        present(.rename(.task(task)))
    }

    func presentRename(terminal: TerminalItem) {
        guard canChangeWorkspace, let current = state.terminal(id: terminal.id) else { return }
        present(.rename(.terminal(current)))
    }

    /// Backpack Mode's sheet, built once here as New Task's model is (see `SheetKind`). Not over
    /// another sheet: ⌘B and the footer's Mac rows reach it while one may be up, and it refuses rather than
    /// take that sheet's place, as Settings does.
    func presentBackpack(_ backpack: BackpackController) {
        guard sheet == nil else { return }
        present(.backpack(BackpackSheetModel(backpack: backpack)))
    }

    /// Not over another sheet, as Settings.
    var canPresentArchive: Bool { sheet == nil && canChangeWorkspace }

    func presentArchive(_ model: ArchiveSheetModel) {
        guard canPresentArchive else { return }
        present(.archive(model))
    }

    /// A section's signals sheet, not over another sheet, as the Archive.
    func presentSignals(_ model: SignalsSheetModel) {
        guard sheet == nil, canChangeWorkspace else { return }
        present(.signals(model))
    }

    // -- sheets that read something first ----------------------------------------------
    /// Settings opens on the saved connections, read off the main actor: the Keychain and
    /// UserDefaults, which can take a moment, and a Keychain that asks for access longer still.
    /// Off behind another sheet, as the zoom and view items are: Settings would replace it, and a
    /// New Task draft with it.
    var canPresentSettings: Bool { sheet == nil }

    /// Not through `present`, which replaces whatever is up: Settings is the one sheet the app menu
    /// (⌘,) reaches while another is up, so it refuses rather than take that sheet's place, and it
    /// is put in the slot only once its connections are read — if the slot is still empty then.
    /// `tab` is the tab it opens on; nil is the one it opened on last. `agent` opens Agents, scrolled to
    /// that agent's card.
    func presentSettings(tab: SettingsTab? = nil, agent: AgentKind? = nil) {
        guard canPresentSettings else { return }
        preparingSheet?.cancel()
        let integrations = integrationSettings, gitHub = gitHubSettings
        preparingSheet = Task {
            let saved = await BackgroundWork.run { (integrations: integrations(), gitHub: gitHub()) }
            guard !Task.isCancelled, canPresentSettings else { return }
            sheet = .settings(integrations: saved.integrations, gitHub: saved.gitHub, tab: agent == nil ? tab : .agents, agent: agent)
        }
    }

    /// The New Terminal sheet, prefilled with the next free name. It asks for nothing else: the
    /// terminal opens in the project folder and starts no agent. The branch the destination line
    /// names is the project checkout's, as the checkout monitor read it on its last pass — the
    /// branch the terminal's row and tab titles will show — so the sheet opens at once, with a branch
    /// as old as that pass: one checked out since shows on the row once the next pass reads it, not
    /// on a sheet already open. Before the monitor's first pass git is asked, off the main actor; the
    /// branch is read here rather than in the sheet, for the same reason `TaskDraft` is (see
    /// `SheetKind`): SwiftUI re-creates a sheet's root view on every state change of the presenting
    /// view.
    func presentNewTerminal(project: Project) {
        guard canChangeWorkspace, state.project(id: project.id) != nil else { return }
        if let branch = checkouts.projectBranch[project.id] {
            present(.newTerminal(project, name: state.suggestedTerminalName(in: project.id), branch: branch))
            return
        }
        preparingSheet?.cancel()
        let git = self.git
        preparingSheet = Task {
            // A detached HEAD (128) names no branch, and the line then names none.
            let branch = await Log.git.attempt("Reading the branch of \(project.path)") {
                try await BackgroundWork.run { try git.ask(["symbolic-ref", "--short", "HEAD"], in: project.path, none: [128]) }
            } ?? nil
            guard !Task.isCancelled, canChangeWorkspace, sheet == nil, state.project(id: project.id) != nil else { return }
            sheet = .newTerminal(project, name: state.suggestedTerminalName(in: project.id), branch: branch ?? "")
        }
    }

    /// New Task's model, its draft read off the main actor as a sheet's is (`prepared`): the pane coordinator's to
    /// keep as a draft. Nil when the workspace can't change, or the project went, by the time it is read.
    func prepareNewTask(project: Project) async -> TaskCreationModel? {
        nonisolated(unsafe) let defaults = defaults
        let git = self.git
        let jira = jiraSettings, gitLab = gitLabSettings
        guard let ready = await prepared(for: project,
                                         draft: { TaskDraft.initial(project: project, state: $0, git: git, agent: $1, catalog: $2, defaults: defaults) },
                                         search: { (jira: jira(), gitLab: gitLab(),
                                                    remote: ProviderDetector.detect(remoteUrl: project.remoteUrl, repoPath: project.path)) })
        else { return nil }
        return makeCreationModel(project: project, draft: ready.draft, catalogue: ready.catalog, catalogueFailure: ready.failure,
                                 jira: ready.search.jira, gitLab: ready.search.gitLab, remote: ready.search.remote)
    }

    func presentNewReview(project: Project) {
        nonisolated(unsafe) let defaults = defaults
        let jira = jiraSettings, gitLab = gitLabSettings, gitHub = gitHubSettings
        prepareSheet(for: project, draft: { ReviewDraft.initial(state: $0, agent: $1, catalog: $2, defaults: defaults) },
                     search: { (jira: jira(), gitLab: gitLab(), gitHub: gitHub(),
                                remote: ProviderDetector.detect(remoteUrl: project.remoteUrl, repoPath: project.path)) }) { [unowned self] in
            .newReview(makeReviewModel(project: project, draft: $0, catalogue: $1, catalogueFailure: $2,
                                       jira: $3.jira, gitLab: $3.gitLab, gitHub: $3.gitHub, remote: $3.remote))
        }
    }

    /// The remembered agent may be one that is no longer installed, so the draft falls back to an
    /// available one — the sheet's picker disables the missing ones and says why. The agent's
    /// catalogue is read for the draft and handed to the sheet's model with it — and why it has no
    /// models, when it could not be read, so the sheet neither reads it again nor launches a
    /// failing PI a second time.
    /// `search` is read here too — what the sheet's search needs from the Keychain and the
    /// checkout — so no keystroke has to.
    private func prepareSheet<Draft, Search>(for project: Project,
                                             draft build: @escaping @Sendable (AppState, AgentKind, [AgentModel]) -> Draft,
                                             search resolve: @escaping @Sendable () -> Search,
                                             sheet makeSheet: @escaping (Draft, [AgentModel], String?, Search) -> SheetKind)
        where Draft: AgentDraft & Sendable, Search: Sendable {
        guard canChangeWorkspace else { return }
        preparingSheet?.cancel()
        preparingSheet = Task {
            guard let ready = await prepared(for: project, draft: build, search: resolve), sheet == nil else { return }
            sheet = makeSheet(ready.draft, ready.catalog, ready.failure, ready.search)
        }
    }

    /// What a creation form opens on, read off the main actor: the draft, the agent's catalogue — or why it could not
    /// be read — and what its search needs. Nil when cancelled, when the workspace can't change, or when the project
    /// went meanwhile.
    private func prepared<Draft, Search>(for project: Project,
                                         draft build: @escaping @Sendable (AppState, AgentKind, [AgentModel]) -> Draft,
                                         search resolve: @escaping @Sendable () -> Search) async
        -> (draft: Draft, catalog: [AgentModel], failure: String?, search: Search)?
        where Draft: AgentDraft & Sendable, Search: Sendable {
        guard canChangeWorkspace else { return nil }
        let state = self.state, available = agents.availableAgents, catalogue = agents.catalogue
        let agent = AgentAvailability.agent(preferring: state.lastAgentByProject[project.id] ?? .defaultAgent, available: available)
        let ready = await BackgroundWork.run {
            // A catalogue that cannot be read opens the form with no models, saying why.
            var catalog: [AgentModel] = [], failure: String?
            do { catalog = try catalogue.models(for: agent) } catch { failure = error.localizedDescription }
            return (draft: build(state, agent, catalog), catalog: catalog, failure: failure, search: resolve())
        }
        guard !Task.isCancelled, canChangeWorkspace, self.state.project(id: project.id) != nil else { return nil }
        return ready
    }

    private func creationContext(project: Project, catalogue: [AgentModel]?, failure: String?) -> CreationContext {
        let models = agents.catalogue
        return CreationContext(home: harnessHome, harnessConfig: agents.config, nativeSkills: agents.nativeSkills,
            availableAgents: { [agents] in agents.availableAgents }, rememberedModels: state.lastModelByAgent,
            catalogue: { try models.models(for: $0) }, initialCatalogue: catalogue, initialCatalogueFailure: failure,
            defaults: defaults, git: git, reservedSlugs: state.reservedWorktreeSlugs(projectId: project.id),
            canChangeWorkspace: { [weak workspace] in workspace?.canChangeWorkspace == true })
    }

    // -- the creation sheets' models -----------------------------------------------------
    /// `catalogue` is the one `draft` was built from, if the caller read it, and `catalogueFailure`
    /// why it is empty if reading it failed; `jira` is the connection read when the sheet was prepared.
    func makeCreationModel(project: Project, draft: TaskDraft, catalogue: [AgentModel]? = nil, catalogueFailure: String? = nil,
                           jira: JiraConfig?, gitLab: GitLabConfig? = nil, remote: RemoteInfo? = nil) -> TaskCreationModel {
        // The model's id is the draft's: its create knows which draft it came from.
        let launcher = self.launcher, id = UUID()
        return TaskCreationModel(id: id, project: project, draft: draft,
                                 context: creationContext(project: project, catalogue: catalogue, failure: catalogueFailure),
                                 searchIssues: TaskCreationModel.ticketSearcher(for: project, jira: jira, gitLab: gitLab, remote: remote),
                                 jiraConnected: jira != nil,
                                 owningTask: { [weak workspace] branch, checkouts in
                                     workspace?.state.task(checkingOut: branch, in: project.id, worktrees: checkouts)
                                 },
                                 createTask: { try await launcher.createTask(draft: $0, project: project, form: id) },
                                 recover: { try await launcher.recover($0, in: project) })
    }

    private func makeReviewModel(project: Project, draft: ReviewDraft, catalogue: [AgentModel]? = nil, catalogueFailure: String? = nil,
                                 jira: JiraConfig?, gitLab: GitLabConfig?, gitHub: GitHubConfig?, remote: RemoteInfo) -> ReviewCreationModel {
        let launcher = self.launcher
        return ReviewCreationModel(project: project, draft: draft,
                                   context: creationContext(project: project, catalogue: catalogue, failure: catalogueFailure),
                                   owningTask: { [weak workspace] branch, checkouts in
                                       workspace?.state.task(checkingOut: branch, in: project.id, worktrees: checkouts)
                                   }, codeHost: CodeHosts.host(for: remote),
                                   searchMergeRequests: ReviewCreationModel.searcher(gitLab: gitLab, gitHub: gitHub, remote: remote),
                                   tickets: ReviewTicketLookup(project: project, jira: jira, gitLab: gitLab, gitHub: gitHub, remote: remote),
                                   createReview: { try await launcher.createReview(draft: $0, project: project) },
                                   recover: { try await launcher.recover($0, in: project) })
    }
}
