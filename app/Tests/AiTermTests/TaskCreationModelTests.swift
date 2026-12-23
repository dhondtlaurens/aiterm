import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

@MainActor
struct TaskCreationModelTests {
    @Test func lateSearchCannotReplaceNewerResultsOrAPickedTicket() async throws {
        var pending: [String: CheckedContinuation<[JiraTicket], Error>] = [:]
        let model = fixture(search: { text in try await withCheckedThrowingContinuation { pending[text] = $0 } })
        let first = Task { await model.search(text: "old") }
        await eventually { pending["old"] != nil }
        let second = Task { await model.search(text: "new") }
        await eventually { pending["new"] != nil }
        let ticket = JiraTicket(key: "MOB-1", summary: "Newest", description: "", issueType: nil, status: nil, url: "https://example.com")
        try #require(pending["new"]).resume(returning: [ticket])
        await second.value
        try #require(pending["old"]).resume(returning: [])
        await first.value
        #expect(model.results == [ticket])
        let third = Task { await model.search(text: "abandoned") }
        await eventually { pending["abandoned"] != nil }
        model.cancelSearch()
        model.draft.apply(ticket: ticket)
        try #require(pending["abandoned"]).resume(throwing: JiraError.unauthorized)
        await third.value
        #expect(model.draft.ticket == ticket)
        #expect(model.searchError == nil)
    }

    /// A draft left and brought back keeps its half-typed query and what was found for it: the form's opening search
    /// runs once, not again from empty each time its view reappears.
    @Test func aFormBroughtBackKeepsItsSearch() async throws {
        var searched: [String] = []
        let model = fixture(search: { text in
            searched.append(text)
            return [JiraTicket(key: "MOB-\(searched.count)", summary: text, description: "", issueType: nil, status: nil, url: "https://example.com")]
        })
        await model.openingSearch()
        model.query = "half"
        await model.search(text: "half")
        let found = model.results

        await model.openingSearch()   // the form shown again
        #expect(searched == ["", "half"])
        #expect(model.query == "half" && model.results == found)
    }

    /// The first search cut short by leaving the form runs again when it comes back.
    @Test func anOpeningSearchCutShortRunsAgain() async throws {
        var searched = 0
        let model = fixture(search: { _ in searched += 1; return [] })
        let cut = Task { await model.openingSearch() }
        cut.cancel()
        await cut.value
        await model.openingSearch()
        await model.openingSearch()
        #expect(searched == 1, "once when it comes back, then never again")
    }

    /// A search typed while the first was cut short is not overwritten by the first one running again.
    @Test func aSearchTypedWhileTheOpeningOneWasCutShortStays() async throws {
        var searched: [String] = []
        let model = fixture(search: { text in searched.append(text); return [] })
        let cut = Task { await model.openingSearch() }
        cut.cancel()
        await cut.value
        model.query = "half"
        await model.openingSearch()
        #expect(searched.allSatisfy { !$0.isEmpty }, "no empty search after the typed one")
        #expect(model.query == "half")
    }

    /// Text in the picker's search is something typed: discarding the form asks first.
    @Test func aTypedSearchMakesTheFormEdited() {
        let model = fixture()
        #expect(!model.isEdited)
        model.query = "PAY-1"
        #expect(model.isEdited)
    }

    @Test func duplicateSubmissionIsBlockedAndFailureKeepsDraft() async throws {
        var calls = 0
        var completion: CheckedContinuation<Void, Error>?
        let model = fixture(create: { _ in
            calls += 1
            try await withCheckedThrowingContinuation { completion = $0 }
        })
        await model.loadAgentCatalogue()
        let first = Task { await model.create() }
        await eventually { calls == 1 }
        #expect(model.creating)
        #expect(await model.create() == false)
        #expect(calls == 1)
        try #require(completion).resume(throwing: GitError(args: ["worktree", "add"], code: 1, stderr: "branch already exists"))
        #expect(await first.value == false)
        #expect(!model.creating)
        #expect(model.draft.title == "Keep this draft")
        #expect(model.error?.reason == "Branch already exists.")
    }

    @Test func staleDefaultCannotCreateUntilCurrentModelIsSelected() async {
        let defaults = ScratchDefaults.make()
        ModelSettings.save(ModelPreference(model: "openai/model-x", reasoning: "high"), for: .pi, defaults: defaults)
        let current = AgentModel(id: "anthropic/model-x", label: "anthropic / model-x", detail: nil,
                                 efforts: [], defaultEffort: nil)
        var created = 0
        let model = fixture(agent: .pi, model: "openai/model-x", catalogue: { _ in [current] },
                            defaults: defaults, create: { _ in created += 1 })

        await model.loadAgentCatalogue()
        #expect(model.draft.model.isEmpty)
        #expect(!model.selectedModelIsCurrent)
        #expect(await model.create() == false)
        #expect(created == 0)
        model.draft.setModel(current.id, catalog: model.models)
        #expect(model.selectedModelIsCurrent)
        #expect(await model.create())
        #expect(created == 1)
    }

    /// The segmented agent picker sets its binding even when the tapped segment is already
    /// selected; that click must not wipe the loaded catalogue, because the `.task(id: agent)`
    /// reload never re-fires for the same agent.
    @Test func reselectingTheCurrentAgentKeepsTheLoadedCatalogue() async {
        let defaults = ScratchDefaults.make()
        let current = AgentModel(id: "anthropic/model-x", label: "anthropic / model-x", detail: nil,
                                 efforts: [], defaultEffort: nil)
        let model = fixture(agent: .pi, model: "anthropic/model-x", catalogue: { _ in [current] },
                            defaults: defaults)
        await model.loadAgentCatalogue()
        #expect(model.selectedModelIsCurrent)
        model.selectAgent(.pi)
        #expect(model.catalogueLoaded)
        #expect(model.models == [current])
        #expect(model.selectedModelIsCurrent)
    }

    @Test func agentStepCannotContinueWithoutASelectableCurrentModel() async {
        let model = fixture(agent: .pi, model: "", catalogue: { _ in [] })
        await model.loadAgentCatalogue()
        #expect(!NewTaskSheet.canAdvance(step: TaskCreation.agentStep, model: model))
        #expect(!NewTaskSheet.canAdvance(step: TaskCreation.lastStep, model: model))
    }

    /// A title of spaces is no name: create refuses it, so the form must not carry it past the Task
    /// step, which asks for it. The rule is the one New Review and `TaskCreator` apply.
    @Test func aBlankTitleCannotLeaveTheTaskStep() async {
        let model = fixture()
        await model.loadAgentCatalogue()
        model.draft.setTitle("Fix the login form")
        #expect(NewTaskSheet.canAdvance(step: 1, model: model))
        model.draft.setTitle("   ")
        for step in 1...TaskCreation.lastStep { #expect(!NewTaskSheet.canAdvance(step: step, model: model)) }
    }

    /// No agent CLI at all — a fresh Mac. Step 1 still continues; the agent step does not, even
    /// with the catalogue of the agent the draft remembers.
    @Test func agentStepCannotContinueWithNoAgentInstalled() async {
        let model = fixture(available: [])
        await model.loadAgentCatalogue()
        model.draft.setTitle("Fix the login form")
        #expect(model.selectedModelIsCurrent)
        #expect(NewTaskSheet.canAdvance(step: 1, model: model))
        #expect(!NewTaskSheet.canAdvance(step: TaskCreation.agentStep, model: model))
        #expect(!NewTaskSheet.canAdvance(step: TaskCreation.lastStep, model: model))
    }

    /// A keystroke in the prompt redraws the prompt step and the command preview, which draw it,
    /// and not the form around them: its other steps' fields, the destination, the footer.
    @Test func aPromptKeystrokeRedrawsOnlyWhatDrawsThePrompt() async {
        let model = fixture()
        await model.loadAgentCatalogue()
        model.draft.setTitle("Fix the login form")
        let sheet = NewTaskSheet(model: model).seeded(step: TaskCreation.promptStep)
        // The task's own body, and the shared frame's it hands its step to, under the form's loads.
        let wholeSheet = { _ = sheet.body; Self.drawFrame(of: sheet.body) }
        #expect(!invalidates(wholeSheet, by: { model.promptText = "g" }))
        #expect(!invalidates(wholeSheet, by: { model.draft.promptText = "go" }), "nor through the draft")
        #expect(model.draft.promptText == "go")

        #expect(invalidates({ _ = PromptField(text: Bindable(model).promptText, agent: .claude, completions: model.completions).body },
                            by: { model.draft.promptText = "" }))
        // The rest of the draft still redraws the form that shows it.
        #expect(invalidates(wholeSheet, by: { model.draft.setTitle("Fix the signup form") }))
    }

    /// A form shown again — a draft brought back to the pane window — loads its agent's catalogue again, and keeps the
    /// model picked from it even when the saved default is one the catalogue no longer offers.
    @Test func aFormShownAgainKeepsItsPickBesideAMissingDefault() async {
        let models = [AgentModel(id: "sonnet", label: "Sonnet", detail: nil, efforts: ["high"], defaultEffort: "high"),
                      AgentModel(id: "opus", label: "Opus", detail: nil, efforts: ["high"], defaultEffort: "high")]
        let defaults = ScratchDefaults.make()
        ModelSettings.save(ModelPreference(model: "retired", reasoning: nil), for: .claude, defaults: defaults)
        let model = fixture(model: "retired", catalogue: { _ in models }, defaults: defaults)
        await model.loadAgentCatalogue()
        #expect(model.draft.model.isEmpty && model.unavailableModel == "retired")
        model.draft.model = "opus"
        await model.loadAgentCatalogue()   // the form shown again
        #expect(model.draft.model == "opus")
    }

    /// The form's first load reuses the catalogue its draft was just built from: reading it again
    /// was a second catalogue build, and for PI a second launch of its CLI.
    @Test func theFirstLoadUsesTheCatalogueTheDraftWasBuiltFrom() async {
        let handed = [AgentModel(id: "sonnet", label: "Sonnet", detail: nil, efforts: ["high"], defaultEffort: "high")]
        let reads = ReadCounter()
        let defaults = ScratchDefaults.make()
        let model = fixture(catalogue: { _ in reads.increment(); return handed }, initialCatalogue: handed, defaults: defaults)
        await model.loadAgentCatalogue()
        #expect(reads.value == 0)
        #expect(model.models == handed)
        #expect(model.selectedModelIsCurrent)

        model.selectAgent(.codex)
        await model.loadAgentCatalogue()
        model.selectAgent(.claude)
        await model.loadAgentCatalogue()
        #expect(reads.value == 2, "only the first load of the draft's own agent is handed its catalogue")
    }

    /// The Jira connection is read once, when the form is prepared, and every query uses it.
    @Test func withoutAJiraConnectionASearchSaysSo() async {
        let project = Project.make(name: "Repo", path: "/tmp/repo", addedAt: Date())
        let search = TaskCreationModel.ticketSearcher(for: project, jira: nil)
        await #expect { try await search("login") } throws: {
            $0.localizedDescription == "Connect Jira in Settings › Integrations, or continue without a ticket."
        }
    }

    /// GitLab issues join the field when the list has shown one; Jira not connected names them alone.
    @Test func theTicketFieldNamesGitLabIssuesOnceThereAreSome() {
        #expect(TaskCreationModel.ticketPlaceholder(jiraProjects: ["FE"], jiraConnected: true, gitLabIssues: false) == "Search FE by key or title")
        #expect(TaskCreationModel.ticketPlaceholder(jiraProjects: ["FE"], jiraConnected: true, gitLabIssues: true)
                == "Search FE and GitLab issues by key, #number or title")
        #expect(TaskCreationModel.ticketPlaceholder(jiraProjects: [], jiraConnected: true, gitLabIssues: true)
                == "Search Jira and GitLab issues by key, #number or title")
        #expect(TaskCreationModel.ticketPlaceholder(jiraProjects: [], jiraConnected: false, gitLabIssues: true)
                == "Search GitLab issues by #number or title")
    }

    /// A project's GitLab issues are searched only when its remote is on the connected GitLab host.
    @Test func gitLabIssuesNeedTheRemoteOnTheConnectedHost() {
        let gitLab = GitLabConfig(hostURL: URL(string: "https://git.pauwelsconsulting.net")!, token: "t")
        let here = ProviderDetector.detect(remoteUrl: "git@git.pauwelsconsulting.net:ai/agentflow.git", repoPath: "/tmp/none")
        let github = ProviderDetector.detect(remoteUrl: "git@github.com:dhondtlaurens/aiterm.git", repoPath: "/tmp/none")
        #expect(TaskCreationModel.gitLabIssueSource(gitLab: gitLab, remote: here) != nil)
        #expect(TaskCreationModel.gitLabIssueSource(gitLab: nil, remote: here) == nil)
        #expect(TaskCreationModel.gitLabIssueSource(gitLab: gitLab, remote: github) == nil)
    }

    /// The ticket field says what it searches: every linked Jira project, or every project there is.
    @Test func theTicketFieldNamesTheLinkedJiraProjectsItSearches() {
        let site = URL(string: "https://example.atlassian.net")!
        let linked = [JiraProjectRef(id: "1", key: "SHOP", name: "Storefront", siteURL: site),
                      JiraProjectRef(id: "2", key: "PAY", name: "Payments", siteURL: site)]
        func placeholder(_ jiraProjects: [JiraProjectRef]) -> String {
            let project = Project.make(name: "Repo", path: "/tmp/repo", addedAt: Date(), jiraProjects: jiraProjects)
            return TaskCreationModel(project: project,
                                     draft: TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil),
                                     context: .scratch(), searchIssues: { _ in [] }, createTask: { _ in }).ticketPlaceholder
        }
        #expect(placeholder(linked) == "Search SHOP and PAY by key or title")
        #expect(placeholder([linked[1]]) == "Search PAY by key or title")
        #expect(placeholder([]) == "Search by key or title")
    }

    /// The form names the directory create will make: past one that is already there, the
    /// same `-2` create picks — so the preview and the checkout cannot disagree.
    @Test func thePreviewedWorktreeIsTheOneCreateWillMake() throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: repo) }
        try FileManager.default.createDirectory(atPath: repo + "/.worktrees/login", withIntermediateDirectories: true)
        let project = Project.make(name: "Repo", path: repo, addedAt: Date())
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil)
        draft.setFullBranch("fix/login")
        let model = TaskCreationModel(project: project, draft: draft, context: .scratch(), searchIssues: { _ in [] }, createTask: { _ in })
        #expect(model.worktreeSlug == "login-2")
        #expect(model.worktreeSlug == BranchNaming.unused(draft.worktreeSlug, in: repo))
        model.draft.setFullBranch("fix/logout")
        #expect(model.worktreeSlug == "logout")

        let review = ReviewCreationModel(project: project, draft: ReviewDraft(mr: nil, agent: .claude, model: "sonnet", reasoning: nil),
                                         context: .scratch(), searchMergeRequests: { _ in [] }, createReview: { _ in }, recover: { _ in })
        try FileManager.default.createDirectory(atPath: repo + "/.worktrees/review-card", withIntermediateDirectories: true)
        review.draft.setBranch("feat/card")
        #expect(review.worktreeSlug == "review-card-2")
    }

    @Test func theBaseFieldsListFollowsWhatIsTyped() {
        let model = fixture()
        model.branches = ["main", "release/current", "feature/header"]
        model.branchQuery = "REL"
        #expect(model.branchMatches == ["release/current"])
        model.branches = ["main", "release/next"]
        #expect(model.branchMatches == ["release/next"])
        model.branchQuery = " "
        #expect(model.branchMatches == model.branches)
    }

    @Test func anEmptyBaseDisablesContinue() {
        let model = fixture()
        #expect(NewTaskSheet.canAdvance(step: 1, model: model))
        model.draft.baseBranch = "   "
        #expect(!NewTaskSheet.canAdvance(step: 1, model: model))
        model.draft.baseBranch = "not-listed"
        #expect(NewTaskSheet.canAdvance(step: 1, model: model))
    }

    // -- an existing branch -----------------------------------------------------------

    /// A branch a task has checked out opens in that task: the label, the destination and Continue
    /// follow it, and a new branch never has an owner.
    @Test func anExistingBranchATaskHasOpensInThatTask() {
        let project = Project.make(name: "Repo", path: "/tmp/repo", addedAt: Date())
        let owner = TaskItem.make(project: project.id, title: "Session timeout", branch: "fix/session-timeout", worktreePath: "/tmp/repo/.worktrees/session-timeout")
        let draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil)
        let model = TaskCreationModel(project: project, draft: draft, context: .scratch(), searchIssues: { _ in [] },
                                      owningTask: { branch, _ in branch == owner.branch ? owner : nil }, createTask: { _ in })
        #expect(model.owningTask == nil && model.createLabel == "Create Task")
        model.draft.branchSource = .existing
        model.draft.existingBranch = "fix/session-timeout"
        #expect(model.owningTask?.id == owner.id)
        #expect(model.createLabel == "Open in Task")
        #expect(model.destination == .existing(owner, branch: "fix/session-timeout"))
        #expect(NewTaskSheet.canAdvance(step: 1, model: model), "the task's own name stands in for an empty one")
        model.draft.baseBranch = ""
        #expect(NewTaskSheet.canAdvance(step: 1, model: model), "and its own base for an empty one")
        model.draft.baseBranch = "main"
        model.draft.existingBranch = "fix/other"
        #expect(model.owningTask == nil && model.createLabel == "Create Task")
        #expect(model.destination == .worktree(project: project, slug: "other", branch: "fix/other"))
        #expect(!NewTaskSheet.canAdvance(step: 1, model: model), "a new row needs a name")
        model.draft.existingBranch = "fix/session-timeout"
        model.draft.branchSource = .new
        #expect(model.owningTask == nil, "a new branch is never a task's")
    }

    @Test func anEmptyExistingBranchDisablesContinue() {
        let model = fixture()
        model.draft.branchSource = .existing
        #expect(!NewTaskSheet.canAdvance(step: 1, model: model))
        model.draft.existingBranch = "fix/topic"
        #expect(NewTaskSheet.canAdvance(step: 1, model: model))
    }

    /// A recovery's help says what it does and that the create runs again, in either form.
    @Test func aRecoverysHelpNamesNoOneSheet() {
        #expect(CreationFailure.Recovery.switchProjectFolder(off: "fix/x", to: "main", folder: "atlas").help == "Switches the project’s folder, atlas, to main, then tries again.")
        #expect(CreationFailure.Recovery.switchProjectFolder(off: "fix/x", to: "main", folder: "atlas").title == "Switch atlas to main")
        #expect(CreationFailure.Recovery.switchProjectFolder(off: "fix/x", to: "main", folder: "customer-preferences-service").title
            == "Switch customer-…-service to main", "one line with Cancel, Back and the primary in the narrowest pane")
        #expect(CreationFailure.Recovery.rebase("fix/x").help == "Rebases your fix/x onto origin’s, then tries again.")
    }

    private func fixture(search: @escaping @MainActor (String) async throws -> [JiraTicket] = { _ in [] },
                         agent: AgentKind = .claude, model: String = "sonnet",
                         available: Set<AgentKind> = Set(AgentKind.allCases),
                         catalogue: @escaping @Sendable (AgentKind) -> [AgentModel] = ScratchHome.catalogue,
                         initialCatalogue: [AgentModel]? = nil,
                         defaults: UserDefaults = ScratchDefaults.make(),
                         create: @escaping @MainActor (TaskDraft) async throws -> Void = { _ in }) -> TaskCreationModel {
        let project = Project.make(name: "Repo", path: "/tmp/repo", addedAt: Date())
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: agent, model: model, reasoning: nil)
        draft.setTitle("Keep this draft")
        return TaskCreationModel(project: project, draft: draft,
                                 context: .scratch(availableAgents: { available }, catalogue: catalogue, initialCatalogue: initialCatalogue, defaults: defaults),
                                 searchIssues: search, createTask: create)
    }
}

private final class ReadCounter: Sendable {
    private let count = Mutex(0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

extension TaskCreationModelTests {
    /// The body of the `SteppedPane` a form's body wraps in its loads, however many modifiers deep.
    @MainActor static func drawFrame(of body: some View) {
        func draw<Frame: View>(_ frame: Frame) { _ = frame.body }
        func isModified(_ value: Any) -> Bool { String(describing: type(of: value)).hasPrefix("ModifiedContent<") }
        var node: Any = body
        while isModified(node), let inner = Mirror(reflecting: node).descendant("content") { node = inner }
        if !isModified(node), let frame = node as? any View { draw(frame) }
        else { Issue.record("no frame under the sheet's loads") }
    }
}
