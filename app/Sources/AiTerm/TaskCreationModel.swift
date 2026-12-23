import Foundation
import AiTermCore

/// New Task's part of `CreationModel`: it searches the project's tickets, names the worktree
/// after the task, and its prompt carries the ticket. On an existing branch it follows which task
/// already has that branch checked out, as New Review does.
@MainActor
@Observable
final class TaskCreation: CreationKind {
    typealias Draft = TaskDraft
    typealias Item = JiraTicket
    static let formName = "New task"
    static let stepNames = ["Task", "Agent", "Prompt"]

    /// Whether Jira is connected: the placeholder names only GitLab's issues when it is not.
    fileprivate(set) var jiraConnected: Bool
    fileprivate let recovery: @MainActor (CreationFailure.Recovery) async throws -> Void
    fileprivate let findOwner: (String, [Worktree]) -> TaskItem?
    fileprivate(set) var checkouts: [Worktree] = []
    fileprivate(set) var owningTask: TaskItem?

    init(jiraConnected: Bool, findOwner: @escaping (String, [Worktree]) -> TaskItem?,
         recovery: (@MainActor (CreationFailure.Recovery) async throws -> Void)?) {
        self.jiraConnected = jiraConnected; self.findOwner = findOwner
        self.recovery = recovery ?? { _ in
            throw ActionUnavailable("Repository initialization is unavailable. Create the first commit in the project folder, then retry.")
        }
    }

    func recover(_ recovery: CreationFailure.Recovery) async throws { try await self.recovery(recovery) }

    func draftChanged(from old: TaskDraft, in model: TaskCreationModel) {
        let new = model.draft
        if old.baseBranch != new.baseBranch { model.dropFailure() }
        if old.branchSource != new.branchSource || old.existingBranch != new.existingBranch {
            model.findOwningTask()
            // A refusal and its fix were about the branch the draft has just left.
            model.dropFailure()
        }
    }

    func slug(for draft: TaskDraft) -> String { draft.worktreeSlug }
    func branch(of draft: TaskDraft) -> String { draft.workingBranch }

    /// The owning task's name when it opens in one.
    func name(of draft: TaskDraft) -> String { owningTask?.title ?? draft.title }

}

/// The New Task form's state.
typealias TaskCreationModel = CreationModel<TaskCreation>

extension CreationModel where Kind == TaskCreation {
    convenience init(id: UUID = UUID(), project: Project, draft: TaskDraft, context: CreationContext,
                     searchIssues: @escaping @MainActor (String) async throws -> [JiraTicket],
                     jiraConnected: Bool = true,
                     owningTask: @escaping (_ branch: String, _ checkouts: [Worktree]) -> TaskItem? = { _, _ in nil },
                     createTask: @escaping @MainActor (TaskDraft) async throws -> Void,
                     recover: (@MainActor (CreationFailure.Recovery) async throws -> Void)? = nil) {
        let kind = TaskCreation(jiraConnected: jiraConnected, findOwner: owningTask, recovery: recover)
        self.init(id: id, kind: kind, project: project, draft: draft, context: context,
                  search: searchIssues, submit: createTask)
        findOwningTask()
    }

    func reconnect(search: @escaping @MainActor (String) async throws -> [JiraTicket], jiraConnected: Bool) async {
        kind.jiraConnected = jiraConnected
        await reconnect(search: search)
    }

    /// The task an Existing branch would open in, because its worktree has the branch checked out
    /// now, against the last `loadCheckouts`; nil for a new branch. Found when either changes, never
    /// on a render, as New Review's is.
    var owningTask: TaskItem? { kind.owningTask }

    fileprivate func findOwningTask() {
        kind.owningTask = draft.branchSource == .existing && !draft.existingBranch.isEmpty
            ? kind.findOwner(draft.existingBranch, kind.checkouts) : nil
    }

    /// What git reports checked out, read off the main actor when the form opens. Unknown, no task
    /// is found to own the branch, and git refuses the task's own worktree if one does.
    func loadCheckouts() async {
        let path = project.path, git = git
        let found = await Log.git.attempt("Listing the worktrees of \(path)") {
            try await BackgroundWork.run { try Repository(path, git: git).worktrees() }
        }
        guard !Task.isCancelled else { return }
        kind.checkouts = found ?? []
        findOwningTask()
    }

    /// Create's label: Open in Task when the branch is a task's, as New Review's is.
    var createLabel: String { owningTask.map { "Open in \($0.kindName)" } ?? "Create Task" }

    /// Where the window opens: the owning task's, or a new worktree.
    var destination: Destination? {
        if let owningTask { return .existing(owningTask, branch: draft.workingBranch) }
        guard !worktreeSlug.isEmpty else { return nil }
        return .worktree(project: project, slug: worktreeSlug, branch: draft.workingBranch, base: draft.branchSource == .new ? draft.baseBranch : nil)
    }

    /// The ticket field's placeholder names what it searches: the linked Jira projects, or — with
    /// none linked — every project the account can see, which needs no naming; and the project's
    /// GitLab issues once the list has shown one, since a repository without open issues adds none.
    var ticketPlaceholder: String {
        Self.ticketPlaceholder(jiraProjects: project.jiraProjects.map(\.key), jiraConnected: kind.jiraConnected,
                               gitLabIssues: results.contains { $0.issueNumber != nil })
    }

    nonisolated static func ticketPlaceholder(jiraProjects: [String], jiraConnected: Bool, gitLabIssues: Bool) -> String {
        switch (gitLabIssues, jiraConnected, jiraProjects.isEmpty) {
        case (false, _, true): "Search by key or title"
        case (false, _, false): "Search \(jiraProjects.sentenceList) by key or title"
        case (true, false, _): "Search GitLab issues by #number or title"
        case (true, true, true): "Search Jira and GitLab issues by key, #number or title"
        case (true, true, false): "Search \(jiraProjects.sentenceList) and GitLab issues by key, #number or title"
        }
    }

    nonisolated static let connectJira = "Connect Jira in Settings › Integrations, or continue without a ticket."

    /// An empty query lists the person's open Jira tickets, across every linked Jira project, and the
    /// open issues of the project's GitLab repository when its remote is on the connected GitLab, in
    /// one list by when each last changed (`TicketSearch`); anything else searches for it in both.
    /// `jira` and `gitLab` are the connections as last read: reading them is a Keychain call, too slow for every
    /// keystroke on the main actor, so one changed in Settings meanwhile is handed on (`reconnect`).
    static func ticketSearcher(for project: Project, jira: JiraConfig?, gitLab: GitLabConfig? = nil,
                               remote: RemoteInfo? = nil) -> @MainActor (String) async throws -> [JiraTicket] {
        let search = TicketSearch(jira: jiraSource(for: project, jira: jira), jiraUnavailable: connectJira,
                                  gitLabIssues: gitLabIssueSource(gitLab: gitLab, remote: remote))
        return { text in try await search.tickets(matching: text) }
    }

    nonisolated static func jiraSource(for project: Project, jira: JiraConfig?) -> TicketSearch.Source? {
        guard let jira else { return nil }
        let jiraProjects = project.jiraProjects
        return { text in
            let client = JiraClient(config: jira)
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? try await client.myOpenIssues(projects: jiraProjects)
                : try await client.search(text: text, projects: jiraProjects)
        }
    }

    /// The project's GitLab issues, when its remote is on the one GitLab host that is connected.
    nonisolated static func gitLabIssueSource(gitLab: GitLabConfig?, remote: RemoteInfo?) -> TicketSearch.Source? {
        guard let remote, case .gitLab(let config, let path)? = try? CodeHosts.connection(for: remote, gitLab: gitLab, gitHub: nil)
        else { return nil }
        let client = GitLabClient(config: config, project: path)
        return { text in try await client.issues(search: text) }
    }
}
