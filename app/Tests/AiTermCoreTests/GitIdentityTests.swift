import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

/// A first commit where Git lacks a name or an email, on real repositories under a configuration of their own.
@Suite(.blocking) struct GitIdentityTests {
    private let robin = IdentityWorld.robin, alex = IdentityWorld.alex

    private func initialize(_ project: Project, others: [Project] = [], answer: GitIdentityAnswer? = nil, in world: IdentityWorld) async throws -> GitIdentity? {
        try await TaskWorkflow(git: world.git).initializeRepository(project, on: "main", others: others, answer: answer)
    }
    private func question(_ project: Project, others: [Project] = [], answer: GitIdentityAnswer? = nil, in world: IdentityWorld) async throws -> GitIdentityQuestion {
        let before = try world.untouched(project), config = FileManager.default.contents(atPath: project.path + "/.git/config")
        let needed = try await #require(#expect(throws: GitIdentityNeeded.self) { try await initialize(project, others: others, answer: answer, in: world) })
        #expect(try world.untouched(project) == before && world.author(of: project) == nil)
        #expect(FileManager.default.contents(atPath: project.path + "/.git/config") == config, "asking saves nothing")
        return needed.question
    }
    private func reading(_ project: Project, in world: IdentityWorld) throws -> GitIdentityReading {
        try Repository(project.path, git: world.git).identityReading()
    }

    // -- what Git has -------------------------------------------------------------------
    @Test func theReadingSaysWhichHalfIsMissing() throws {
        for (global, missing) in [("", [GitIdentity.Half.name, .email]), (IdentityWorld.config(email: robin.email), [.name]),
                                  (IdentityWorld.config(name: robin.name), [.email]), (IdentityWorld.config(name: "", email: robin.email), [.name]),
                                  (IdentityWorld.config(name: robin.name, email: ""), [.email]), (IdentityWorld.config(name: robin.name, email: robin.email), [])] {
            let world = try IdentityWorld(global: global)
            defer { world.cleanUp() }
            let project = try world.unborn(), before = try world.untouched(project)
            #expect(try reading(project, in: world).missing == missing, "\(global)")
            #expect(try world.untouched(project) == before)
        }
    }

    @Test func theEnvironmentAndEachRolesOwnSettingsCount() throws {
        let environment = try IdentityWorld(environment: ["GIT_AUTHOR_EMAIL": robin.email, "GIT_COMMITTER_EMAIL": robin.email])
        defer { environment.cleanUp() }
        let project = try environment.unborn(), before = try environment.untouched(project)
        #expect(try reading(project, in: environment) == GitIdentityReading(email: robin.email))
        #expect(try environment.untouched(project) == before)
        let roles = try IdentityWorld(global: "[author]\n\temail = \(robin.email)\n[committer]\n\temail = \(robin.email)\n")
        defer { roles.cleanUp() }
        #expect(try reading(roles.unborn(), in: roles) == GitIdentityReading(email: robin.email))
        let author = try IdentityWorld(global: "[author]\n\temail = \(alex.email)\n")
        defer { author.cleanUp() }
        #expect(try reading(author.unborn(), in: author) == GitIdentityReading(author: .init(email: alex.email)))
    }

    @Test func anIdentityFromIncludeIfNeedsNothing() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.unborn()
        try IdentityWorld.config(name: robin.name, email: robin.email).write(toFile: world.root + "/included", atomically: true, encoding: .utf8)
        try "[includeIf \"gitdir:\(project.path)/\"]\n\tpath = \(world.root)/included\n".write(toFile: world.globalConfig, atomically: true, encoding: .utf8)
        let before = try world.untouched(project)
        #expect(try await initialize(project, others: [world.project("client", as: alex)], in: world) == nil)
        #expect(try world.author(of: project) == robin.description && world.untouched(project) == before)
        #expect(try world.saved(.name, in: project) == nil && world.saved(.email, in: project) == nil)
    }

    @Test func aBrokenConfigurationIsNotAMissingIdentity() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.unborn(), other = try world.project("docs", as: robin)
        let before = try world.untouched(project), config = project.path + "/.git/config", whole = FileManager.default.contents(atPath: config)
        try "[user\n".write(toFile: config, atomically: true, encoding: .utf8)
        await #expect(throws: (any Error).self) { try await initialize(project, others: [other], in: world) }
        #expect(throws: GitError.self) { try reading(project, in: world) }
        #expect(try String(contentsOfFile: config, encoding: .utf8) == "[user\n")
        try whole?.write(to: URL(fileURLWithPath: config))
        #expect(try world.untouched(project) == before && world.author(of: project) == nil)
    }

    // -- one clear answer ---------------------------------------------------------------
    @Test func aMissingNameIsTheOneConfiguredForTheEmail() async throws {
        let world = try IdentityWorld(global: IdentityWorld.config(email: robin.email))
        defer { world.cleanUp() }
        let project = try world.unborn(), before = try world.untouched(project)
        let others = [try world.project("docs", as: (robin.name, nil)), try world.project("client", as: alex)]
        #expect(try await initialize(project, others: others, in: world) == robin)
        #expect(try world.author(of: project) == robin.description && world.untouched(project) == before)
        #expect(try world.saved(.name, in: project) == robin.name && world.saved(.email, in: project) == nil, "what was there is not written again")
    }

    @Test func aMissingEmailOrBothAreTheOnlyIdentityThereIs() async throws {
        for global in [IdentityWorld.config(name: robin.name), ""] {
            let world = try IdentityWorld(global: global)
            defer { world.cleanUp() }
            let project = try world.unborn(), before = try world.untouched(project)
            #expect(try await initialize(project, others: [world.project("docs", as: robin), world.project("api", as: robin)], in: world) == robin)
            #expect(try world.author(of: project) == robin.description && world.untouched(project) == before)
            #expect(try world.saved(.email, in: project) == robin.email)
        }
    }

    /// The person's own commits name them; a colleague's in the same project never do.
    @Test func aNameOnCommitsWithTheEmailCountsAndAColleaguesDoesNot() async throws {
        let world = try IdentityWorld(global: IdentityWorld.config(email: robin.email))
        defer { world.cleanUp() }
        let near = GitIdentity(name: "Near Miss", email: "x" + robin.email)
        let project = try world.unborn(), other = try world.project("docs", authors: [alex, robin, near, alex])
        let before = try world.untouched(project)
        #expect(try await initialize(project, others: [other], in: world) == robin)
        #expect(try world.author(of: project) == robin.description && world.untouched(project) == before)

        let second = try world.unborn("second"), colleague = try world.project("theirs", authors: [alex, near])
        let asked = try await question(second, others: [colleague], in: world)
        #expect(asked.found.isEmpty && asked.missing == [.name] && asked.fixed(.email) == robin.email)
    }

    // -- asked --------------------------------------------------------------------------
    @Test func whatIsNotClearIsAsked() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let studio = GitIdentity(name: robin.name, email: "robin@studio.example.invalid"), short = GitIdentity(name: "R. Example", email: robin.email)
        let docs = try world.project("docs", as: robin), client = try world.project("client", as: studio), old = try world.project("old", as: short)
        #expect(try await question(world.unborn("a"), in: world).found.isEmpty)
        #expect(try await question(world.unborn("b"), others: [docs, client], in: world).found.map(\.identity) == [robin, studio])
        #expect(try await question(world.unborn("c"), others: [docs, old], in: world).found.map(\.identity) == [robin, short])
        let half = try world.project("half", as: (nil, studio.email))
        #expect(try await question(world.unborn("d"), others: [docs, half], in: world).found.map(\.identity) == [robin])
    }

    @Test func twoSpellingsOnCommitsAreBothOffered() async throws {
        let world = try IdentityWorld(global: IdentityWorld.config(email: robin.email))
        defer { world.cleanUp() }
        let other = try world.project("docs", authors: [GitIdentity(name: "robin", email: robin.email), robin, alex])
        #expect(try await Set(question(world.unborn(), others: [other], in: world).found.map(\.identity.name)) == ["robin", robin.name])
    }

    /// A `.mailmap` that moved the email on hides none of its names: the second one still asks.
    @Test func aMailmapHidesNoName() async throws {
        let world = try IdentityWorld(global: IdentityWorld.config(email: robin.email))
        defer { world.cleanUp() }
        let docs = try world.project("docs", authors: [robin]), moved = try world.project("moved", authors: [GitIdentity(name: "robin", email: robin.email)])
        try "Robin Example <new@example.invalid> <\(robin.email)>\n".write(toFile: moved.path + "/.mailmap", atomically: true, encoding: .utf8)
        #expect(try await question(world.unborn(), others: [docs, moved], in: world).found.map(\.identity.name) == [robin.name, "robin"])
    }

    /// A project that cannot be read may hold a second email; one that is gone, or was never a repository, holds none.
    @Test func anUnreadableProjectAsksAndOneWithoutARepositoryDoesNot() async throws {
        let world = try IdentityWorld(global: IdentityWorld.config(email: robin.email))
        defer { world.cleanUp() }
        let docs = try world.project("docs", authors: [robin]), broken = try world.project("broken")
        try "[user\n".write(toFile: broken.path + "/.git/config", atomically: true, encoding: .utf8)
        let asked = try await question(world.unborn("a"), others: [docs, broken], in: world)
        #expect(asked.unread == ["broken"] && asked.found.map(\.identity) == [robin])

        // A folder that may not be looked into, as macOS refuses one: not the same as one that is gone.
        let inside = try world.project("closed/repo"), closed = world.root + "/closed"
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        #expect(try await question(world.unborn("c"), others: [docs, inside], in: world).unread == ["closed/repo"])

        try FileManager.default.createDirectory(atPath: world.root + "/plain", withIntermediateDirectories: true)
        let plain = Project.make(name: "plain", path: world.root + "/plain", addedAt: Date()), gone = Project.make(name: "gone", path: world.root + "/gone", addedAt: Date())
        #expect(try await initialize(world.unborn("b"), others: [plain, docs, gone], in: world) == robin)
    }

    /// Git answers for another account's repository without reading its configuration: that is no answer.
    @Test func aRepositoryGitWillNotReadIsUnread() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let shared = try world.project("shared", as: alex)
        #expect(await GitIdentityFindings.configured(in: shared, git: world.git).configured.map(\.reading.identities) == [[alex]])
        #expect(await GitIdentityFindings.configured(in: shared, git: OtherOwnerGit(git: world.git)) == GitIdentityFindings(unread: ["shared"]))
    }

    @Test func anAnswerIsSavedForThisRepositoryAlone() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.unborn(), before = try world.untouched(project), docs = try world.project("docs", as: robin), client = try world.project("client", as: alex)
        let asked = try await question(project, others: [docs, client], in: world)
        #expect(try await initialize(project, others: [docs, client], answer: .init(here: asked.here, identity: alex), in: world) == alex)
        #expect(try world.author(of: project) == alex.description && world.untouched(project) == before)
        #expect(try world.saved(.name, in: project) == alex.name && world.saved(.email, in: project) == alex.email)
    }

    /// Another tool configures an email while the form asks: the pair is never one person's name beside another's email.
    @Test func aHalfSetMeanwhileIsAskedAgainAndAWholeOneWins() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.unborn(), docs = try world.project("docs", as: robin), client = try world.project("client", as: alex)
        let answer = GitIdentityAnswer(here: try await question(project, others: [docs, client], in: world).here, identity: robin)
        try world.git.run(["config", "user.email", alex.email], in: project.path)
        let again = try await question(project, others: [docs, client], answer: answer, in: world)
        #expect(again.missing == [.name] && again.fixed(.email) == alex.email && again.found.first?.identity == alex)
        try world.git.run(["config", "user.name", alex.name], in: project.path)
        #expect(try await initialize(project, others: [docs, client], answer: answer, in: world) == nil)
        #expect(try world.author(of: project) == alex.description)
    }

    /// Set for the author alone, an email is the only one a commit by one person can have: any other is refused and taken
    /// back, and that one completes the committer.
    @Test func anEmailOnlyTheAuthorHasIsTheOnlyAnswer() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.unborn(), docs = try world.project("docs", as: robin)
        try world.git.run(["config", "author.email", alex.email], in: project.path)
        let before = try world.untouched(project)
        let asked = try await question(project, others: [docs], in: world)
        #expect(asked.fixed(.email) == alex.email && asked.found.map(\.identity.email) == [alex.email])
        let refused = try await #require(#expect(throws: RepositoryInitializationError.self) {
            try await initialize(project, answer: .init(here: asked.here, identity: robin), in: world)
        })
        #expect(refused.localizedDescription == "Couldn’t save the identity. Git doesn’t use the saved email for this project.")
        #expect(try world.saved(.name, in: project) == nil && world.saved(.email, in: project) == nil && world.author(of: project) == nil)
        #expect(try await initialize(project, answer: .init(here: asked.here, identity: alex), in: world) == alex)
        #expect(try world.git.run(["log", "-1", "--format=%an <%ae>|%cn <%ce>"], in: project.path) == "\(alex)|\(alex)")
        #expect(try world.untouched(project) == before)
    }

    /// Git drops a comma from a name's end; that is still the name that was typed.
    @Test func aNameGitTidiesIsTaken() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.unborn(), typed = GitIdentity(name: robin.name + ",", email: robin.email)
        #expect(try await initialize(project, answer: .init(here: .init(), identity: typed), in: world) == robin)
    }

    // -- failures -----------------------------------------------------------------------
    @Test func aFailedSaveLeavesNothingBehind() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.unborn(), before = try world.untouched(project), config = project.path + "/.git/config"
        let original = FileManager.default.contents(atPath: config)
        FileManager.default.createFile(atPath: config + ".lock", contents: nil)
        let answer = GitIdentityAnswer(here: GitIdentityReading(), identity: robin)
        let locked = try await #require(#expect(throws: RepositoryInitializationError.self) { try await initialize(project, answer: answer, in: world) })
        #expect(locked.localizedDescription.hasPrefix("Couldn’t save the identity. ") && locked.localizedDescription.contains("lock"))
        try FileManager.default.removeItem(atPath: config + ".lock")

        // The name is written and the email refused: the name goes again.
        let refusing = TaskWorkflow(git: RefusingGit(git: world.git) { $0.starts(with: ["config", "--local", "user.email"]) })
        await #expect(throws: RepositoryInitializationError.self) { try await refusing.initializeRepository(project, on: "main", answer: answer) }
        #expect(FileManager.default.contents(atPath: config) == original)
        #expect(try world.author(of: project) == nil && world.untouched(project) == before)

        // Taking it back fails as well: the error says what stayed.
        let stuck = TaskWorkflow(git: RefusingGit(git: world.git) { $0.starts(with: ["config", "--local", "user.email"]) || $0.contains("--unset") })
        let left = try await #require(#expect(throws: RepositoryInitializationError.self) {
            try await stuck.initializeRepository(project, on: "main", answer: answer)
        })
        guard case .identityUnsaved(_, _, _, let halves) = left else { Issue.record(left); return }
        #expect(try halves == [.name] && world.saved(.name, in: project) == robin.name && world.author(of: project) == nil)
        try world.git.run(["config", "--local", "--unset", "user.name"], in: project.path)
        #expect(try await initialize(project, answer: answer, in: world) == robin)
    }

    @Test func aCommitThatFailsSaysTheIdentityIsSaved() async throws {
        let world = try IdentityWorld(global: "[commit]\n\tgpgSign = true\n[gpg]\n\tprogram = /usr/bin/false\n")
        defer { world.cleanUp() }
        let project = try world.unborn(), before = try world.untouched(project), docs = try world.project("docs", as: robin)
        let failed = try await #require(#expect(throws: RepositoryInitializationError.self) { try await initialize(project, others: [docs], in: world) })
        #expect(failed.localizedDescription.hasSuffix("\(robin) is saved for this project."))
        #expect(try world.author(of: project) == nil && world.untouched(project) == before && world.saved(.name, in: project) == robin.name)
    }

    /// An orphan checkout beside a history is an established repository: its configuration is not AiTerm's to fill.
    @Test func aRepositoryWithAHistoryIsLeftAlone() async throws {
        let world = try IdentityWorld()
        defer { world.cleanUp() }
        let project = try world.project("old", authors: [robin]), docs = try world.project("docs", as: robin)
        try world.git.run(["checkout", "-q", "--orphan", "fresh"], in: project.path)
        let before = try world.untouched(project)
        let refused = try await #require(#expect(throws: RepositoryInitializationError.self) {
            try await TaskWorkflow(git: world.git).initializeRepository(project, on: "fresh", others: [docs])
        })
        #expect(refused == .identityMissing(branch: "fresh", here: GitIdentityReading(), mayFill: false))
        #expect(try world.saved(.name, in: project) == nil && world.untouched(project) == before)
    }

    /// An Operator has no form: its error says what is missing and nothing else, and it never commits or configures.
    @Test func aCallerWithoutAFormIsToldWhatIsMissing() throws {
        for (global, says, not) in [(IdentityWorld.config(email: robin.email), "Git has no name for this project", "user.email"),
                                    (IdentityWorld.config(name: robin.name), "Git has no email for this project", "user.name")] {
            let world = try IdentityWorld(global: global)
            defer { world.cleanUp() }
            let project = try world.unborn(), before = try world.untouched(project)
            let error = try #require(#expect(throws: UnbornBranchError.self) {
                try Repository(project.path, git: world.git).addTaskWorktree(slug: "first", branch: "feat/first", base: "main")
            })
            #expect(error.localizedDescription.contains(says) && !error.localizedDescription.contains(not))
            #expect(try world.author(of: project) == nil && world.untouched(project) == before)
        }
    }
}

/// Git as it treats a repository of another account.
private struct OtherOwnerGit: GitRunning {
    let git: GitRunner
    func run(_ args: [String], in dir: String, timeout: TimeInterval, environment: [String: String]) throws -> String {
        try git.run(args, in: dir, timeout: timeout, environment: environment.merging(["GIT_TEST_ASSUME_DIFFERENT_OWNER": "1"]) { $1 })
    }
}

/// Git with some commands refused.
private struct RefusingGit: GitRunning {
    let git: GitRunner
    let refuses: @Sendable ([String]) -> Bool
    func run(_ args: [String], in dir: String, timeout: TimeInterval, environment: [String: String]) throws -> String {
        if refuses(args) { throw GitError(args: args, code: 255, stderr: "error: refused") }
        return try git.run(args, in: dir, timeout: timeout, environment: environment)
    }
}
