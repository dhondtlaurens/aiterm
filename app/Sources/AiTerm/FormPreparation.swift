import Foundation
import AiTermCore

/// The saved credentials Settings opens on.
struct SettingsConnections: Sendable {
    var integrations: IntegrationSettingsState = .empty
    var gitHub: GitHubConfig?
}

/// What a pane's form reads before it opens, off the main actor, and the models the creation forms are opened with
/// (`PaneCoordinator` keeps them).
///
/// New Task, New Review, Settings — and New Terminal before the checkout monitor's first pass — read something first, and
/// the menu stays enabled meanwhile. Whatever is asked for next cancels the preparation still pending.
@MainActor
final class FormPreparation {
    /// How often a form was asked for, one that reads first the moment it is: what was asked for before it, a draft still being
    /// read, a new terminal, a restore, does not take the keyboard from it.
    private(set) var asked = 0
    /// Told each time, before anything is read: a window still on its way to the front stays behind.
    var onAsked: @MainActor () -> Void = {}
    /// The preparation on its way to a form, if any; tests await it.
    private(set) var preparing: Task<Void, Never>?

    private let projects: ProjectActions
    private let workspace: WorkspaceStore
    private let checkouts: CheckoutMonitor
    private let agents: AgentIntegrations
    private let git: any GitRunning
    /// Where the forms read and remember their agent and model choices: the app's own defaults, a
    /// test's scratch suite.
    private let defaults: UserDefaults
    /// The home whose agent configuration the forms read — models, skills, commands. The
    /// person's own in the app; a test's is a bare directory of its own.
    private let harnessHome: URL
    /// Read the saved Jira, GitLab and GitHub connections. Each reads the Keychain (Jira and GitLab
    /// also UserDefaults), so they are called off the main actor.
    private let jiraSettings: @Sendable () -> JiraConfig?
    private let gitLabSettings: @Sendable () -> GitLabConfig?
    private let gitHubSettings: @Sendable () -> GitHubConfig?
    private let integrationSettings: @Sendable () -> IntegrationSettingsState
    /// What the creation forms' Create runs.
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

    /// Ends the preparation still pending: something else was asked for, or the app shuts down.
    func cancelPreparation() {
        asked += 1
        onAsked()
        preparing?.cancel()
        preparing = nil
    }

    // -- what reads something first -----------------------------------------------------
    /// Hands `open` the saved connections Settings opens on, unless something else was asked for meanwhile. They are read off
    /// the main actor: the Keychain and UserDefaults, which can take a moment, and a Keychain that asks for access longer still.
    func prepareSettings(_ open: @escaping @MainActor (SettingsConnections) -> Void) {
        cancelPreparation()
        let integrations = integrationSettings, gitHub = gitHubSettings
        preparing = Task {
            let saved = await BackgroundWork.run { SettingsConnections(integrations: integrations(), gitHub: gitHub()) }
            guard !Task.isCancelled else { return }
            open(saved)
        }
    }

    /// Hands `open` the name and the branch New Terminal opens on: the next free name, and the project checkout's branch as
    /// the checkout monitor read it on its last pass — the one the terminal's row and tab titles will show. So the form opens
    /// at once, with a branch as old as that pass. Before the monitor's first pass git is asked, off the main actor.
    func prepareNewTerminal(project: Project, _ open: @escaping @MainActor (_ name: String, _ branch: String) -> Void) {
        guard canChangeWorkspace, state.project(id: project.id) != nil else { return }
        if let branch = checkouts.projectBranch[project.id] { return open(state.suggestedTerminalName(in: project.id), branch) }
        cancelPreparation()
        let git = self.git
        preparing = Task {
            // A detached HEAD (128) names no branch, and the line then names none.
            let branch = await Log.git.attempt("Reading the branch of \(project.path)") {
                try await BackgroundWork.run { try git.ask(["symbolic-ref", "--short", "HEAD"], in: project.path, none: [128]) }
            } ?? nil
            guard !Task.isCancelled, canChangeWorkspace, state.project(id: project.id) != nil else { return }
            open(state.suggestedTerminalName(in: project.id), branch ?? "")
        }
    }

    /// New Task's model, its draft read off the main actor as a form's is (`prepared`): the pane coordinator's to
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

    /// New Review's model, read as New Task's is. The agent's catalogue is read for the draft and handed to the model with
    /// it, and why it has no models when it could not be read, so the form neither reads it again nor launches a
    /// failing PI a second time. What its searches need from the Keychain and the checkout is read here too, so no
    /// keystroke has to.
    func prepareNewReview(project: Project) async -> ReviewCreationModel? {
        nonisolated(unsafe) let defaults = defaults
        let jira = jiraSettings, gitLab = gitLabSettings, gitHub = gitHubSettings
        guard let ready = await prepared(for: project, draft: { ReviewDraft.initial(state: $0, agent: $1, catalog: $2, defaults: defaults) },
                                         search: { (jira: jira(), gitLab: gitLab(), gitHub: gitHub(),
                                                    remote: ProviderDetector.detect(remoteUrl: project.remoteUrl, repoPath: project.path)) })
        else { return nil }
        return makeReviewModel(project: project, draft: ready.draft, catalogue: ready.catalog, catalogueFailure: ready.failure,
                               jira: ready.search.jira, gitLab: ready.search.gitLab, gitHub: ready.search.gitHub, remote: ready.search.remote)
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

    // -- accounts changed beside an open form ----------------------------------------------
    func reconnect(_ model: TaskCreationModel) async {
        let project = model.project, jira = jiraSettings, gitLab = gitLabSettings
        let read = await BackgroundWork.run {
            (jira: jira(), gitLab: gitLab(), remote: ProviderDetector.detect(remoteUrl: project.remoteUrl, repoPath: project.path))
        }
        guard !Task.isCancelled else { return }
        await model.reconnect(search: TaskCreationModel.ticketSearcher(for: project, jira: read.jira, gitLab: read.gitLab, remote: read.remote),
                              jiraConnected: read.jira != nil)
    }

    func reconnect(_ model: ReviewCreationModel) async {
        let project = model.project, jira = jiraSettings, gitLab = gitLabSettings, gitHub = gitHubSettings
        let read = await BackgroundWork.run {
            (jira: jira(), gitLab: gitLab(), gitHub: gitHub(), remote: ProviderDetector.detect(remoteUrl: project.remoteUrl, repoPath: project.path))
        }
        guard !Task.isCancelled else { return }
        await model.reconnect(search: ReviewCreationModel.searcher(gitLab: read.gitLab, gitHub: read.gitHub, remote: read.remote),
                              tickets: ReviewTicketLookup(project: project, jira: read.jira, gitLab: read.gitLab, gitHub: read.gitHub, remote: read.remote))
    }

    private func creationContext(project: Project, catalogue: [AgentModel]?, failure: String?) -> CreationContext {
        let models = agents.catalogue
        return CreationContext(home: harnessHome, harnessConfig: agents.config, nativeSkills: agents.nativeSkills,
            availableAgents: { [agents] in agents.availableAgents }, rememberedModels: state.lastModelByAgent,
            catalogue: { try models.models(for: $0) }, initialCatalogue: catalogue, initialCatalogueFailure: failure,
            defaults: defaults, git: git, reservedSlugs: state.reservedWorktreeSlugs(projectId: project.id),
            canChangeWorkspace: { [weak workspace] in workspace?.canChangeWorkspace == true })
    }

    // -- the creation forms' models -----------------------------------------------------
    /// `catalogue` is the one `draft` was built from, if the caller read it, and `catalogueFailure`
    /// why it is empty if reading it failed; `jira` is the connection read when the form was prepared.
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
        // The model's id is the draft's, as New Task's.
        let launcher = self.launcher, id = UUID()
        return ReviewCreationModel(id: id, project: project, draft: draft,
                                   context: creationContext(project: project, catalogue: catalogue, failure: catalogueFailure),
                                   owningTask: { [weak workspace] branch, checkouts in
                                       workspace?.state.task(checkingOut: branch, in: project.id, worktrees: checkouts)
                                   }, codeHost: CodeHosts.host(for: remote),
                                   searchMergeRequests: ReviewCreationModel.searcher(gitLab: gitLab, gitHub: gitHub, remote: remote),
                                   tickets: ReviewTicketLookup(project: project, jira: jira, gitLab: gitLab, gitHub: gitHub, remote: remote),
                                   createReview: { try await launcher.createReview(draft: $0, project: project, form: id) },
                                   recover: { try await launcher.recover($0, in: project) })
    }
}
