import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite(.blocking) struct TaskCreatorTests {
    let git = GitRunner.hermetic()
    let defaults = ScratchDefaults.make()
    var repo: String
    var project: Project

    init() throws {
        let folder = try GitFixture.makeRepo(prefix: "tc-", git: git)
        repo = try git.run(["rev-parse", "--show-toplevel"], in: folder)
        project = Project.make(name: "repo", path: repo, addedAt: Date())
    }

    /// A home with no agent configuration in it, so the draft's model comes from the catalogue's
    /// documented fallback rather than from whichever CLIs the machine running the tests has.
    var bareHome: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func head(_ path: String) throws -> String {
        try git.run(["rev-parse", "HEAD"], in: path).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An operator's worker gets its worktree when it starts, on a new branch from its start point —
    /// a stacked task's parent's accepted commit — and a relaunch adopts the one an earlier attempt made.
    @Test func aWorkersWorktreeBranchesFromItsStartPointAndARelaunchAdoptsIt() throws {
        let accepted = try head(repo)
        try git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "later"], in: repo)
        let made = try TaskCreator.checkOutWorker(TaskItem.make(project: project.id, title: "W", branch: "feat/w", baseBranch: "", agent: .codex,
            firstPrompt: "Do it.", createdAt: Date()), project: project, start: accepted, git: git)
        #expect(made.task.worktreePath.hasPrefix(repo + "/.worktrees/"))
        #expect(made.task.baseBranch == accepted)
        #expect(try head(made.task.worktreePath) == accepted)
        let again = try TaskCreator.checkOutWorker(TaskItem.make(project: project.id, title: "W", branch: "feat/w", baseBranch: "", agent: .codex,
            firstPrompt: "Do it.", createdAt: Date()), project: project, start: accepted, git: git)
        #expect(again.task.worktreePath == made.task.worktreePath)
    }

    @Test func aWholeBranchFollowsAutomaticNamingUntilEdited() {
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "opus", reasoning: nil)
        #expect(draft.branch == "feat/")
        #expect(draft.worktreeSlug.isEmpty)
        draft.setFullBranch(draft.branch)
        draft.setTitle("First title")
        #expect(draft.branch == "feat/first-title")
        draft.apply(ticket: JiraTicket(key: "SHOP-12", summary: "Broken link", description: nil, issueType: "Bug", status: nil, url: "u"))
        #expect(draft.branch == "fix/shop-12-broken-link")
        draft.setTitle("Repair link")
        #expect(draft.branch == "fix/shop-12-repair-link")
        draft.apply(ticket: nil)
        #expect(draft.branch == "fix/repair-link", "clearing keeps the automatic prefix")
        draft.setFullBranch("release/custom")
        draft.setTitle("Another title")
        draft.apply(ticket: JiraTicket(key: "SHOP-13", summary: "Feature", description: nil, issueType: "Story", status: nil, url: "u"))
        draft.apply(ticket: nil)
        #expect(draft.branch == "release/custom")
        #expect(draft.worktreeSlug == BranchNaming.worktreeSlug(branch: "release/custom"))
        draft.setFullBranch("  ")
        #expect(draft.worktreeSlug.isEmpty)
    }

    @Test func testDraftFollowsTicketUntilEdited() {
        var state = AppState.empty; state.lastAgentByProject[project.id] = .codex; state.lastModelByAgent[.codex] = "gpt-5.6"
        var d = TaskDraft.initial(project: project, state: state, git: git, home: bareHome, defaults: defaults)
        #expect(d.agent == .codex); #expect(d.model == "gpt-5.6"); #expect(d.baseBranch == "main")
        d.apply(ticket: JiraTicket(key: "WEB-5447", summary: "Add graceful SIGTERM", description: nil, issueType: "Task", status: nil, url: "u"))
        #expect(d.title == "Add graceful SIGTERM"); #expect(d.branch == "feat/web-5447-add-graceful-sigterm")
        d.setFullBranch("feat/custom")
        d.apply(ticket: JiraTicket(key: "SHOP-1", summary: "Other", description: nil, issueType: "Bug", status: nil, url: "u"))
        #expect(d.title == "Other", "title still follows"); #expect(d.branch == "feat/custom", "edited branch is kept")
    }

    @Test func aDraftAsksGitForTheDefaultBranch() {
        let recording = RecordingGitRunner(forwardingTo: git)
        let asked = TaskDraft.initial(project: project, state: .empty, git: recording, agent: .claude, catalog: [], defaults: defaults)
        #expect(asked.baseBranch == "main")
        #expect(recording.calls.count == 1)
    }

    /// SwiftUI hands a `TextField`'s value back through its binding when editing begins and ends,
    /// not only when the text changes — so `setFullBranch` and `setTitle` are called with what they
    /// already hold merely because the user clicked another field. A write of the same value must
    /// not count as an edit, or the branch stops following the task name after a stray click.
    @Test func testAWriteOfTheSameValueIsNotAnEdit() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("First name")
        #expect(d.branch == "feat/first-name")
        d.setFullBranch(d.branch)
        d.setTitle(d.title)
        d.setTitle("Second Name Here")
        #expect(d.title == "Second Name Here")
        #expect(d.branch == "feat/second-name-here", "the branch still follows the task name")
    }

    /// An automatic branch follows the ticket's issue type and summary.
    @Test func testTheBranchPrefixFollowsTheTicket() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        #expect(d.branch == "feat/")
        d.apply(ticket: JiraTicket(key: "SHOP-12", summary: "Broken link", description: nil, issueType: "Bug", status: nil, url: "u"))
        #expect(d.branch == "fix/shop-12-broken-link")
        d.apply(ticket: JiraTicket(key: "SHOP-13", summary: "Tidy", description: nil, issueType: "Task", status: nil, url: "u"))
        #expect(d.branch == "feat/shop-13-tidy")
    }

    /// The branch a typed task name produces is that name lowercased, with everything that is not a
    /// letter or a digit collapsed to a single dash.
    @Test func testATypedTaskNameLowercasesAndDashesIntoTheBranch() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Fix the JIRA select  (again!)")
        #expect(d.branch == "feat/fix-the-jira-select-again")
    }

    /// Before anything is typed the sheet previews no worktree directory — not the type alone, which
    /// is what slugging the bare `feat/` would give.
    @Test func testAnEmptyBranchNamePreviewsNoWorktreeDirectory() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        #expect(d.worktreeSlug == "")
        d.setTitle("Broken link")
        #expect(d.worktreeSlug == "broken-link")
        d.setFullBranch("")
        #expect(d.worktreeSlug == "")
    }

    /// A model remembered from a previous run that the CLI no longer lists must not reach the
    /// command line: the draft falls back to a model the CLI does list.
    @Test func testDraftDropsARememberedModelTheCliNoLongerLists() {
        var state = AppState.empty
        state.lastAgentByProject[project.id] = .codex
        state.lastModelByAgent[.codex] = "gpt-4-retired"
        let d = TaskDraft.initial(project: project, state: state, git: git, home: bareHome, defaults: defaults)
        #expect(d.model == "gpt-5.6")
    }

    /// Reasoning follows the model: a level the new model does not publish is replaced by its own
    /// default instead of being passed through.
    @Test func testSetModelKeepsASupportedEffortAndReplacesAnUnsupportedOne() {
        var state = AppState.empty; state.lastAgentByProject[project.id] = .codex
        var d = TaskDraft.initial(project: project, state: state, git: git, home: bareHome, defaults: defaults)
        let catalog = [AgentModel(id: "a", label: "A", detail: nil, efforts: ["low", "high"], defaultEffort: "high"),
                       AgentModel(id: "b", label: "B", detail: nil, efforts: ["max"], defaultEffort: "max")]
        d.reasoning = "low"
        d.setModel("a", catalog: catalog)
        #expect(d.reasoning == "low", "a level the model supports is kept")
        d.setModel("b", catalog: catalog)
        #expect(d.reasoning == "max", "a level it does not support becomes the model's default")
    }

    @Test func testProviderDefaultsApplyAcrossProjectsAndWhenSwitchingAgents() {
        let defaults = ScratchDefaults.make()
        let home = bareHome
        defer { try? FileManager.default.removeItem(at: home) }
        ModelSettings.save(ModelPreference(model: "sonnet", reasoning: "low"), for: .claude, defaults: defaults)
        ModelSettings.save(ModelPreference(model: "gpt-5.6", reasoning: "xhigh"), for: .codex, defaults: defaults)
        var state = AppState.empty
        state.lastModelByAgent[.claude] = "opus"
        var draft = TaskDraft.initial(project: project, state: state, git: git, home: home, defaults: defaults)
        #expect(draft.model == "sonnet")
        #expect(draft.reasoning == "low")
        var anotherProject = project
        anotherProject.id = UUID()
        let another = TaskDraft.initial(project: anotherProject, state: state, git: git, home: home, defaults: defaults)
        #expect(another.model == "sonnet")
        #expect(another.reasoning == "low")
        draft.setAgent(.codex, state: state, home: home, defaults: defaults)
        #expect(draft.model == "gpt-5.6")
        #expect(draft.reasoning == "xhigh")
        draft.reasoning = "medium"
        draft.setAgent(.claude, state: state, home: home, defaults: defaults)
        #expect(draft.model == "sonnet")
        #expect(draft.reasoning == "low")
        draft.setModel("opus", catalog: ModelCatalogue(home: home, runner: .nothingInstalled).read(.claude).models)
        #expect(ModelSettings.load(for: .claude, defaults: defaults)?.model == "sonnet")
    }

    @Test func aBranchValidationTimeoutIsNotAnInvalidBranch() throws {
        var draft = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        draft.setTitle("Valid branch")
        do {
            _ = try TaskCreator.create(draft: draft, project: project, git: TimingOutGitRunner(["check-ref-format"], code: 128))
            Issue.record("expected a timeout")
        } catch {
            #expect((error as? GitError)?.timedOut == true)
        }
    }

    @Test func testCreateBuildsWorktreeAndTaskItem() throws {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.apply(ticket: JiraTicket(key: "WEB-1", summary: "Thing", description: "Do it", issueType: "Task", status: nil, url: "https://x/browse/WEB-1"))
        d.promptText = "/plan"
        let task = try TaskCreator.create(draft: d, project: project, git: .hermetic()).task
        #expect(task.worktreePath == repo + "/.worktrees/web-1-thing")
        #expect(task.branch == "feat/web-1-thing"); #expect(task.jira?.key == "WEB-1"); #expect(task.title == "Thing")
        #expect(FileManager.default.fileExists(atPath: task.worktreePath + "/.git"))
        #expect(task.windowId == nil)
    }

    @Test func testBranchWithoutAsciiStillGetsItsOwnWorktreeDirectory() throws {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("x"); d.setFullBranch("feat/日本語")
        let task = try TaskCreator.create(draft: d, project: project, git: .hermetic()).task
        let worktreesDir = repo + "/.worktrees/"
        #expect(task.worktreePath.hasPrefix(worktreesDir))
        #expect(task.worktreePath.count > worktreesDir.count, "the slug must never be empty: \(task.worktreePath)")
        #expect(FileManager.default.fileExists(atPath: task.worktreePath + "/.git"))
    }

    /// The directory drops the branch's type, so `feat/login` and `fix/login` both wanted
    /// `.worktrees/login` and the second create failed in `git worktree add`.
    @Test func testBranchesThatDifferOnlyInTypeGetTheirOwnWorktrees() throws {
        var paths: [String] = []
        for type in ["feat", "fix", "chore"] {
            var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
            d.setTitle("Login"); d.setFullBranch("\(type)/login")
            paths.append(try TaskCreator.create(draft: d, project: project, git: .hermetic()).task.worktreePath)
        }
        #expect(paths == ["login", "login-2", "login-3"].map { repo + "/.worktrees/" + $0 })
    }

    /// A checkout deleted outside AiTerm leaves git's record of it, locked as a task's: git refuses a
    /// new worktree at that path until the record is cleared, so the folder counts as taken.
    @Test func aFolderGitStillListsIsTakenAfterItWasDeletedOutsideAiTerm() throws {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Login"); d.setFullBranch("feat/login")
        let first = try TaskCreator.create(draft: d, project: project, git: git).task
        try FileManager.default.removeItem(atPath: first.worktreePath)
        d.setFullBranch("fix/login")
        let second = try TaskCreator.create(draft: d, project: project, git: git).task
        #expect(second.worktreePath == repo + "/.worktrees/login-2")
        #expect(try Repository(repo, git: git).registeredWorktreeFolders() == ["login", "login-2"])
        #expect(BranchNaming.unused("login", in: repo, registered: try Repository(repo, git: git).registeredWorktreeFolders()) == "login-3")
    }

    /// The rule create and the sheet's preview share.
    @Test func anUnusedSlugSkipsEveryDirectoryAlreadyThere() throws {
        #expect(BranchNaming.unused("login", in: repo) == "login")
        for taken in ["login", "login-2"] {
            try FileManager.default.createDirectory(atPath: repo + "/.worktrees/" + taken, withIntermediateDirectories: true)
        }
        #expect(BranchNaming.unused("login", in: repo) == "login-3")
    }

    @Test func anUnusedSlugSkipsAFolderAnArchivedRowWillComeBackTo() throws {
        let repo = try GitFixture.makeRepo(prefix: "slug-")
        defer { try? FileManager.default.removeItem(atPath: repo) }
        #expect(BranchNaming.unused("login", in: repo, reserved: ["login"]) == "login-2")
        #expect(BranchNaming.unused("login", in: repo, reserved: ["login", "login-2"]) == "login-3")
    }

    // -- reviews ---------------------------------------------------------------------

    private static let mergeRequest = MergeRequest(iid: 4, title: "Add gift card", sourceBranch: "feat/mr-branch",
                                                   targetBranch: "develop", author: "sam", state: "opened", draft: false,
                                                   url: "https://gitlab/x/-/merge_requests/4")

    /// `kind: .review` is stamped in exactly one place in the whole app, and every guarantee about
    /// never deleting a merge request's branch turns on it — `TaskWorkflow.remove`'s chokepoint,
    /// the missing delete-branch checkbox, the import. Delete that argument and nothing else fails.
    @Test func testCreateReviewStampsTheKindAndCarriesTheMergeRequest() throws {
        try git.run(["branch", "feat/mr-branch"], in: repo)
        var d = ReviewDraft.initial(project: project, state: .empty, home: bareHome, defaults: defaults)
        d.apply(mr: Self.mergeRequest)
        d.promptText = "/code-review"
        let task = try TaskCreator.createReview(draft: d, project: project, git: .hermetic()).task

        #expect(task.kind == .review, "a review must be recognisable as one; nothing else distinguishes it")
        #expect(task.worktreePath == repo + "/.worktrees/review-mr-branch")
        #expect(task.branch == "feat/mr-branch")
        #expect(task.title == "Add gift card")
        #expect(task.mr == MergeRequestRef(iid: 4, title: "Add gift card", url: "https://gitlab/x/-/merge_requests/4"))
        #expect(task.jira == nil, "no ticket was picked")
        #expect(task.baseBranch == "develop", "the merge request's target branch is what it lands on")
        #expect(task.firstPrompt == "/code-review")
        #expect(task.windowId == nil)
        #expect(FileManager.default.fileExists(atPath: task.worktreePath + "/.git"))
    }

    /// A review without a merge request is still a review: its branch is just as much someone
    /// else's, and `kind` — never `mr` — is what says so.
    @Test func testReviewsOfBranchesThatDifferOnlyInTypeGetTheirOwnWorktrees() throws {
        var paths: [String] = []
        for branch in ["feat/card", "fix/card"] {
            try git.run(["branch", branch], in: repo)
            var d = ReviewDraft.initial(project: project, state: .empty, home: bareHome, defaults: defaults)
            d.setTitle("Card"); d.setBranch(branch)
            paths.append(try TaskCreator.createReview(draft: d, project: project, git: .hermetic()).task.worktreePath)
        }
        #expect(paths == ["review-card", "review-card-2"].map { repo + "/.worktrees/" + $0 })
    }

    @Test func testCreateReviewWithoutAMergeRequestIsStillAReview() throws {
        try git.run(["branch", "feat/teammate-work"], in: repo)
        var d = ReviewDraft.initial(project: project, state: .empty, home: bareHome, defaults: defaults)
        d.setTitle("Look at Sam's branch")
        d.setBranch("feat/teammate-work")
        let task = try TaskCreator.createReview(draft: d, project: project, git: .hermetic()).task
        #expect(task.kind == .review)
        #expect(task.mr == nil)
        #expect(task.baseBranch == "", "no merge request means nothing to land on")
        #expect(task.firstPrompt == nil)
    }

    @Test func testCreateReviewRejectsAnEmptyOrInvalidBranchBeforeTouchingGit() throws {
        var d = ReviewDraft.initial(project: project, state: .empty, home: bareHome, defaults: defaults)
        d.setTitle("Review")
        let blank = #expect(throws: (any Error).self) { try TaskCreator.createReview(draft: d, project: project, git: .hermetic()) }
        #expect(blank as? TaskCreator.Failure == .invalidBranch(""))
        d.setBranch("bad..name")
        let bad = #expect(throws: (any Error).self) { try TaskCreator.createReview(draft: d, project: project, git: .hermetic()) }
        #expect(bad as? TaskCreator.Failure == .invalidBranch("bad..name"))
        d.setTitle("   ")
        #expect((#expect(throws: (any Error).self) { try TaskCreator.createReview(draft: d, project: project, git: .hermetic()) })
                as? TaskCreator.Failure == .emptyTitle)
    }

    @Test func testInvalidBranchIsRejectedBeforeTouchingGit() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("x"); d.setFullBranch("feat/bad..name")
        let e = #expect(throws: (any Error).self) { try TaskCreator.create(draft: d, project: project, git: .hermetic()) }
        #expect(e as? TaskCreator.Failure == .invalidBranch("feat/bad..name"))
    }

    // -- a task on an existing branch -----------------------------------------------

    /// Existing checks the branch out as it is, in a worktree named and locked as a task's: no new
    /// branch, and the base the person picked.
    @Test func aTaskOnAnExistingBranchChecksItOutInATaskWorktree() throws {
        try git.run(["checkout", "-q", "-b", "fix/session-timeout"], in: repo)
        try git.run(["commit", "-q", "--allow-empty", "-m", "earlier work"], in: repo)
        let tip = try head(repo)
        try git.run(["checkout", "-q", "-"], in: repo)
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Session timeout")
        d.branchSource = .existing; d.existingBranch = "fix/session-timeout"
        let task = try TaskCreator.create(draft: d, project: project, git: .hermetic()).task
        #expect(task.kind == .task)
        #expect(task.branch == "fix/session-timeout")
        #expect(task.worktreePath == repo + "/.worktrees/session-timeout")
        #expect(task.baseBranch == d.baseBranch)
        #expect(try head(task.worktreePath) == tip)
        let listing = try Repository(repo, git: git).worktrees()
        #expect(listing.first { $0.branch == "fix/session-timeout" }?.lockReason == Worktree.taskLockReason)
        let branches = try git.run(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repo)
        #expect(!branches.contains("feat/session-timeout"), "no new branch is made from the name")
    }

    /// Switching to Existing and back loses neither branch: the automatic new name keeps following
    /// the title, and the slug follows the mode.
    @Test func switchingTheBranchSourceKeepsBothBranches() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Login retry")
        d.branchSource = .existing; d.existingBranch = "fix/session-timeout"
        #expect(d.workingBranch == "fix/session-timeout")
        #expect(d.worktreeSlug == "session-timeout")
        d.setTitle("Login retries")
        d.branchSource = .new
        #expect(d.workingBranch == "feat/login-retries")
        #expect(d.worktreeSlug == "login-retries")
    }

    /// In Existing, a ticket names the task and never picks the branch.
    @Test func aTicketFillsOnlyTheNameOfATaskOnAnExistingBranch() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.branchSource = .existing; d.existingBranch = "fix/session-timeout"
        d.apply(ticket: JiraTicket(key: "WEB-2", summary: "Timeout", description: nil, issueType: "Bug", status: nil, url: "https://x/browse/WEB-2"))
        #expect(d.title == "Timeout")
        #expect(d.workingBranch == "fix/session-timeout")
    }

    @Test func anEmptyOrInvalidExistingBranchIsRejectedBeforeTouchingGit() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("x"); d.branchSource = .existing
        let blank = #expect(throws: (any Error).self) { try TaskCreator.create(draft: d, project: project, git: .hermetic()) }
        #expect(blank as? TaskCreator.Failure == .invalidBranch(""))
        d.existingBranch = "feat/bad..name"
        let bad = #expect(throws: (any Error).self) { try TaskCreator.create(draft: d, project: project, git: .hermetic()) }
        #expect(bad as? TaskCreator.Failure == .invalidBranch("feat/bad..name"))
    }

    /// An existing branch only merges into its base, so nothing in git would catch a mistyped one:
    /// create does, before any worktree is made.
    @Test func anExistingBranchWithABaseThatIsNowhereIsRefused() throws {
        try git.run(["branch", "fix/topic"], in: repo)
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Topic"); d.branchSource = .existing; d.existingBranch = "fix/topic"; d.baseBranch = "mian"
        #expect(throws: WorktreeError.branchMissing("mian")) {
            try TaskCreator.create(draft: d, project: project, git: .hermetic())
        }
        #expect(!FileManager.default.fileExists(atPath: repo + "/.worktrees/topic"))
    }

    /// A base only origin has, published since the last fetch, is fetched rather than refused.
    @Test func anExistingBranchsBaseOnlyOriginHasIsFetched() throws {
        let remote = (repo as NSString).deletingLastPathComponent + "/origin-\(UUID().uuidString).git"
        try git.run(["clone", "-q", "--bare", repo, remote], in: (repo as NSString).deletingLastPathComponent)
        try git.run(["remote", "add", "origin", remote], in: repo)
        try git.run(["--git-dir", remote, "branch", "release/1", "HEAD"], in: remote)
        try git.run(["branch", "fix/topic"], in: repo)
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Topic"); d.branchSource = .existing; d.existingBranch = "fix/topic"; d.baseBranch = "release/1"
        let task = try TaskCreator.create(draft: d, project: project, git: .hermetic()).task
        #expect(task.baseBranch == "release/1")
        #expect(try Repository(repo, git: git).commit("refs/remotes/origin/release/1") != nil)
    }

    /// A branch neither here nor on origin is named as missing, not as a review's push problem.
    @Test func anExistingBranchThatIsNowhereIsRefused() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("x"); d.branchSource = .existing; d.existingBranch = "feat/nowhere"
        #expect(throws: WorktreeError.branchMissing("feat/nowhere")) {
            try TaskCreator.create(draft: d, project: project, git: .hermetic())
        }
        #expect(!FileManager.default.fileExists(atPath: repo + "/.worktrees/nowhere"))
    }

    @Test func testAnEmptyModelIsRejectedBeforeTouchingGit() {
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("No model")
        d.setModel("", catalog: [])
        let e = #expect(throws: (any Error).self) { try TaskCreator.create(draft: d, project: project, git: .hermetic()) }
        #expect(e as? TaskCreator.Failure == .emptyModel)
        #expect(!FileManager.default.fileExists(atPath: repo + "/.worktrees/no-model"))
    }

    // -- .worktreeinclude ------------------------------------------------------------

    /// `.env` ignored and listed in `.worktreeinclude`, both committed, and in the checkout.
    private func includeDotEnv() throws {
        try ".env\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
        try ".env\n".write(toFile: repo + "/.worktreeinclude", atomically: true, encoding: .utf8)
        try git.run(["add", ".gitignore", ".worktreeinclude"], in: repo)
        try git.run(["commit", "-q", "-m", "include .env"], in: repo)
        try "SECRET=1\n".write(toFile: repo + "/.env", atomically: true, encoding: .utf8)
    }

    /// Copied right after `git worktree add`, so the agent the window starts finds it there.
    @Test func aNewTaskStartsWithWhatItsWorktreeIncludeSelects() throws {
        try includeDotEnv()
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("With env")
        #expect(d.copiesWorktreeInclude, "ticked unless the person unticks it")
        let made = try TaskCreator.create(draft: d, project: project, git: .hermetic())
        #expect(made.worktreeInclude == .complete)
        #expect(try String(contentsOfFile: made.task.worktreePath + "/.env", encoding: .utf8) == "SECRET=1\n")
    }

    @Test func anUntickedDraftCopiesNothing() throws {
        try includeDotEnv()
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Without env")
        d.copiesWorktreeInclude = false
        let made = try TaskCreator.create(draft: d, project: project, git: .hermetic())
        #expect(made.worktreeInclude == .complete)
        #expect(!FileManager.default.fileExists(atPath: made.task.worktreePath + "/.env"))
    }

    @Test func aNewReviewStartsWithThemToo() throws {
        try includeDotEnv()
        try git.run(["branch", "feat/mr-branch"], in: repo)
        var d = ReviewDraft.initial(project: project, state: .empty, home: bareHome, defaults: defaults)
        d.apply(mr: Self.mergeRequest)
        #expect(d.copiesWorktreeInclude)
        let made = try TaskCreator.createReview(draft: d, project: project, git: .hermetic())
        #expect(made.worktreeInclude == .complete)
        #expect(try String(contentsOfFile: made.task.worktreePath + "/.env", encoding: .utf8) == "SECRET=1\n")
    }

    /// The checkout exists by the time a file fails to copy: the task is made all the same, and
    /// the file is named for the app to say.
    @Test func aFileThatCannotBeCopiedNeverFailsTheCreate() throws {
        try includeDotEnv()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: repo + "/.env")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: repo + "/.env") }
        var d = TaskDraft.initial(project: project, state: .empty, git: git, home: bareHome, defaults: defaults)
        d.setTitle("Unreadable env")
        let made = try TaskCreator.create(draft: d, project: project, git: .hermetic())
        #expect(made.worktreeInclude == .notCopied([".env"]))
        #expect(FileManager.default.fileExists(atPath: made.task.worktreePath + "/.git"))
    }
}
