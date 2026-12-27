import Foundation
import Testing
@testable import AiTermCore

/// Repositories under a global Git configuration of their own, for what depends on who Git would commit as: never the
/// developer's configuration, and no identity in the environment.
struct IdentityWorld {
    static let robin = GitIdentity(name: "Robin Example", email: "robin@example.invalid")
    static let alex = GitIdentity(name: "Alex Example", email: "alex@example.invalid")

    let root: String
    var git: GitRunner
    var globalConfig: String { root + "/global" }

    /// `global` is the global configuration's text; `environment` goes over the isolated one.
    init(global: String = "", environment: [String: String] = [:]) throws {
        // As Git says it: `includeIf` and a saved project both go by the physical path.
        root = CanonicalPath.of(try GitFixture.folder("identity-"))
        let home = root + "/home"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        var variables = HermeticGit.environment.filter { !$0.key.hasPrefix("GIT_AUTHOR_") && !$0.key.hasPrefix("GIT_COMMITTER_") }
        variables["HOME"] = home; variables["XDG_CONFIG_HOME"] = home; variables["GIT_CONFIG_GLOBAL"] = root + "/global"
        variables.merge(environment) { $1 }
        git = GitRunner(environment: variables, ignoringInherited: { $0.hasPrefix("GIT_") || $0 == "EMAIL" })
        try global.write(toFile: globalConfig, atomically: true, encoding: .utf8)
    }

    static func config(name: String? = nil, email: String? = nil) -> String {
        "[user]\n" + (name.map { "\tname = \($0)\n" } ?? "") + (email.map { "\temail = \($0)\n" } ?? "")
    }

    /// A project whose repository has no commit yet, with a file staged and changed since, and one untracked.
    func unborn(_ name: String = "fresh") throws -> Project {
        let project = try project(name)
        try "staged\n".write(toFile: project.path + "/staged", atomically: true, encoding: .utf8)
        try git.run(["add", "staged"], in: project.path)
        try "staged\nmodified\n".write(toFile: project.path + "/staged", atomically: true, encoding: .utf8)
        try "untracked\n".write(toFile: project.path + "/untracked", atomically: true, encoding: .utf8)
        return project
    }

    /// Another project, with `name` and `email` in its own configuration, and a commit by each of `authors`.
    func project(_ name: String, as identity: (name: String?, email: String?) = (nil, nil), authors: [GitIdentity] = []) throws -> Project {
        let path = root + "/" + name
        try git.run(["init", "-q", "-b", "main", path], in: "/")
        if let value = identity.name { try git.run(["config", "user.name", value], in: path) }
        if let value = identity.email { try git.run(["config", "user.email", value], in: path) }
        for author in authors {
            try git.run(["-c", "user.name=\(author.name)", "-c", "user.email=\(author.email)", "commit", "-q", "--allow-empty", "-m", "Work"], in: path)
        }
        return Project.make(name: name, path: path, addedAt: Date())
    }

    func project(_ name: String, as identity: GitIdentity, authors: [GitIdentity] = []) throws -> Project {
        try project(name, as: (identity.name, identity.email), authors: authors)
    }

    /// What no first commit may touch: the index, the files and the global configuration, byte for byte.
    struct Untouched: Equatable { let index: String, status: String, staged: Data?, untracked: Data?, global: Data? }
    func untouched(_ project: Project) throws -> Untouched {
        let files = FileManager.default
        return Untouched(index: try git.run(["ls-files", "--stage"], in: project.path), status: try git.run(["status", "--porcelain"], in: project.path),
                         staged: files.contents(atPath: project.path + "/staged"), untracked: files.contents(atPath: project.path + "/untracked"),
                         global: files.contents(atPath: globalConfig))
    }

    /// `half` in the project's own configuration.
    func saved(_ half: GitIdentity.Half, in project: Project) throws -> String? {
        try git.ask(["config", "--local", "--get", half.rawValue], in: project.path, none: [1])
    }

    /// The author of the project's one commit; nil when it has none.
    func author(of project: Project) throws -> String? {
        guard try Repository(project.path, git: git).commit("HEAD") != nil else { return nil }
        #expect(try git.run(["rev-list", "--count", "HEAD"], in: project.path) == "1")
        #expect(try git.run(["ls-tree", "-r", "HEAD"], in: project.path).isEmpty)
        return try git.run(["log", "-1", "--format=%an <%ae>"], in: project.path)
    }

    func cleanUp() { try? FileManager.default.removeItem(atPath: root) }
}
