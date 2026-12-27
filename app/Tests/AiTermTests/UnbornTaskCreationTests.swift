import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

@MainActor
@Suite(.blocking) struct UnbornTaskCreationTests {
    @Test(arguments: ["main", "master", "team/trunk"])
    func consentInitializesAndRetriesTheRealCreationFlow(branch: String) async throws {
        let fixture = try Fixture(branch: branch)
        defer { fixture.cleanUp() }
        let model = try await fixture.model()
        model.promptText = "Keep this prompt"
        await model.loadBranches()
        #expect(model.branches == [branch])
        #expect(await model.create() == false)
        #expect(model.error?.recovery == .initializeRepository(on: branch))
        #expect(model.error?.reason.contains("no commits") == true)
        // Pressing Create again is not consent to initialize. The separate recovery is explicit.
        #expect(await model.create() == false)
        #expect(try Repository(fixture.path, git: fixture.git).commit("HEAD") == nil)
        #expect(fixture.controller.state.tasks.isEmpty)
        #expect(fixture.daemon.requests("window.createTask").isEmpty)
        #expect(model.draft.title == "First task" && model.promptText == "Keep this prompt")

        #expect(await model.recoverAndCreate())

        let task = try #require(fixture.controller.state.tasks.first)
        #expect(task.baseBranch == branch && task.branch == "feat/first-task")
        #expect(task.firstPrompt == "Keep this prompt")
        #expect(task.windowId != nil)
        #expect(fixture.daemon.requests("window.createTask").count == 1)
        let repository = Repository(fixture.path, git: fixture.git)
        #expect(try repository.commit(branch) == repository.commit(task.branch))
        #expect(try fixture.git.run(["ls-tree", "-r", branch], in: fixture.path).isEmpty)
        #expect(try fixture.git.run(["rev-list", "--count", branch], in: fixture.path) == "1")
        #expect(try fixture.controller.savedWorkspace().tasks.map(\.id) == [task.id])
    }

    /// What was approved is what is created, whatever changes the draft while its fix runs.
    @Test func aFixCreatesTheDraftItWasPressedOn() async {
        var submitted: [TaskDraft] = [], change: () -> Void = {}
        let model = TaskCreationModel(project: .make(name: "Repo", path: "/tmp/repo", addedAt: Date()),
                                      draft: TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil),
                                      context: .scratch(), searchIssues: { _ in [] },
                                      createTask: { draft in
                                          submitted.append(draft)
                                          if submitted.count == 1 { throw UnbornBranchError(branch: "main") }
                                      }, recover: { _ in change() })
        await model.loadAgentCatalogue()
        model.draft.setTitle("First task")
        change = { model.selectAgent(.codex) }
        #expect(await model.create() == false && model.error?.recovery != nil)
        #expect(await model.recoverAndCreate())
        #expect(submitted.count == 2 && submitted.last?.agent == .claude && submitted.last?.model == submitted.first?.model)
    }

    /// The fix is for the branch it failed on: another one gives the create back, and the prompt or another agent does not.
    @Test func anotherBranchTakesTheFixAway() async {
        let model = TaskCreationModel(project: .make(name: "Repo", path: "/tmp/repo", addedAt: Date()),
                                      draft: TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil),
                                      context: .scratch(), searchIssues: { _ in [] },
                                      createTask: { _ in throw UnbornBranchError(branch: "main") }, recover: { _ in })
        await model.loadAgentCatalogue()
        #expect(await model.create() == false && model.fix?.title == "Create Empty Commit")
        model.promptText = "Something to do"
        model.selectAgent(.codex)
        #expect(model.draft.agent == .codex && model.fix != nil, "the branch is still the one that failed")
        model.draft.baseBranch = "develop"
        #expect(model.fix == nil && model.error == nil)
    }

    /// A branch git refuses by its name alone is said before the fix touches the repository.
    @Test func aFixWaitsForAValidBranch() async {
        var fixes = 0
        let model = TaskCreationModel(project: .make(name: "Repo", path: "/tmp/repo", addedAt: Date()),
                                      draft: TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "sonnet", reasoning: nil),
                                      context: .scratch(), searchIssues: { _ in [] },
                                      createTask: { _ in throw UnbornBranchError(branch: "main") }, recover: { _ in fixes += 1 })
        await model.loadAgentCatalogue()
        model.draft.setTitle("Fix login")
        #expect(await model.create() == false && model.fix != nil)
        model.draft.setFullBranch("feat/my task")
        #expect(await model.recoverAndCreate() == false && fixes == 0)
        #expect(model.error?.reason.contains("not a valid Git branch name") == true)

        // Nor one the first commit itself makes in the project folder.
        #expect(await model.create() == false && model.fix != nil)
        model.draft.setFullBranch("main")
        #expect(await model.recoverAndCreate() == false && fixes == 0)
        #expect(model.error?.reason == "“main” is the project folder’s own branch. Give the task another one.")
    }

    /// One clear identity in the other projects: the press that asked for the commit makes it, and the task, and says who by.
    @Test func oneClearIdentityIsUsedInTheSamePress() async throws {
        let world = try IdentityWorld(global: IdentityWorld.config(email: IdentityWorld.robin.email))
        defer { world.cleanUp() }
        let (fixture, model) = try await asking(world, others: [world.project("docs", as: (IdentityWorld.robin.name, nil))])
        defer { fixture.cleanUp() }
        let before = try world.untouched(fixture.project)
        #expect(await model.recoverAndCreate())
        #expect(try world.author(of: fixture.project) == IdentityWorld.robin.description)
        #expect(fixture.controller.state.tasks.map(\.firstPrompt) == ["Remember me"])
        #expect(fixture.controller.toastState.toast?.message == "First commit made as Robin Example <robin@example.invalid>.")
        #expect(try world.untouched(fixture.project).global == before.global && world.untouched(fixture.project).index == before.index)
    }

    @Test func severalIdentitiesWaitForAChoiceAndThenCarryOn() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let (fixture, model) = try await asking(world, others: [world.project("docs", as: IdentityWorld.robin), world.project("client", as: IdentityWorld.alex)])
        defer { fixture.cleanUp() }
        let before = try world.untouched(fixture.project)
        #expect(await model.recoverAndCreate() == false)
        var entry = try #require(model.identity)
        #expect(entry.choices.map(entry.label) == ["Choose an identity", "Robin Example · robin@example.invalid · docs",
                                                   "Alex Example · alex@example.invalid · client", "Another…"])
        #expect(entry.choice == .none && !entry.isTyped)
        #expect(model.error?.reason == "Git has no name or email for this project. Choose who its commits are by.")
        #expect(model.fix?.title == "Commit and Create Task" && model.fix?.isReady == false)
        #expect(await model.recoverAndCreate() == false, "nothing chosen, nothing done")
        #expect(model.identity == entry && model.draft.title == "First task" && model.promptText == "Remember me")
        #expect(try world.untouched(fixture.project) == before && world.author(of: fixture.project) == nil && world.saved(.email, in: fixture.project) == nil)

        entry.choice = .found(1)
        model.fill(entry)
        #expect(model.fix?.isReady == true)
        #expect(await model.recoverAndCreate())
        #expect(try world.author(of: fixture.project) == IdentityWorld.alex.description)
        #expect(fixture.controller.state.tasks.map(\.firstPrompt) == ["Remember me"] && model.identity == nil)
        #expect(FileManager.default.contents(atPath: world.globalConfig) == before.global)
    }

    /// Nothing to pick: both fields, and a save that fails keeps what was typed for the next press.
    @Test func aTypedIdentitySurvivesAFailedSave() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let (fixture, model) = try await asking(world, others: [])
        defer { fixture.cleanUp() }
        #expect(await model.recoverAndCreate() == false)
        var entry = try #require(model.identity)
        #expect(entry.choices.isEmpty && entry.isTyped && entry.answer == nil)
        #expect(model.error?.reason == "Git has no name or email for this project, and a first commit needs both.")
        entry.name = " Robin Example "; entry.email = "robin@example.invalid"
        model.fill(entry)
        let lock = fixture.path + "/.git/config.lock"
        FileManager.default.createFile(atPath: lock, contents: nil)
        #expect(await model.recoverAndCreate() == false)
        #expect(model.error?.reason.hasPrefix("Couldn’t save the identity.") == true && model.error?.note == "Nothing was changed or committed.")
        #expect(model.identity == entry && model.fix?.isReady == true && fixture.controller.state.tasks.isEmpty)
        try FileManager.default.removeItem(atPath: lock)
        #expect(await model.recoverAndCreate())
        #expect(try world.author(of: fixture.project) == IdentityWorld.robin.description)
    }

    /// Another base, or a closed form, leaves the question unanswered: nothing was saved for it.
    @Test func leavingTheQuestionSavesNothing() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let (fixture, model) = try await asking(world, others: [world.project("docs", as: IdentityWorld.robin), world.project("client", as: IdentityWorld.alex)])
        defer { fixture.cleanUp() }
        let config = FileManager.default.contents(atPath: fixture.path + "/.git/config"), before = try world.untouched(fixture.project)
        #expect(await model.recoverAndCreate() == false)
        var entry = try #require(model.identity)
        entry.choice = .found(0)
        model.fill(entry)
        model.draft.baseBranch = "develop"
        #expect(model.identity == nil && model.error == nil && model.fix == nil)
        model.fill(entry)
        #expect(model.identity == nil, "a field's last edit brings nothing back")
        #expect(FileManager.default.contents(atPath: fixture.path + "/.git/config") == config)
        #expect(try world.untouched(fixture.project) == before && world.author(of: fixture.project) == nil)
        #expect(fixture.controller.toastState.toast == nil)
    }

    /// Cancel closes the draft from its question, with nothing saved or committed.
    @Test func cancellingTheQuestionSavesNothing() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let (fixture, model) = try await asking(world, others: [])
        defer { fixture.cleanUp() }
        let config = FileManager.default.contents(atPath: fixture.path + "/.git/config"), before = try world.untouched(fixture.project)
        #expect(await model.recoverAndCreate() == false && model.identity != nil)
        model.stop()
        #expect(FileManager.default.contents(atPath: fixture.path + "/.git/config") == config)
        #expect(try world.untouched(fixture.project) == before && world.author(of: fixture.project) == nil)
        #expect(fixture.controller.state.tasks.isEmpty)
    }

    /// One half to give and one suggestion for it: it stands in its field, beside what Git has.
    @Test func aSingleSuggestionIsFilledIn() {
        let here = GitIdentityReading(email: "robin@new.example.invalid")
        let suggested = GitIdentityQuestion.Found(identity: .init(name: "Robin Example", email: "robin@new.example.invalid"), projects: ["docs"])
        let name = IdentityEntry(.init(here: here, found: [suggested]))
        #expect(name.isTyped && name.choices.isEmpty && name.name == "Robin Example" && name.email == "robin@new.example.invalid" && name.answer != nil)
        #expect(IdentityEntry.title(name.question) == "Git has no name for this project, and a first commit needs one.")
        // Both to give: the one identity is chosen in the list, with Another… beside it.
        let whole = IdentityEntry(.init(here: .init(), found: [.init(identity: IdentityWorld.robin, projects: ["docs", "api", "web"])], unread: ["client"]))
        #expect(whole.choice == .found(0) && whole.choices == [.found(0), .another] && whole.name.isEmpty)
        #expect(whole.label(.found(0)) == "Robin Example · robin@example.invalid · docs and 2 more")
        #expect(IdentityEntry.note(whole.question).hasPrefix("Couldn’t read the identity in client, so it may be missing here."))
        // What only the author has stands as it is, with the name the only thing to choose.
        let one = GitIdentityQuestion.Found(identity: .init(name: "Robin Example", email: "alex@example.invalid"), projects: ["docs"])
        let split = IdentityEntry(.init(here: .init(author: .init(email: "alex@example.invalid")), found: [one]))
        #expect(split.isTyped && split.choices.isEmpty && split.email == "alex@example.invalid" && split.name == "Robin Example")
        #expect(IdentityEntry.title(split.question) == "Git has no name for this project, and a first commit needs one.")
    }

    /// New Task on `world`'s unborn project, refused once for its missing commit, with `others` in the sidebar.
    private func asking(_ world: IdentityWorld, others: [Project]) async throws -> (Fixture, TaskCreationModel) {
        let fixture = try Fixture(world: world)
        for other in others {
            await fixture.controller.projects.addProject(path: other.path)
            await fixture.controller.savePreparedProject()
        }
        let model = try await fixture.model()
        #expect(fixture.controller.state.projects.count == others.count + 1)
        model.promptText = "Remember me"
        #expect(await model.create() == false && model.error?.recovery == .initializeRepository(on: "main"))
        return (fixture, model)
    }

    @Test func changingTheBaseDropsTheInitializationOffer() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.model()
        #expect(await model.create() == false)
        #expect(model.error?.recovery != nil)
        model.draft.baseBranch = "missing"
        #expect(model.error == nil)
        #expect(await model.recoverAndCreate() == false)
        #expect(await model.create() == false)
        #expect(model.error?.recovery == nil)
        #expect(model.error?.reason.lowercased().contains("invalid reference") == true)
        #expect(try Repository(fixture.path, git: fixture.git).commit("HEAD") == nil)
    }

    @Test func aLockedWorkspaceCannotInitializeFromAnOldOffer() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = try await fixture.model()
        #expect(await model.create() == false)
        try fixture.controller.breakSaving()
        #expect(await model.recoverAndCreate() == false)
        #expect(try Repository(fixture.path, git: fixture.git).commit("HEAD") == nil)
    }

    @MainActor
    private struct Fixture {
        let root: URL
        let path: String
        let git: GitRunner
        let controller: AppController
        let daemon = RecordingDaemon()

        init(branch: String = "main", git: GitRunner = .hermetic()) throws {
            root = URL(fileURLWithPath: CanonicalPath.of(try GitFixture.folder("unborn-flow-")))
            path = root.appendingPathComponent("repo").path
            self.git = git
            try git.run(["init", "-b", branch, path], in: "/")
            controller = AppController(store: StateStore(url: root.appendingPathComponent("state.json")),
                                       preferences: .scratch(), git: git)
            try controller.workspace.load()
            controller.helper.setDaemonClient(daemon)
        }

        /// On a project of `world`'s, with its git.
        init(world: IdentityWorld) throws {
            root = URL(fileURLWithPath: CanonicalPath.of(try GitFixture.folder("unborn-flow-")))
            path = try world.unborn().path
            git = world.git
            controller = AppController(store: StateStore(url: root.appendingPathComponent("state.json")),
                                       preferences: .scratch(), git: git)
            try controller.workspace.load()
            controller.helper.setDaemonClient(daemon)
        }

        var project: Project { controller.state.projects.first { $0.path == path }! }

        func model() async throws -> TaskCreationModel {
            await controller.projects.addProject(path: path)
            await controller.savePreparedProject()
            let project = try #require(controller.state.projects.first { $0.path == path })
            var draft = TaskDraft.initial(project: project, state: controller.state, git: git,
                                          home: ScratchHome.bare, defaults: ScratchDefaults.make())
            draft.setTitle("First task")
            let model = controller.forms.makeCreationModel(project: project, draft: draft,
                                                           catalogue: ScratchHome.catalogue(.claude), jira: nil)
            await model.loadAgentCatalogue()
            #expect(model.agentIsReady)
            return model
        }

        func cleanUp() {
            controller.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
    }
}
