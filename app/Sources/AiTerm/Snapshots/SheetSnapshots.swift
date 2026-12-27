import SwiftUI
import AiTermUI
import AiTermCore

#if DEBUG
/// Every step of the New Task and New Review forms, a failed create's footer, the `NamePane`
/// flows, and Backpack Mode's form in each state. The forms need the fixture's project and tasks
/// but no controller: each is handed a model of its own, as the app hands it one.
@MainActor
enum SheetSnapshots {
    static var all: [Snapshot] {
        [
            Snapshot("step1-closed.png") { taskSheet(step: 1, draft: draft()) },
            Snapshot("step1-empty.png") { taskSheet(step: 1, draft: draft(), ticketsOpen: true) },
            Snapshot("step1-picked.png") { taskSheet(step: 1, draft: picked()) },
            // A project whose .worktreeinclude selects files: the checkbox, the step's last field.
            Snapshot("step1-worktreeinclude.png") {
                taskSheet(step: 1, draft: picked(), worktreeIncludes: [".env", "certs/dev.pem"])
            },
            // Existing: a branch no task has gets a worktree of its own; one a task has opens in it.
            Snapshot("step1-existing.png") { taskSheet(step: 1, draft: existing("feat-gift-card")) },
            Snapshot("step1-existing-owner.png") {
                let owner = Fixture().working
                return taskSheet(step: 1, draft: existing(owner.branch), owner: owner)
            },
            Snapshot("step3-existing-owner.png") {
                let owner = Fixture().working
                var draft = existing(owner.branch)
                draft.promptText = "Add the retry the review asked for."
                return taskSheet(step: TaskCreation.promptStep, draft: draft, owner: owner)
            },
            Snapshot("step2-agent.png") { taskSheet(step: TaskCreation.agentStep, draft: picked()) },
            Snapshot("step3-prompt.png") {
                var draft = picked()
                draft.promptText = "/superpowers:brainstorming\nStart with the worker's shutdown path and the queue drain."
                return taskSheet(step: TaskCreation.promptStep, draft: draft)
            },
            Snapshot("step3-completions.png") { completions() },
            Snapshot("step1-gitlab-issues.png") { taskSheet(step: 1, draft: draft(), ticketsOpen: true, results: mixedTickets) },
            Snapshot("step1-gitlab-picked.png") {
                var draft = draft()
                draft.apply(ticket: mixedTickets[0])
                return taskSheet(step: 1, draft: draft, results: mixedTickets)
            },
            Snapshot("review-step1.png") { reviewSheet(step: 1, mergeRequestsOpen: true) },
            Snapshot("review-step1-picked.png") { reviewSheet(step: 1) { $0.draft.apply(mr: mergeRequests[0]) } },
            Snapshot("review-ticket-found.png") {
                reviewSheet(step: 1) {
                    $0.draft.apply(ticket: reviewTicket)
                    $0.draft.found(mr: mergeRequests[1], from: reviewTicket.key)
                }
            },
            Snapshot("review-request-found-ticket.png") {
                reviewSheet(step: 1) {
                    $0.draft.apply(mr: mergeRequests[1])
                    $0.draft.found(ticket: reviewTicket, from: mergeRequests[1].reference)
                }
            },
            Snapshot("review-ticket-none.png") {
                reviewSheet(step: 1) {
                    $0.draft.apply(ticket: reviewTicket)
                    $0.kind.ticketLookupNote = "No open merge request for \(reviewTicket.key) in acme/storefront."
                    $0.branchQuery = reviewTicket.key
                }
            },
            Snapshot("review-step3-ticket.png") {
                reviewSheet(step: ReviewCreation.promptStep) {
                    $0.draft.apply(ticket: reviewTicket)
                    $0.draft.found(mr: mergeRequests[1], from: reviewTicket.key)
                    $0.promptText = "/code-review"
                }
            },
            Snapshot("review-step2.png") { reviewSheet(step: ReviewCreation.agentStep) { $0.draft.apply(mr: mergeRequests[0]) } },
            // The last step is reached only with a branch, which its destination line names.
            Snapshot("review-step3.png") { reviewSheet(step: ReviewCreation.lastStep) { $0.draft.apply(mr: mergeRequests[0]) } },
            // A branch that is already a task's: the form says the review opens there.
            Snapshot("review-in-task.png") {
                let working = Fixture().working
                return reviewSheet(step: ReviewCreation.lastStep, owner: working) {
                    $0.draft.setTitle(working.title)
                    $0.draft.setBranch(working.branch)
                }
            },
            // New Task as a draft in the pane window: each step in a wide, a middling and the narrowest window it is laid
            // out for, and the narrowest frame the tiling gives, where the pane scrolls sideways.
            Snapshot("pane-new-task-narrow.png", hostedOnly: true) { pane(width: 400) },
        ] + creationPanes + [
            // A review that gets a worktree of its own offers the same checkbox.
            Snapshot("review-step1-worktreeinclude.png") {
                reviewSheet(step: 1) {
                    $0.draft.apply(mr: mergeRequests[0])
                    $0.worktreeIncludes = [".env", "certs/dev.pem"]
                }
            },
            Snapshot("sheet-git-error.png") { gitError() },
            // A review's branch git refused, with the footer's fix for it.
            Snapshot("review-switch-folder.png") {
                refusedReview(WorktreeError.branchInProjectFolder("feat-gift-card", at: "/Users/sam/Sites/acme-storefront",
                                                                  switchTo: "main", hasChanges: false))
            },
            Snapshot("review-folder-changes.png") {
                refusedReview(WorktreeError.branchInProjectFolder("feat-gift-card", at: "/Users/sam/Sites/acme-storefront",
                                                                  switchTo: "main", hasChanges: true))
            },
            Snapshot("review-rebase.png") { refusedReview(WorktreeError.branchDiverged("feat-gift-card", local: 2, remote: 5)) },
            Snapshot("review-rebase-conflicted.png") { refusedReview(WorktreeError.rebaseConflicted("feat-gift-card", detail: nil)) },
        ] + archiveSheets + signalsSheets
    }

    /// Appended after the existing regression set so its images keep their render order.
    static var initialization: [Snapshot] {
        [
            Snapshot("task-unborn-base.png") {
                footer(CreationFailure(UnbornBranchError(branch: "main")),
                       createLabel: "Create Task")
            },
            Snapshot("task-initialization-identity.png") {
                identity(GitIdentityQuestion(here: .init(email: robin.email)))
            },
        ] + identityStates
    }

    private static let robin = GitIdentity(name: "Robin Example", email: "robin@example.invalid")

    /// Who the first commit is by, in every state the footer asks it. Hosted only: they are read by their fields' text.
    private static var identityStates: [Snapshot] {
        let nobody = GitIdentityReading(), docs = GitIdentityQuestion.Found(identity: robin, projects: ["lantern-docs"])
        let studio = GitIdentityQuestion.Found(identity: .init(name: robin.name, email: "robin@studio.example.invalid"), projects: ["studio-site", "studio-api"])
        let several = GitIdentityQuestion(here: nobody, found: [docs, studio])
        let commit = GitError(args: ["commit", "--only", "--allow-empty", "-m", "Initial commit"], code: 128,
                              stderr: "error: gpg failed to sign the data:\nfatal: failed to write commit object")
        let lock = GitError(args: ["config", "--local", "user.name", robin.name], code: 255, stderr: "error: could not lock config file .git/config: File exists")
        func state(_ name: String, _ view: @escaping @MainActor () -> some View) -> Snapshot {
            Snapshot("task-identity-\(name).png", hostedOnly: true, view: view)
        }
        return [
            state("suggested") {
                identity(GitIdentityQuestion(here: .init(email: robin.email), found: [.init(identity: robin, projects: ["studio-site"])]))
            },
            state("email") { identity(GitIdentityQuestion(here: .init(name: robin.name))) },
            state("both") { identity(GitIdentityQuestion(here: nobody)) },
            state("several") { identity(several) },
            state("chosen") { identity(several) { $0.choice = .found(0) } },
            state("another") { identity(several) { $0.choice = .another } },
            state("unread") { identity(GitIdentityQuestion(here: nobody, found: [docs], unread: ["lantern-api"])) },
            state("unsaved") {
                identity(several, failure: CreationFailure(RepositoryInitializationError.identityUnsaved(branch: "main", reason: GitError.sentence(of: lock), cause: lock))) {
                    $0.choice = .another; $0.name = robin.name; $0.email = robin.email
                }
            },
            state("commit-failed") {
                footer(CreationFailure(RepositoryInitializationError.commitFailed(branch: "main", cause: commit, saved: robin)), createLabel: "Create Task")
            },
            state("wide") { identity(several, width: Pane.column) { $0.choice = .another; $0.name = robin.name } },
        ]
    }

    /// The footer asking `question`, as `fill` has it answered.
    private static func identity(_ question: GitIdentityQuestion, failure: CreationFailure? = nil, width: CGFloat = Pane.leastColumn,
                                 fill: (inout IdentityEntry) -> Void = { _ in }) -> some View {
        var entry = IdentityEntry(question)
        fill(&entry)
        return footer(failure ?? CreationFailure(GitIdentityNeeded(branch: "main", question: question)), createLabel: "Create Task", identity: entry, width: width)
    }

    /// The Archive with seven rows, one matching request, no archived tasks, and no matching tasks.
    private static var archiveSheets: [Snapshot] {
        [
            Snapshot("archive.png") { list(ArchiveSheet(model: ArchiveSnapshots.model(query: ""))) },
            Snapshot("archive-search.png") { list(ArchiveSheet(model: ArchiveSnapshots.model(query: "482"))) },
            Snapshot("archive-empty.png") { list(ArchiveSheet(model: ArchiveSnapshots.model(entries: [], query: ""))) },
            // Not the proposal's "paymnet": the fuzzy tier finds "payment" in it.
            Snapshot("archive-no-match.png") { list(ArchiveSheet(model: ArchiveSnapshots.model(query: "refund"))) },

        ]
    }

    /// A list in a pane window as the forms' snapshots have it, or `width` across.
    static func list(_ list: some View, width: CGFloat? = nil) -> some View {
        list.interfaceScale(.standard).surface(.sheet).frame(width: width ?? paneSize.width, height: paneSize.height)
    }

    /// The lists in a wide and in the narrowest pane, for what each says in columns and on two lines.
    static var listWidths: [Snapshot] {
        [1536, Pane.least].flatMap { width in
            [Snapshot("pane-archive-\(Int(width)).png", hostedOnly: true) { list(ArchiveSheet(model: ArchiveSnapshots.model(query: "")), width: width) },
             Snapshot("pane-signals-\(Int(width)).png", hostedOnly: true) { list(SignalsSheet(model: signalsModel()), width: width) }]
        }
    }

    /// The Operator's signals list: a query signal, one with a failing read and a skipped item, a schedule with its
    /// next run, and one switched off; and the form with no signal.
    private static var signalsSheets: [Snapshot] {
        [
            Snapshot("signals-sheet-operator.png") { list(SignalsSheet(model: signalsModel())) },
            Snapshot("signals-sheet-empty.png") { list(SignalsSheet(model: SignalsSheetModel(section: .operator, rows: { [] }))) },
        ]
    }

    /// The projects' signals list: a review signal done on approval, and a weekly schedule you decide on. Drawn last
    /// with the project signals' forms, so no earlier image moves.
    static var projectSignalsSheets: [Snapshot] {
        [Snapshot("signals-sheet-projects.png") { list(SignalsSheet(model: projectSignalsModel())) }]
    }

    /// The projects' signals list with two sources failing, each with when AiTerm tries again, and a scheduled run skipped.
    static func signalIssuesModel() -> SignalsSheetModel {
        let at = Snapshots.clock.now, project = Fixture().project
        let agents = [AgentChoice(agent: .claude, model: "claude-opus-5-5", reasoning: "high")]
        let reviews = Signal(name: "Reviews for me", createdAt: at,
                             start: SignalTrigger(source: .gitLab, query: "reviewer:@me review-state:unreviewed draft:no"),
                             done: SignalTrigger(source: .gitLab, query: "reviewer:@me review-state:approved"),
                             work: SignalWork(prompt: "/psg:peer-review"), agents: agents, finish: SignalFinish(then: .archive), kind: .project)
        let tickets = Signal(name: "Tickets for me", createdAt: at,
                             start: SignalTrigger(source: .jira, query: "assignee = currentUser() AND status = \"To Do\""),
                             done: SignalTrigger(source: .person, query: ""), work: SignalWork(prompt: "/psg:plan"),
                             agents: agents, finish: SignalFinish(then: .keep), kind: .project)
        let weekly = Signal(name: "Weekly dependency update", createdAt: at,
                            start: SignalTrigger(source: .schedule, query: "0 9 * * 1", project: project.id),
                            done: SignalTrigger(source: .person, query: ""), work: SignalWork(prompt: "Update the dependencies."),
                            agents: agents, finish: SignalFinish(then: .keep), scheduledFrom: at, kind: .project)
        var state = AppState.empty
        state.append(project: project)
        state.signals = [reviews, tickets, weekly]
        state.signalSeen = [SignalSeen(signal: weekly.id, item: .run(SignalRunRef(signal: weekly.id, at: at - 86_400 * 2)), disposition: .skipped,
                                       at: at, reason: "The last run is still unfinished.")]
        let failing = [reviews.id: SignalReadIssues.Issue(signal: reviews.id, text: "The server answered 401 Unauthorized.", since: at - 900,
                                                          attempts: 4, raised: true, last: at - 60),
                       tickets.id: SignalReadIssues.Issue(signal: tickets.id, text: "The request timed out.", since: at, attempts: 1)]
        let rows = SignalsSheetModel.rows(state: state, section: .projects, failure: { failing[$0] }, now: at,
                                          calendar: Snapshots.clock.calendar)
        return SignalsSheetModel(section: .projects, rows: { rows })
    }

    private static func projectSignalsModel() -> SignalsSheetModel {
        let at = Snapshots.clock.now, project = Fixture().project
        let agents = [AgentChoice(agent: .claude, model: "claude-opus-5-5", reasoning: "high")]
        let reviews = Signal(name: "Reviews for me", createdAt: at,
                             start: SignalTrigger(source: .gitLab, query: "reviewer:@me review-state:unreviewed draft:no"),
                             done: SignalTrigger(source: .gitLab, query: "reviewer:@me review-state:approved"),
                             work: SignalWork(prompt: "/psg:peer-review"), agents: agents, finish: SignalFinish(then: .archive), kind: .project)
        let weekly = Signal(name: "Weekly dependency update", createdAt: at,
                            start: SignalTrigger(source: .schedule, query: "0 9 * * 1", project: project.id),
                            done: SignalTrigger(source: .person, query: ""), work: SignalWork(prompt: "Update the dependencies."),
                            agents: agents, finish: SignalFinish(then: .keep), scheduledFrom: at, kind: .project)
        var state = AppState.empty
        state.append(project: project)
        state.signals = [reviews, weekly]
        let rows = SignalsSheetModel.rows(state: state, section: .projects, failure: { _ in nil }, now: at, calendar: Snapshots.clock.calendar)
        return SignalsSheetModel(section: .projects, rows: { rows })
    }

    private static func signalsModel() -> SignalsSheetModel {
        let at = Snapshots.clock.now, project = Fixture().project
        let agents = [AgentChoice(agent: .claude, model: "claude-opus-5-5", reasoning: "high")]
        func signal(_ name: String, start: SignalTrigger, done: SignalTrigger, enabled: Bool = true) -> Signal {
            Signal(name: name, createdAt: at, enabled: enabled, start: start, done: done, work: SignalWork(prompt: "/psg:plan"),
                   agents: agents, finish: SignalFinish(then: .keep), scheduledFrom: start.source == .schedule ? at : nil)
        }
        let planned = signal("Plan labelled tickets", start: SignalTrigger(source: .jira, description: "My tickets labelled operator that nobody started yet",
                                                                          query: "labels = operator AND status = \"To Do\""),
                             done: SignalTrigger(source: .gitLab, query: "reviewer:any"))
        let reviews = signal("Review requests", start: SignalTrigger(source: .gitLab,
                                                                      description: "Merge requests where I’m a reviewer, open, with a thread waiting on me and nobody’s approval yet",
                                                                      query: "reviewer:@me state:opened"),
                             done: SignalTrigger(source: .operator, description: "When every thread is answered", query: ""))
        let weekly = signal("Weekly dependency bumps", start: SignalTrigger(source: .schedule, description: "Every Monday at 9am", query: "0 9 * * 1",
                                                                             project: project.id),
                            done: SignalTrigger(source: .gitLab, query: "state:merged"))
        let stale = signal("Stale pull requests", start: SignalTrigger(source: .gitHub, query: "is:pr is:open updated:<2026-02-01"),
                           done: SignalTrigger(source: .gitHub, query: "is:merged"), enabled: false)
        var state = AppState.empty
        state.append(project: project)
        state.signals = [planned, reviews, weekly, stale]
        state.signalSeen = [SignalSeen(signal: reviews.id, item: .ticket(site: "https://jira.example", key: "PAY-151"), disposition: .skipped,
                                       at: at, reason: "No project")]
        let rows = SignalsSheetModel.rows(state: state, section: .operator,
                                          failure: { $0 == reviews.id ? SignalReadIssues.Issue(signal: reviews.id, text: "The server answered 401 Unauthorized.",
                                                                                                since: at, attempts: 1) : nil },
                                          now: at, calendar: Snapshots.clock.calendar)
        return SignalsSheetModel(section: .operator, rows: { rows })
    }

    static let tickets = [
        JiraTicket(key: "PAY-214", summary: "Add Apple Pay to the checkout flow", description: nil, issueType: "Story", status: "In Progress", url: "u"),
        JiraTicket(key: "SHOP-1711", summary: "Migrate the storefront to a monorepo", description: nil, issueType: "Task", status: "DEV", url: "u"),
        JiraTicket(key: "SHOP-1731", summary: "Add customer reviews to the product page", description: nil, issueType: "Story", status: "DEV", url: "u"),
        JiraTicket(key: "PAY-230", summary: "Retry failed payment webhooks with backoff", description: "Retry with exponential backoff; leave permanent failures for an operator.", issueType: "Task", status: "In Progress", url: "u"),
        JiraTicket(key: "SHOP-1088", summary: "Cut product page load time in half", description: nil, issueType: "Task", status: "In Progress", url: "u"),
        JiraTicket(key: "SHOP-1640", summary: "Fix the storefront's Lighthouse accessibility score", description: nil, issueType: "Bug", status: "To Do", url: "u"),
    ]

    /// New Task's list on a project that keeps issues on GitLab too: both, by when each last changed.
    static let mixedTickets = [
        JiraTicket(key: "#55", summary: "Opt-in Entire (entire.io) integration: attach orchestrated agent sessions", description: nil,
                   issueType: "enhancement priority::medium", status: "enhancement", url: "u", source: .gitLab(project: "acme/storefront")),
        JiraTicket(key: "PAY-214", summary: "Add Apple Pay to the checkout flow", description: nil, issueType: "Story", status: "In Progress", url: "u"),
        JiraTicket(key: "#51", summary: "Scaffold AGENTS.md and its pointers on init", description: nil,
                   issueType: "enhancement", status: "enhancement", url: "u", source: .gitLab(project: "acme/storefront")),
        JiraTicket(key: "#44", summary: "Prompt injection through templated ticket bodies", description: nil,
                   issueType: "bugfix priority::high", status: "bugfix", url: "u", source: .gitLab(project: "acme/storefront")),
        JiraTicket(key: "SHOP-1088", summary: "Cut product page load time in half", description: nil, issueType: "Task", status: "In Progress", url: "u"),
    ]

    /// The ticket New Review's states start from: its merge request is `mergeRequests[1]`.
    static let reviewTicket = JiraTicket(key: "SHOP-1720", summary: "Drop the unused CDN origin", description: "Remove the unused origin after confirming traffic has moved.",
                                         issueType: "Task", status: "Review", url: "u")

    static let mergeRequests = [
        MergeRequest(iid: 4, title: "Add a gift-card field to checkout", sourceBranch: "feat-gift-card",
                     targetBranch: "main", author: "Sam Rivera", state: "opened", draft: false,
                     url: "https://git.example.net/acme/storefront/-/merge_requests/4", description: "Add a gift-card field and validate its code before applying it."),
        MergeRequest(iid: 7, title: "Draft: SHOP-1720 remove CDN origin", sourceBranch: "chore-drop-cdn-origin",
                     targetBranch: "main", author: "Alex Kim", state: "opened", draft: true,
                     url: "https://git.example.net/acme/storefront/-/merge_requests/7", description: "Remove the obsolete CDN origin from the deployment configuration."),
    ]

    /// A new task's draft on Claude Code and the first model of the bare home's catalogue. Built
    /// rather than `TaskDraft.initial`, which asks git for the base branch of whatever directory
    /// the renderer runs in.
    private static func draft() -> TaskDraft {
        let preference = TaskDraft.preference(for: .claude, state: .empty, catalog: Fixture.catalogue(.claude),
                                              defaults: Fixture.defaults)
        return TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: preference.model, reasoning: preference.reasoning)
    }

    /// The draft with a ticket picked, which names the task and its branch.
    private static func picked() -> TaskDraft {
        var draft = draft()
        draft.apply(ticket: tickets[3])
        return draft
    }

    /// New Task on `step`, its ticket search answered with `tickets`, and `worktreeIncludes` as if
    /// the project's `.worktreeinclude` had selected them.
    /// A pane as a middling window gives it; it fills whatever it is given.
    private static let paneSize = CGSize(width: 1080, height: 860)

    private static func taskSheet(step: Int, draft: TaskDraft, ticketsOpen: Bool = false,
                                  worktreeIncludes: [String] = [], results: [JiraTicket]? = nil, owner: TaskItem? = nil,
                                  size: CGSize = paneSize) -> some View {
        let model = taskModel(draft, owner: owner)
        if let results { model.results = results }
        model.worktreeIncludes = worktreeIncludes
        return NewTaskSheet(model: model).seeded(step: step, open: ticketsOpen ? .tickets : nil).frame(width: size.width, height: size.height)
    }

    /// The draft on an existing `branch`, named as a person would name it.
    private static func existing(_ branch: String) -> TaskDraft {
        var draft = draft()
        draft.setTitle("Session timeout")
        draft.branchSource = .existing; draft.existingBranch = branch
        return draft
    }

    private static func taskModel(_ draft: TaskDraft, owner: TaskItem? = nil) -> TaskCreationModel {
        let model = TaskCreationModel(project: Fixture().project, draft: draft,
                                      context: CreationContext(home: Fixture.home, catalogue: Fixture.catalogue, defaults: Fixture.defaults, git: Fixture.git),
                                      searchIssues: { _ in tickets }, owningTask: { branch, _ in branch == owner?.branch ? owner : nil },
                                      createTask: { _ in })
        model.results = tickets
        return model
    }

    /// New Task on `step`, a ticket picked, in a pane window `width` across.
    private static func pane(width: CGFloat, step: Int = 1) -> some View {
        var draft = picked()
        draft.promptText = "Start with the worker's shutdown path and the queue drain."
        let model = taskModel(draft)
        model.step = step
        return PaneView(content: .draft(PaneCoordinator.Draft(form: .newTask(model))), close: FormClose(cancel: {}, done: {}, leave: {}))
            .frame(width: width, height: 860)
    }

    /// The completion popup open on the prompt's third line, where it hangs past the field and over
    /// the hint, the checkbox and the command preview below it.
    private static func completions() -> some View {
        var draft = picked()
        draft.promptText = "Start with the worker's shutdown path.\nThen the queue drain.\n/s"
        let model = taskModel(draft)
        let skills = [
            AgentCompletion(name: "superpowers:brainstorming", kind: .skill, detail: "You MUST use this before any creative work", source: .plugin("superpowers")),
            AgentCompletion(name: "superpowers:finishing-a-development-branch", kind: .skill, detail: "Use when implementation is complete", source: .plugin("superpowers")),
            AgentCompletion(name: "pdf", kind: .skill, detail: "Use this skill whenever the user wants to do anything with PDF files", source: .user),
            AgentCompletion(name: "review", kind: .command, detail: "Review a pull request", source: .project),
            AgentCompletion(name: "simplify", kind: .skill, detail: "Review the changed code for reuse", source: .user),
            AgentCompletion(name: "loop", kind: .skill, detail: "Run a prompt on a recurring interval", source: .user),
            AgentCompletion(name: "security-review", kind: .skill, detail: "Review the pending changes", source: .user),
            AgentCompletion(name: "statusline", kind: .command, detail: "Set up the status line", source: .user),
        ]
        // The screenshot illustrates these eight rows regardless of the renderer's checkout or caret.
        let example = PromptCompletions()
        example.visible = skills
        example.line = CGRect(x: Space.snug, y: 48, width: 0, height: 16)
        example.fieldWidth = 452
        return NewTaskSheet(model: model).seeded(step: TaskCreation.promptStep).environment(example)
            .frame(width: paneSize.width, height: paneSize.height)
    }

    /// New Task's and New Review's steps, each at the three widths.
    private static var creationPanes: [Snapshot] {
        let widths = [1536, 1080, Int(Pane.least)]
        let tasks = widths.flatMap { width in
            (1...TaskCreation.lastStep).map { step in
                Snapshot("pane-new-task-\(width)-\(step).png", hostedOnly: true) { pane(width: CGFloat(width), step: step) }
            }
        }
        let reviews = widths.flatMap { width in
            (1...ReviewCreation.lastStep).map { step in
                Snapshot("pane-new-review-\(width)-\(step).png", hostedOnly: true) {
                    reviewSheet(step: step, size: CGSize(width: width, height: 860)) {
                        $0.draft.apply(mr: mergeRequests[0])
                        $0.promptText = "/code-review"
                    }
                }
            }
        }
        return tasks + reviews
    }

    /// New Review on `step`, its merge request search answered with `mergeRequests`, and `prepare`
    /// run on its model first. `owner` is the task that already has the review's branch, if any.
    private static func reviewSheet(step: Int, mergeRequestsOpen: Bool = false, owner: TaskItem? = nil, size: CGSize = paneSize,
                                    prepare: (ReviewCreationModel) -> Void = { _ in }) -> some View {
        let task = draft()
        let model = ReviewCreationModel(project: Fixture().project,
                                        draft: ReviewDraft(mr: nil, agent: .claude, model: task.model, reasoning: task.reasoning),
                                        context: CreationContext(home: Fixture.home, catalogue: Fixture.catalogue, defaults: Fixture.defaults, git: Fixture.git),
                                        owningTask: { branch, _ in branch == owner?.branch ? owner : nil },
                                        searchMergeRequests: { _ in mergeRequests }, createReview: { _ in }, recover: { _ in })
        model.results = mergeRequests
        prepare(model)
        return NewReviewSheet(model: model).seeded(step: step, open: mergeRequestsOpen ? .requests : nil)
            .frame(width: size.width, height: size.height)
    }

    /// What the footer makes of a refused `worktree add`: the `fatal:` line as a sentence
    /// (`GitError.sentence`), not the command and git's "Preparing worktree" narration that used to
    /// fill the three lines — those are the tooltip. At a path of its own, so the image is the
    /// same from any checkout.
    private static func gitError() -> some View {
        let path = "/Users/sam/Sites/acme-storefront"
        let fatal = "fatal: 'feat/pay-214-apple-pay' is already used by worktree at '\(path)/.worktrees/pay-214-apple-pay'"
        let refused = CreationFailure(GitError(args: ["worktree", "add", "\(path)/.worktrees/review-pay-214-apple-pay", "feat/pay-214-apple-pay"],
                                               code: 128, stderr: "Preparing worktree (checking out 'feat/pay-214-apple-pay')\n" + fatal))
        return footer(refused)
    }

    /// New Review's footer after git refused the review's branch for `error`.
    private static func refusedReview(_ error: WorktreeError) -> some View {
        footer(CreationFailure(error))
    }

    /// The last of three steps' footer showing `failure`, as wide as a form.
    private static func footer(_ failure: CreationFailure, createLabel: String = "Create Review", identity: IdentityEntry? = nil,
                               width: CGFloat = Pane.leastColumn) -> some View {
        StepFooter(step: 3, count: 3, createLabel: createLabel, creating: false, canAdvance: true,
                   fix: failure.recovery.map {
                       FooterFix(title: identity == nil ? $0.title : IdentityEntry.commit, help: $0.help, isReady: identity.map { $0.answer != nil } ?? true) { false }
                   },
                   closeList: { false }, cancel: {}, back: {}, advance: {}) {
            CreationNotices(error: failure)
            if let identity { IdentityFields(entry: .constant(identity)) }
        }
        .padding(.horizontal, Space.margin).frame(width: width).background(Palette.surface)
    }

    /// Backpack Mode in each of its states, on an inert controller set to draw it.
    static var backpackStates: [(name: String, model: @MainActor @Sendable () -> BackpackSheetModel)] {
        let ready = BackpackSetup(sleepRule: true, location: true, network: hotspot)
        return [
            ("", { backpack(setup: ready) }),
            ("-looking", { backpack(setup: ready, chosen: nil) }),
            ("-allow", { backpack(setup: BackpackSetup(sleepRule: false, location: false, network: hotspot)) }),
            ("-connecting", { backpack(setup: ready, started: true, phase: .keepingAwake, busy: true) }),
            ("-missing", { backpack(setup: ready, started: true, phase: .notInRange, busy: true) }),
            ("-failed", { backpack(setup: ready, started: true, phase: .failed(.joinFailed(network: hotspot))) }),
            ("-on", { backpack(setup: ready, started: true, phase: .safe, state: safe(.turnedOff)) }),
            ("-on-work", { backpack(setup: ready, started: true, phase: .safe, state: safe(.agentsStop)) }),
        ]
    }

    private static let hotspot = "Sam’s iPhone"

    private static func safe(_ until: BackpackUntil) -> BackpackState {
        .on(BackpackStatus(network: hotspot, joined: true, power: PowerReading(level: 64, onBattery: true), until: until))
    }

    /// The hotspot chosen as a scan would choose it, and Connect pressed when `started`.
    private static func backpack(setup: BackpackSetup, chosen: String? = hotspot, started: Bool = false,
                                 phase: ConnectPhase? = nil, busy: Bool = false, state: BackpackState = .off) -> BackpackSheetModel {
        let backpack = BackpackController.inert()
        backpack.network = hotspot
        backpack.preview(state: state, setup: setup, phase: phase, busy: busy)
        let model = BackpackSheetModel(backpack: backpack)
        if let chosen { model.choose(chosen); model.password = "0123456789" }
        if started { model.previewStarted() }
        return model
    }
}

/// The Archive's rows for the snapshots: the proposal's five, then a long title and a long project, at fixed dates
/// against a fixed now.
@MainActor enum ArchiveSnapshots {
    static let now = Date(timeIntervalSince1970: 1_791_800_000)

    static func model(entries: [ArchiveSearch.Entry]? = nil, query: String) -> ArchiveSheetModel {
        let shown = entries ?? rows
        let model = ArchiveSheetModel(entries: { shown }, restore: { _ in }, remove: { _ in })
        model.query = query
        model.now = { now }
        return model
    }

    static var rows: [ArchiveSearch.Entry] {
        func row(_ title: String, _ agent: AgentKind, jira: String? = nil, mr: Int? = nil, branch: String, project: String,
                 ago: TimeInterval) -> ArchiveSearch.Entry {
            let task = TaskItem(id: UUID(), projectId: UUID(), title: title, branch: branch, worktreePath: "/w", baseBranch: "main",
                                jira: jira.map { JiraRef(key: $0, summary: title, url: "") }, kind: mr == nil ? .task : .review,
                                mr: mr.map { MergeRequestRef(iid: $0, title: title, url: "") }, agent: agent, model: "m", reasoning: nil,
                                firstPrompt: nil, appendTicket: false, createdAt: now, windowId: nil)
            return .init(archived: ArchivedTask(task: task, archivedAt: now.addingTimeInterval(-ago)), projectName: project,
                         provider: .gitlab)
        }
        return [row("Login flow", .claude, jira: "SHOP-123", branch: "feat/SHOP-123-login", project: "acme-storefront", ago: 7_200),
                row("Header refactor", .claude, mr: 482, branch: "feat/header-refactor", project: "acme-storefront", ago: 86_400),
                row("Checkout payment retry", .codex, jira: "SHOP-118", branch: "fix/SHOP-118-payment-retry", project: "acme-storefront",
                    ago: 259_200),
                row("Daemon backoff", .claude, branch: "feat/daemon-backoff", project: "aiterm", ago: 777_600),
                // A title that meets the project, which stays whole while the title cuts.
                row("Show the delivery estimate on the order page and in the customer’s account history", .claude,
                    jira: "SHOP-97", branch: "feat/SHOP-97-delivery-estimate", project: "acme-storefront", ago: 864_000),
                // A project named after a long folder: cut in its middle to a third of the title line.
                row("Nightly price import", .codex, branch: "fix/price-import",
                    project: "acme-storefront-pricing-import-service-legacy", ago: 950_400),
                row("Jira project picker", .codex, jira: "AIT-41", mr: 37, branch: "feat/jira-projects", project: "aiterm", ago: 1_296_000)]
    }
}
#endif
