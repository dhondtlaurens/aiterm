import Foundation
import Synchronization

/// Git work that changes a repository runs on that repository's lane (`GitLanes`), away from
/// presentation and the cooperative executor: creation, removal, pull and rebase work in one
/// repository cannot race, and never wait for another repository's. Questions that change nothing,
/// a head or whether a checkout has unsaved work, leave the lane for the shared pool.
public struct TaskWorkflow: Sendable {
    public struct Created: Sendable {
        public let task: TaskItem
        public let command: String?
        public let launchWarning: String?
        /// What copying the project's `.worktreeinclude` came to, for the app to say when something
        /// was left out.
        public let worktreeInclude: WorktreeInclude.Outcome
    }
    /// The checkout is gone, and the row with it.
    public struct Removed: Sendable {
        /// Why the branch was left in place when it was to go: a review's holds work origin lacks, or
        /// that could not be ruled out; a task's was refused by git. Nothing to retry — the row is
        /// removed — only something worth saying.
        public var keptBranch: ReviewBranchRelease.Kept? = nil
    }

    /// The lane of `project`'s repository, shared by its creation, removal, pull and rebase work.
    static func lane(of project: Project) -> DispatchQueue { GitLanes.shared.lane(for: project.path) }
    /// Only a removal that reached git, Remove's or Archive's, may clean up an unlisted folder on retry.
    /// Kept in memory, so after a relaunch an own leftover asks again; and written before `git
    /// worktree remove` runs, so a removal git refused outright counts as reached too. Both err
    /// towards asking.
    final class RemovalAttempts: Sendable { let paths = Mutex<[UUID: String]>([:]) }
    /// Internal for the preflight's reference test, which reads the rule as it was asked before the preflight.
    let removalAttempts = RemovalAttempts()
    /// Runs every git command through the injected runner.
    let git: any GitRunning
    /// Prepares per-session adapter bundles off `@MainActor` before building interactive commands.
    let sessionBundles: SessionBundleProvider
    public init(git: any GitRunning, sessionBundles: SessionBundleProvider = .none) {
        self.git = git
        self.sessionBundles = sessionBundles
    }

    /// The person's explicit choice to create an empty first commit, serialized with checkouts.
    ///
    /// When Git has no name or email for it, `others`, the person's other projects, say who they are: one clear identity is
    /// saved for this repository and used, and anything less throws `GitIdentityNeeded` for a form to ask. `answer` is what
    /// it was told; one given for a reading that has changed since is asked again, never swapped for another unasked.
    /// Returns who the commit is by when AiTerm filled something in.
    @discardableResult
    public func initializeRepository(_ project: Project, on branch: String, others: [Project] = [],
                                     answer: GitIdentityAnswer? = nil) async throws -> GitIdentity? {
        let git = git, lane = Self.lane(of: project)
        func initialize(_ answer: GitIdentityAnswer?) async throws -> GitIdentity? {
            try await BackgroundWork.run(on: lane) { try Repository(project.path, git: git).initializeEmptyRepository(on: branch, answer: answer) }
        }
        do { return try await initialize(answer) }
        catch RepositoryInitializationError.identityMissing(_, let here, mayFill: true) {
            let choice = GitIdentityChoice(here: here, findings: try await identities(in: others, for: here))
            guard answer == nil, let clear = choice.clear else { throw GitIdentityNeeded(branch: branch, question: choice.question) }
            do { return try await initialize(GitIdentityAnswer(here: here, identity: clear)) }
            catch RepositoryInitializationError.identityMissing(_, let now, mayFill: true) {
                // Set in part while the projects were read: what was clear is about another reading.
                throw GitIdentityNeeded(branch: branch, question: GitIdentityChoice(here: now, findings: try await identities(in: others, for: now)).question)
            }
        }
    }

    /// Who the other projects say the person is: what each has configured, then, only if that leaves the known email
    /// without a name, the names on commits by it.
    private func identities(in projects: [Project], for here: GitIdentityReading) async throws -> GitIdentityFindings {
        let git = git
        var findings = GitIdentityFindings()
        for part in try await inOrder(projects, { await GitIdentityFindings.configured(in: $0, git: git) }) { findings.add(part) }
        if let email = findings.emailToSearch(for: here) {
            for part in try await inOrder(projects, { await GitIdentityFindings.authors(of: email, in: $0, git: git) }) { findings.add(part) }
        }
        return findings
    }

    /// `reserved` is the worktree folders archived rows come back to, which a new one must not take.
    public func create(draft: TaskDraft, project: Project, reserved: Set<String> = []) async throws -> Created {
        try await checkOut(draft, prompt: Self.prompt(of: draft), in: project) { try TaskCreator.create(draft: draft, project: project, reserved: reserved, git: $0) }
    }

    public func createReview(draft: ReviewDraft, project: Project, reserved: Set<String> = []) async throws -> Created {
        try await checkOut(draft, prompt: Self.prompt(of: draft), in: project) { try TaskCreator.createReview(draft: draft, project: project, reserved: reserved, git: $0) }
    }

    /// A merge request of the account's own, as a signal picks it up: the request's `source` branch in a worktree named as
    /// a review's, `target` as its base, the row a `.task` (`TaskCreator.createOnRequest`). Its agent command is built as
    /// a form's create builds it: the ordinary launch, never a worker's.
    public func createOnRequest(draft: ReviewDraft, project: Project, source: String, target: String,
                                reserved: Set<String> = []) async throws -> Created {
        try await checkOut(draft, prompt: Self.prompt(of: draft), in: project) {
            try TaskCreator.createOnRequest(draft: draft, project: project, source: source, target: target, reserved: reserved, git: $0)
        }
    }

    /// The first prompt a task's draft starts its agent with: its text, and the ticket's description when its switch is on.
    public static func prompt(of draft: TaskDraft) -> String? {
        AgentCommand.composePrompt(userText: draft.promptText, ticket: draft.ticket, appendTicket: draft.appendTicket)
    }

    /// A review's, or an own request's, first prompt: as a task's, and the request's description when its switch is on.
    /// The ticket, when one was picked and step 3's checkbox kept, so the reviewer reads it too.
    public static func prompt(of draft: ReviewDraft) -> String? {
        AgentCommand.composePrompt(userText: draft.promptText, ticket: draft.ticket, appendTicket: draft.appendTicket,
                                   request: draft.mr, appendRequest: draft.appendRequest)
    }

    /// Creates or adopts a worker checkout on its repository's lane, as manual tasks are. A new branch's baseline is the
    /// commit it started at, origin's or local (`fromOrigin`). Adoption records its fork: work already on the branch must
    /// not become the worker's starting baseline.
    public func checkOutWorker(_ task: TaskItem, project: Project, start: String, fromOrigin: Bool = true,
                               reserved: Set<String> = []) async throws -> (made: TaskCreator.Made, baseline: String?) {
        let git = git
        return try await BackgroundWork.run(on: Self.lane(of: project)) {
            let made = try TaskCreator.checkOutWorker(task, project: project, start: start, fromOrigin: fromOrigin, reserved: reserved,
                                                      git: git)
            if let started = made.startCommit { return (made, started) }
            return (made, try Repository(made.task.worktreePath, git: git).mergeBase(start, "HEAD"))
        }
    }

    /// A request's worker checkout on its repository's lane: the request's `source` branch in a worktree named as a
    /// review's (`Repository.addReviewWorktree`), `target` as its base, and what `.worktreeinclude` selects copied in.
    public func checkOutRequest(_ task: TaskItem, project: Project, source: String, target: String,
                                reserved: Set<String> = []) async throws -> TaskCreator.Made {
        let git = git
        return try await BackgroundWork.run(on: Self.lane(of: project)) {
            try TaskCreator.checkOutRequest(task, project: project, source: source, target: target, reserved: reserved, git: git)
        }
    }

    /// The selected reviewer's ordinary interactive command in the task that owns the branch.
    /// No checkout is made, so command preparation errors return to the form for a retry.
    public func reviewCommand(draft: ReviewDraft, in task: TaskItem) async throws -> String {
        try await tabCommand(draft: draft, prompt: Self.prompt(of: draft), in: task)
    }

    /// The agent command a New Task on a branch `task` already has checked out starts its tab with:
    /// the draft's agent, model, reasoning and prompt, in `task`'s worktree.
    public func tabCommand(draft: TaskDraft, in task: TaskItem) async throws -> String {
        try await tabCommand(draft: draft, prompt: Self.prompt(of: draft), in: task)
    }

    private func tabCommand(draft: some AgentDraft, prompt: String?, in task: TaskItem) async throws -> String {
        let git = git, bundles = sessionBundles, agent = draft.agent, model = draft.model, reasoning = draft.reasoning
        return try await BackgroundWork.run(on: GitLanes.shared.lane(for: task.worktreePath)) {
            let bundle = bundles.prepare(for: agent)
            return try AgentCommand.build(agent: agent, model: model, reasoning: reasoning,
                                          prompt: prompt, worktreePath: task.worktreePath, git: git,
                                          sessionBundle: bundle)
        }
    }

    /// The ordinary agent command `prompt` starts `task`'s agent with, built as a form's create builds it: the task's
    /// agent, model and reasoning, never a worker's flags. `resuming` continues that conversation with the prompt.
    public func command(for task: TaskItem, prompt: String, resuming: String? = nil) async throws -> String {
        let git = git, bundles = sessionBundles
        return try await BackgroundWork.run(on: GitLanes.shared.lane(for: task.worktreePath)) {
            let bundle = bundles.prepare(for: task.agent)
            return try AgentCommand.build(agent: task.agent, model: task.model, reasoning: task.reasoning, prompt: prompt,
                                          worktreePath: task.worktreePath, git: git, resuming: resuming,
                                          sessionBundle: bundle)
        }
    }

    /// Makes the checkout, then the agent command for it. A command that cannot be built is a
    /// launch warning, never a failure: it must not discard a real checkout.
    private func checkOut(_ draft: some AgentDraft & Sendable, prompt: String?, in project: Project,
                          _ make: @escaping @Sendable (any GitRunning) throws -> TaskCreator.Made) async throws -> Created {
        let git = git, bundles = sessionBundles
        return try await BackgroundWork.run(on: Self.lane(of: project)) {
            let made = try make(git), task = made.task
            do {
                let bundle = bundles.prepare(for: draft.agent)
                let command = try AgentCommand.build(agent: draft.agent, model: draft.model, reasoning: draft.reasoning,
                                                     prompt: prompt, worktreePath: task.worktreePath, git: git,
                                                     sessionBundle: bundle)
                return Created(task: task, command: command, launchWarning: nil, worktreeInclude: made.worktreeInclude)
            } catch {
                return Created(task: task, command: nil, launchWarning: error.localizedDescription, worktreeInclude: made.worktreeInclude)
            }
        }
    }

    /// Whether removing the task's worktree without `force` would be refused for its uncommitted
    /// changes or untracked files.
    public func hasUnsavedWork(task: TaskItem, project: Project) async throws -> Bool {
        guard task.hasCheckout else { return false }
        let git = git
        return try await BackgroundWork.run {
            try Repository(project.path, git: git).hasUnsavedWork(at: task.worktreePath)
        }
    }

    /// What a removal or an archive reads of the task's worktree before it asks or closes anything, from one listing of
    /// the repository's worktrees: what `head(of:in:)` says, and whether to ask before deleting a folder git does not
    /// list. Whether it holds unsaved work is asked after, by `hasUnsavedWork(task:project:)` with a listing of its own,
    /// right before git status: only that listing says the folder is still this repository's worktree then.
    public struct Preflight: Equatable, Sendable {
        /// What the worktree is on, as `head(of:in:)` says it.
        public let head: WorktreeHead
        /// An unlisted directory is not evidence of our failed removal: ask before deleting it. True when the folder is
        /// there, git does not list it, and this workflow's own removal of it never reached git.
        public let needsRemovalConfirmation: Bool
    }

    /// The task's `Preflight`, its repository's worktrees listed once, on the shared pool. A task with no checkout, or
    /// whose folder is gone, lists nothing.
    public func preflight(task: TaskItem, project: Project) async throws -> Preflight {
        let git = git, attempts = removalAttempts
        return try await BackgroundWork.run {
            guard task.hasCheckout, FileManager.default.fileExists(atPath: task.worktreePath) else {
                return Preflight(head: .missing, needsRemovalConfirmation: false)
            }
            let worktree = try Repository(project.path, git: git).worktree(at: task.worktreePath)
            return Preflight(head: worktree.map { $0.branch.map(WorktreeHead.branch) ?? .detached } ?? .missing,
                             needsRemovalConfirmation: worktree == nil && !attempts.paths.withLock { $0[task.id] == task.worktreePath })
        }
    }

    /// Whether deleting the task's branch would lose commits only it has: its tip is neither on its
    /// base (`Repository.isMerged`) nor on its upstream. False for a review, whose branch is never
    /// deleted on request, and for a branch that is not there. Thrown when git could not answer.
    public func branchHasUnmergedCommits(of task: TaskItem, in project: Project) async throws -> Bool {
        guard task.kind != .review else { return false }
        let git = git
        return try await BackgroundWork.run {
            let repository = Repository(project.path, git: git)
            guard try repository.commit("refs/heads/" + task.branch) != nil else { return false }
            return try !repository.isMerged(task.branch, into: task.baseBranch) && !repository.isOnUpstream(task.branch)
        }
    }

    /// `allowUnlisted` is the person's consent to delete a folder git no longer lists
    /// (`Preflight.needsRemovalConfirmation`). `discardingUnmerged` is the person's consent to lose
    /// commits only the branch has (`branchHasUnmergedCommits`).
    public func remove(task: TaskItem, project: Project, deleteBranch: Bool, discardingUnmerged: Bool = false, force: Bool,
                       allowUnlisted: Bool = false, preserveBranch: Bool = false) async throws -> Removed {
        let git = git, attempts = removalAttempts
        return try await BackgroundWork.run(on: Self.lane(of: project)) {
            try Self.takeWorktree(of: task, from: project, force: force, git: git, allowUnlisted: allowUnlisted, attempts: attempts)
            attempts.paths.withLock { _ = $0.removeValue(forKey: task.id) }
            return preserveBranch ? Removed()
                : Self.releaseBranch(of: task, in: project, deleteBranch: deleteBranch, discardingUnmerged: discardingUnmerged, git: git)
        }
    }

    /// Archive's git: the worktree, and nothing else — the branch stays as it is. `allowUnlisted` as
    /// for `remove`.
    public func archive(task: TaskItem, project: Project, force: Bool, allowUnlisted: Bool = false) async throws {
        let git = git, attempts = removalAttempts
        try await BackgroundWork.run(on: Self.lane(of: project)) {
            try Self.takeWorktree(of: task, from: project, force: force, git: git, allowUnlisted: allowUnlisted, attempts: attempts)
            attempts.paths.withLock { _ = $0.removeValue(forKey: task.id) }
        }
    }

    /// A checkout deleted outside AiTerm: git's record of it cleared — unlocked, then pruned. Its lock
    /// keeps the record from `git worktree prune`, and git refuses its folder and its branch to every
    /// later worktree while the record is there. Nothing is done once the folder is back. Best-effort:
    /// the task goes either way, and Remove's own pass clears a record that is still there.
    public func forgetDeletedCheckout(of task: TaskItem, in project: Project) async {
        guard task.hasCheckout else { return }
        let git = git
        await BackgroundWork.run(on: Self.lane(of: project)) {
            guard !FileManager.default.fileExists(atPath: task.worktreePath) else { return }
            Log.git.attempt("Forgetting the deleted checkout \(task.worktreePath)") {
                try Repository(project.path, git: git).forgetWorktreeRecord(at: task.worktreePath)
            }
        }
    }

    /// An archived row's branch, its worktree long gone: deleted when asked for — a review's released —
    /// as Remove does.
    public func forgetArchived(task: TaskItem, project: Project, deleteBranch: Bool, discardingUnmerged: Bool = false) async throws -> Removed {
        let git = git
        return await BackgroundWork.run(on: Self.lane(of: project)) {
            Self.releaseBranch(of: task, in: project, deleteBranch: deleteBranch, discardingUnmerged: discardingUnmerged, git: git)
        }
    }

    public func head(of task: TaskItem, in project: Project) async throws -> WorktreeHead {
        let git = git
        return try await BackgroundWork.run { try Repository(project.path, git: git).head(at: task.worktreePath) }
    }

    public func restore(_ task: TaskItem, project: Project) async throws -> TaskCreator.Made {
        let git = git
        return try await BackgroundWork.run(on: Self.lane(of: project)) { try TaskCreator.restore(task, project: project, git: git) }
    }

    /// The task's worktree removed — or, already gone, unlocked and pruned. A folder git no longer
    /// lists goes only with consent, or when this workflow's own removal of it reached git before.
    private static func takeWorktree(of task: TaskItem, from project: Project, force: Bool, git: any GitRunning,
                                     allowUnlisted: Bool, attempts: RemovalAttempts) throws {
        // An operator's task not started yet has no worktree to remove, unlock or prune.
        guard task.hasCheckout else { return }
        let repository = Repository(project.path, git: git)
        if FileManager.default.fileExists(atPath: task.worktreePath) {
            try repository.removeWorktree(at: task.worktreePath, deleteBranch: nil, force: force,
                                          allowUnlisted: allowUnlisted || attempts.paths.withLock { $0[task.id] == task.worktreePath },
                                          onRemoving: { attempts.paths.withLock { $0[task.id] = task.worktreePath } })
        } else {
            try repository.forgetWorktreeRecord(at: task.worktreePath)
        }
    }

    /// The task's branch after its worktree went: a review's released, a task's deleted when asked.
    /// A task's branch git refuses to delete is kept, and the result says why.
    private static func releaseBranch(of task: TaskItem, in project: Project, deleteBranch: Bool, discardingUnmerged: Bool,
                                      git: any GitRunning) -> Removed {
        let repository = Repository(project.path, git: git)
        // A review's branch is the merge request's: never deleted on request — a caller may ask and
        // simply not get it — but released by `releaseReviewBranch` below, which deletes only a
        // local copy with nothing origin lacks. The worktree is ours and is removed as a task's is.
        let deleteBranch = deleteBranch && task.kind != .review
        if task.kind == .review {
            guard case .kept(let why) = repository.releaseReviewBranch(task.branch, target: task.baseBranch) else {
                return Removed()
            }
            return Removed(keptBranch: why)
        }
        guard deleteBranch else { return Removed() }
        do {
            // A branch already gone has nothing left to delete.
            let refs = try git.run(["for-each-ref", "--format=%(refname)", "refs/heads/" + task.branch], in: project.path)
            if refs.split(separator: "\n").contains(Substring("refs/heads/" + task.branch)) {
                // Force authorizes discarding checkout changes, never unmerged commits — so the
                // question is whether the commits survive somewhere else, or the person agreed to
                // lose them. `git branch -d` answers a narrower one, asking about HEAD and the
                // branch's upstream, and the project's checkout is usually sitting on some other
                // task's branch; that refuses branches already merged into their base. Ask about the
                // base ourselves, and `-D` is then no less safe than `-d`: the commits demonstrably
                // live on in the base.
                let force = try discardingUnmerged || repository.isMerged(task.branch, into: task.baseBranch)
                // Otherwise git has the last word, and the result says what it says.
                try git.run(["branch", force ? "-D" : "-d", task.branch], in: project.path)
            }
            return Removed()
        } catch let error as GitError where error.stderr.contains("not fully merged") {
            let base = task.baseBranch.isEmpty ? "its base" : task.baseBranch
            return Removed(keptBranch: .notDeleted("it has commits that aren’t on \(base)"))
        } catch {
            return Removed(keptBranch: .notDeleted(GitError.sentence(of: error)))
        }
    }

    /// "Pull main", on the lane creation and removal use: all three move branches.
    public func pullDefaultBranch(of project: Project) async throws -> DefaultBranchPull {
        let git = git
        return try await BackgroundWork.run(on: Self.lane(of: project)) {
            try Repository(project.path, git: git).pullDefaultBranch()
        }
    }

    /// The rebase a diverged pull offers, on the same lane.
    public func rebaseDefaultBranch(of project: Project) async throws -> BranchRebase {
        let git = git
        return try await BackgroundWork.run(on: Self.lane(of: project)) {
            try Repository(project.path, git: git).rebaseDefaultBranch()
        }
    }

    /// The rebase a review's diverged branch offers, on the same lane.
    public func rebaseOntoOrigin(_ branch: String, in project: Project) async throws -> BranchRebase {
        let git = git
        return try await BackgroundWork.run(on: Self.lane(of: project)) {
            try Repository(project.path, git: git).rebaseOntoOrigin(branch)
        }
    }

    /// The switch a review of a branch in the project's own folder offers, on the same lane.
    public func switchProjectFolder(of project: Project, off branch: String, to target: String) async throws {
        let git = git
        try await BackgroundWork.run(on: Self.lane(of: project)) {
            try Repository(project.path, git: git).switchProjectFolder(off: branch, to: target)
        }
    }
}
