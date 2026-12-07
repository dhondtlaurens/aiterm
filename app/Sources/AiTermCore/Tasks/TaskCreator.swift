import Foundation

public struct TaskDraft: AgentDraft, Equatable, Sendable {
    public var ticket: JiraTicket?
    public private(set) var title = ""
    /// The whole branch, automatically named until the person edits it.
    public private(set) var branch = "feat/"
    /// Whether the task makes `branch` or checks out `existingBranch`: step 1's New / Existing switch.
    public var branchSource = BranchSource.new
    /// The branch Existing checks out as it is. Apart from `branch`, so switching back to New finds
    /// the automatic name still following the title.
    public var existingBranch = ""
    public var baseBranch: String, agent: AgentKind, model: String, reasoning: String?
    public var promptText = "", appendTicket = true
    /// Whether the new worktree starts with what the project's `.worktreeinclude` selects: step 1's
    /// checkbox, ticked unless the person unticks it. `TaskCreator` reads the files again when it
    /// creates, so one made after the sheet opened still comes.
    public var copiesWorktreeInclude = true
    private var titleEdited = false, branchEdited = false
    private var automaticPrefix = BranchType.feat

    public enum BranchSource: Equatable, Sendable { case new, existing }

    /// The branch the task works on: the new one it makes, or the existing one it checks out.
    public var workingBranch: String { branchSource == .new ? branch : existingBranch }

    /// No directory while the automatic branch has only its prefix, or an edited or existing branch is blank.
    public var worktreeSlug: String {
        if branchSource == .existing {
            return existingBranch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : BranchNaming.worktreeSlug(branch: existingBranch)
        }
        guard !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              branchEdited || branch != automaticPrefix.rawValue + "/" else { return "" }
        return BranchNaming.worktreeSlug(branch: branch)
    }

    /// A draft with no ticket and no title yet. `initial(project:state:git:agent:catalog:)` is the one a sheet
    /// opens with; this one is for a caller that knows the base branch without asking git.
    public init(ticket: JiraTicket?, baseBranch: String, agent: AgentKind, model: String, reasoning: String?) {
        self.ticket = ticket; self.baseBranch = baseBranch; self.agent = agent; self.model = model; self.reasoning = reasoning
    }

    /// A draft for `agent`, its model chosen from `catalog` — which the caller has read already. The
    /// base branch is read from git.
    public static func initial(project: Project, state: AppState, git: any GitRunning, agent: AgentKind,
                               catalog: [AgentModel], defaults: UserDefaults) -> TaskDraft {
        let preference = Self.preference(for: agent, state: state, catalog: catalog, defaults: defaults)
        return TaskDraft(ticket: nil, baseBranch: Repository(project.path, git: git).defaultBranch(), agent: agent,
                         model: preference.model, reasoning: preference.reasoning)
    }

    /// Clearing the ticket keeps the type it chose: nothing else has a better idea of the work. In
    /// Existing it names the task only: the automatic new branch it renames is not the one used.
    public mutating func apply(ticket: JiraTicket?) {
        self.ticket = ticket
        if !titleEdited { title = ticket?.summary ?? title }
        if !branchEdited {
            if let ticket { automaticPrefix = BranchType(issueType: ticket.issueType) }
            branch = automaticPrefix.rawValue + "/" + BranchNaming.branchSlug(key: ticket?.branchKey, summary: ticket?.summary ?? title)
        }
    }

    /// Both guard against being handed what they already hold: SwiftUI writes a `TextField`'s value
    /// back through its binding when editing begins and ends, not only when the text changes, so a
    /// click into another field would otherwise mark the branch hand-edited and stop it following
    /// the task name.
    public mutating func setTitle(_ t: String) {
        guard t != title else { return }
        title = t; titleEdited = true
        if !branchEdited { branch = automaticPrefix.rawValue + "/" + BranchNaming.branchSlug(key: ticket?.branchKey, summary: t) }
    }

    /// A whole branch entered in the shared Branch input. Automatic naming stops after an edit.
    public mutating func setFullBranch(_ branch: String) {
        guard branch != self.branch else { return }
        self.branch = branch; branchEdited = true
    }
}

public enum TaskCreator {
    public enum Failure: Error, Equatable, LocalizedError {
        case invalidBranch(String), emptyTitle, emptyModel
        public var errorDescription: String? {
            switch self {
            case .invalidBranch(let branch): return "“\(branch)” is not a valid Git branch name."
            case .emptyTitle: return "Enter a task name."
            case .emptyModel: return "Choose an available model."
            }
        }
    }

    /// Whether `title` names a task or review. Create refuses one that does not, and the sheets hold
    /// their first step on the same rule rather than letting it through to fail at the last.
    public static func isNamed(_ title: String) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A task or review made: its row, and what copying its `.worktreeinclude` came to — which the
    /// app says when something was left out. Never a failure of the create.
    public struct Made: Sendable {
        public let task: TaskItem
        public let worktreeInclude: WorktreeInclude.Outcome
        /// The commit a branch made just now started at, which its diffs are read against; nil for a branch or worktree
        /// adopted from an earlier attempt.
        public var startCommit: String? = nil
    }

    public static func create(draft: TaskDraft, project: Project, reserved: Set<String> = [], git: any GitRunning) throws -> Made {
        guard isNamed(draft.title) else { throw Failure.emptyTitle }
        guard !draft.model.isEmpty else { throw Failure.emptyModel }
        let branch = draft.workingBranch
        guard !branch.trimmingCharacters(in: .whitespaces).isEmpty,
              try BranchNaming.isValid(branch, git: git) else { throw Failure.invalidBranch(branch) }
        let repository = Repository(project.path, git: git)
        let slug = BranchNaming.unused(BranchNaming.worktreeSlug(branch: branch), in: project.path, reserved: reserved,
                                       registered: try repository.registeredWorktreeFolders())
        // A new branch starts from its base, so git refuses one it cannot find; an existing branch
        // only merges into it, so it is looked for here, here or on origin, before anything is made.
        if draft.branchSource == .existing { try requireBase(draft.baseBranch, in: repository) }
        // An existing branch is checked out as it is, prepared as a review's (fetched, fast-forwarded
        // when behind, refused when diverged or checked out elsewhere), but locked as a task's.
        let path = draft.branchSource == .existing
            ? try repository.addExistingBranchWorktree(slug: slug, branch: branch, kind: .task)
            : try repository.addTaskWorktree(slug: slug, branch: branch, base: draft.baseBranch)
        let task = TaskItem(id: UUID(), projectId: project.id, title: draft.title, branch: branch, worktreePath: path, baseBranch: draft.baseBranch,
                            jira: draft.ticket.map(JiraRef.init), agent: draft.agent, model: draft.model, reasoning: draft.reasoning,
                            firstPrompt: draft.promptText.isEmpty ? nil : draft.promptText, appendTicket: draft.appendTicket, createdAt: Date(), windowId: nil)
        return Made(task: task, worktreeInclude: copyIncludes(draft.copiesWorktreeInclude, from: repository, into: path))
    }

    /// `base` known here, or on origin: fetched first when only origin could have it — a branch
    /// published since the last fetch, or one a single-branch clone never fetches — and, offline,
    /// whatever was last fetched. Missing from both, it is `branchMissing`.
    private static func requireBase(_ base: String, in repository: Repository) throws {
        let origin = "refs/remotes/origin/" + base
        guard try repository.commit(base) == nil, try repository.commit(origin) == nil else { return }
        if try repository.hasOrigin {
            Log.git.attempt("Fetching \(base) before checking it as a base", level: .default) { try repository.fetchFromOrigin(base) }
            if try repository.commit(origin) != nil { return }
        }
        throw WorktreeError.branchMissing(base)
    }

    public static func createReview(draft: ReviewDraft, project: Project, reserved: Set<String> = [], git: any GitRunning) throws -> Made {
        guard isNamed(draft.title) else { throw Failure.emptyTitle }
        guard !draft.model.isEmpty else { throw Failure.emptyModel }
        guard !draft.branch.trimmingCharacters(in: .whitespaces).isEmpty,
              try BranchNaming.isValid(draft.branch, git: git) else { throw Failure.invalidBranch(draft.branch) }
        let repository = Repository(project.path, git: git)
        let slug = BranchNaming.unused(BranchNaming.reviewSlug(branch: draft.branch), in: project.path, reserved: reserved,
                                       registered: try repository.registeredWorktreeFolders())
        let path = try repository.addReviewWorktree(slug: slug, branch: draft.branch)
        let task = TaskItem(id: UUID(), projectId: project.id, title: draft.title, branch: draft.branch, worktreePath: path,
                            baseBranch: draft.mr?.targetBranch ?? "", jira: draft.ticket.map(JiraRef.init), kind: .review,
                            mr: draft.mr.map { MergeRequestRef(iid: $0.iid, title: $0.title, url: $0.url) },
                            agent: draft.agent, model: draft.model, reasoning: draft.reasoning,
                            firstPrompt: draft.promptText.isEmpty ? nil : draft.promptText, appendTicket: draft.appendTicket,
                            createdAt: Date(), windowId: nil)
        return Made(task: task, worktreeInclude: copyIncludes(draft.copiesWorktreeInclude, from: repository, into: path))
    }

    /// A merge request of the account's own as a signal picks it up: `source` checked out in a worktree named as a
    /// review's (`checkOutRequest`), `target` as its base, the row a `.task` that carries the request and the draft's
    /// ticket. A branch another worktree has checked out is git's to refuse.
    public static func createOnRequest(draft: ReviewDraft, project: Project, source: String, target: String,
                                       reserved: Set<String> = [], git: any GitRunning) throws -> Made {
        guard isNamed(draft.title) else { throw Failure.emptyTitle }
        guard !draft.model.isEmpty else { throw Failure.emptyModel }
        guard !source.trimmingCharacters(in: .whitespaces).isEmpty,
              try BranchNaming.isValid(source, git: git) else { throw Failure.invalidBranch(source) }
        let task = TaskItem(id: UUID(), projectId: project.id, title: draft.title, branch: source, worktreePath: "", baseBranch: target,
                            jira: draft.ticket.map(JiraRef.init),
                            mr: draft.mr.map { MergeRequestRef(iid: $0.iid, title: $0.title, url: $0.url) },
                            agent: draft.agent, model: draft.model, reasoning: draft.reasoning,
                            firstPrompt: draft.promptText.isEmpty ? nil : draft.promptText, appendTicket: draft.appendTicket,
                            createdAt: Date(), windowId: nil)
        return try checkOutRequest(task, project: project, source: source, target: target, reserved: reserved,
                                   copiesIncludes: draft.copiesWorktreeInclude, git: git)
    }

    /// `task` on a request's `source` branch, in a worktree named as a review's (`Repository.addReviewWorktree`), `target`
    /// as its base, and what `.worktreeinclude` selects copied in when `copiesIncludes`.
    public static func checkOutRequest(_ task: TaskItem, project: Project, source: String, target: String, reserved: Set<String> = [],
                                       copiesIncludes: Bool = true, git: any GitRunning) throws -> Made {
        let repository = Repository(project.path, git: git)
        let slug = BranchNaming.unused(BranchNaming.reviewSlug(branch: source), in: project.path, reserved: reserved,
                                       registered: try repository.registeredWorktreeFolders())
        var checkedOut = task
        checkedOut.worktreePath = try repository.addReviewWorktree(slug: slug, branch: source)
        checkedOut.baseBranch = target
        return Made(task: checkedOut, worktreeInclude: copyIncludes(copiesIncludes, from: repository, into: checkedOut.worktreePath))
    }

    /// An operator's worker's worktree, made when AiTerm starts the task: a new branch from `start` — the
    /// default branch, or a stacked task's parent's accepted commit — origin's copy of it when `fromOrigin` and origin has
    /// one. A relaunch adopts what an earlier attempt left: the worktree it made for the branch, or the branch it made,
    /// checked out afresh.
    public static func checkOutWorker(_ task: TaskItem, project: Project, start: String, fromOrigin: Bool = true, reserved: Set<String> = [],
                                      git: any GitRunning) throws -> Made {
        let repository = Repository(project.path, git: git)
        var checkedOut = task
        checkedOut.baseBranch = start
        let worktrees = try repository.worktrees()
        if let earlier = worktrees.first(where: { $0.branch == task.branch && $0.path != project.path }) {
            checkedOut.worktreePath = earlier.path
            return Made(task: checkedOut, worktreeInclude: .complete)
        }
        let slug = BranchNaming.unused(BranchNaming.worktreeSlug(branch: task.branch), in: project.path, reserved: reserved,
                                       registered: Repository.folders(under: project.path, of: worktrees))
        if try repository.commit("refs/heads/" + task.branch) != nil {
            checkedOut.worktreePath = project.path + "/" + Worktree.directoryName + "/" + slug
            try repository.restoreWorktree(at: checkedOut.worktreePath, branch: task.branch, kind: .task)
        } else {
            checkedOut.worktreePath = try repository.addTaskWorktree(slug: slug, branch: task.branch, base: start, fromOrigin: fromOrigin)
            return Made(task: checkedOut, worktreeInclude: copyIncludes(true, from: repository, into: checkedOut.worktreePath),
                        startCommit: repository.sha("refs/heads/" + task.branch))
        }
        return Made(task: checkedOut, worktreeInclude: copyIncludes(true, from: repository, into: checkedOut.worktreePath))
    }

    /// An archived row's worktree back where it was, with what `.worktreeinclude` selects copied in
    /// again — never over a file already there — and the row without a window.
    public static func restore(_ task: TaskItem, project: Project, git: any GitRunning) throws -> Made {
        let repository = Repository(project.path, git: git)
        try repository.restoreWorktree(at: task.worktreePath, branch: task.branch, kind: task.kind)
        var restored = task
        restored.windowId = nil
        return Made(task: restored, worktreeInclude: copyIncludes(true, from: repository, into: task.worktreePath))
    }

    /// What the project's `.worktreeinclude` selects, copied into the new worktree when the draft
    /// kept step 1's checkbox: after `git worktree add`, before the window opens, so the agent
    /// starts with the files.
    private static func copyIncludes(_ wanted: Bool, from repository: Repository, into worktree: String) -> WorktreeInclude.Outcome {
        wanted ? WorktreeInclude.copy(from: repository, into: worktree) : .complete
    }
}
