import Foundation

extension Repository {
    /// Who Git would commit as here, asked of Git itself: the environment, `author.*`, `committer.*` and `includeIf` count
    /// as they do for a commit. It never guesses, and a Git that cannot answer (a broken configuration, a timeout) throws,
    /// so it is not taken for one with no identity.
    func identityReading() throws -> GitIdentityReading {
        GitIdentityReading(author: try role("GIT_AUTHOR_IDENT"), committer: try role("GIT_COMMITTER_IDENT"))
    }

    /// `git var` refuses a role with either half missing, and names only the first. So each half is then asked for with a
    /// stand-in for the other; and with both, which tells an identity that is not there from a Git that cannot say.
    private func role(_ variable: String) throws -> GitIdentityReading.Role {
        func ask(_ standIns: [GitIdentity.Half]) throws -> GitIdentityReading.Role? {
            let settings = standIns.flatMap { ["-c", "\($0.rawValue)=aiterm@example.invalid"] }
            return try git.ask(["-c", "user.useConfigOnly=true"] + settings + ["var", variable], in: path, none: [128]).map(Self.parse)
        }
        if let whole = try ask([]) { return whole }
        let email = try ask([.name]), name = try ask([.email])
        if email == nil, name == nil {
            try git.run(["-c", "user.useConfigOnly=true", "-c", "user.name=aiterm", "-c", "user.email=aiterm@example.invalid", "var", variable], in: path)
        }
        return .init(name: name?.name, email: email?.email)
    }

    /// `Name <email> 1798322314 +0100`. Git keeps `<` and `>` out of both, and says an empty email as `<>`.
    private static func parse(_ ident: String) -> GitIdentityReading.Role {
        guard let open = ident.lastIndex(of: "<"), let close = ident.lastIndex(of: ">"), open < close else { return .init() }
        let name = ident[..<open].trimmingCharacters(in: .whitespaces), email = String(ident[ident.index(after: open)..<close])
        return .init(name: name.isEmpty ? nil : name, email: email.isEmpty ? nil : email)
    }

    /// Whether any ref has a commit: a checkout can have none beside a history.
    func hasCommits() throws -> Bool { try !git.run(["rev-list", "--all", "-n", "1"], in: path).isEmpty }

    /// The names on commits by exactly `email`, once each. `--author` narrows it, by the email as it was
    /// committed and not as a `.mailmap` has it since; what it lets through is compared.
    func authorNames(withEmail email: String) throws -> [String] {
        let listing = try git.run(["-c", "log.showSignature=false", "log", "--no-mailmap", "--all", "--fixed-strings", "--author=<\(email)>",
                                   "--format=%ae%x09%an"], in: path)
        var names: [String] = []
        for line in listing.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 1)
            if fields.count == 2, fields[0] == email, !names.contains(String(fields[1])) { names.append(String(fields[1])) }
        }
        return names
    }

    /// `halves` of `identity` in the repository's own configuration, and Git asked whether it now uses them, for the author
    /// and the committer both. A write that fails, or one Git does not go by (a worktree's own empty value, say), is taken
    /// back; what could not be is in the error.
    func saveIdentity(_ identity: GitIdentity, halves: [GitIdentity.Half]) throws {
        var written: [(half: GitIdentity.Half, before: String?)] = []
        do {
            for half in halves {
                let before = try git.ask(["config", "--local", "--get", half.rawValue], in: path, none: [1])
                try git.run(["config", "--local", half.rawValue, identity[half]], in: path)
                written.append((half, before))
            }
            let now = try identityReading()
            let ignored = halves.filter { half in
                [now.author[half], now.committer[half]].contains { $0.map(GitIdentity.recorded) != GitIdentity.recorded(identity[half]) }
            }
            guard ignored.isEmpty else { throw IdentityNotTaken(halves: ignored) }
        } catch {
            let left = written.filter { half, before in
                Log.git.attempt("Taking back \(half.rawValue) in \(path)") {
                    try git.run(["config", "--local"] + (before.map { [half.rawValue, $0] } ?? ["--unset", half.rawValue]), in: path)
                } == nil
            }
            throw IdentityUnsaved(cause: error, left: left.map(\.half))
        }
    }
}

/// An identity that was not saved, and the halves of it that stay in the configuration because taking them back failed too.
struct IdentityUnsaved: Error { let cause: any Error, left: [GitIdentity.Half] }

/// Git took the write and goes by something else.
struct IdentityNotTaken: LocalizedError {
    let halves: [GitIdentity.Half]
    var errorDescription: String? { "Git doesn’t use the saved \(halves.map(\.word).joined(separator: " and ")) for this project." }
}

public extension GitIdentityFindings {
    /// Who Git would commit as in another project. Nothing for a folder that is gone or holds no repository, where Git would
    /// answer from the global configuration; its name among `unread` when that cannot be told.
    static func configured(in project: Project, git: any GitRunning) async -> GitIdentityFindings {
        await reading(project) {
            let repository = Repository(project.path, git: git)
            // Of a repository it will not read, another account's, `git var` still answers, from the global configuration.
            try git.run(["rev-parse", "--git-dir"], in: project.path)
            return .init(configured: [.init(project: project.name, reading: try repository.identityReading())])
        }
    }

    /// The names on another project's commits by exactly `email`.
    static func authors(of email: String, in project: Project, git: any GitRunning) async -> GitIdentityFindings {
        await reading(project) {
            .init(authors: try Repository(project.path, git: git).authorNames(withEmail: email).map { .init(project: project.name, name: $0) })
        }
    }

    /// How long a project's folder may take to answer: one on a mount that has gone away never does.
    private static let folderAnswers: TimeInterval = 5

    private static func reading(_ project: Project, _ read: @escaping @Sendable () throws -> GitIdentityFindings) async -> GitIdentityFindings {
        let path = project.path + "/.git", unread = GitIdentityFindings(unread: [project.name])
        let failure = await ThreadWork.run(within: folderAnswers) { () -> Int32 in
            var info = stat()
            return stat(path, &info) == 0 ? 0 : errno
        }
        switch failure {
        case 0: return await BackgroundWork.run { Log.git.attempt("Reading the Git identity of \(project.path)", read) } ?? unread
        case ENOENT, ENOTDIR: return .init()
        // A folder that may not be looked into, or does not answer, can hold another identity.
        default: return unread
        }
    }

    mutating func add(_ other: GitIdentityFindings) {
        configured += other.configured
        authors += other.authors
        unread += other.unread.filter { !unread.contains($0) }
    }
}
