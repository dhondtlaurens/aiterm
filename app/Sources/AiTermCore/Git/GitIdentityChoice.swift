import Foundation

/// The name and email a commit is by.
public struct GitIdentity: Hashable, Sendable, CustomStringConvertible {
    /// One half of it, by the configuration key that sets it.
    public enum Half: String, CaseIterable, Sendable {
        case name = "user.name", email = "user.email"
        public var word: String { self == .name ? "name" : "email" }
        /// The command that sets it for one repository, as a person would type it.
        var command: String { "git config \(rawValue) \"\(self == .name ? "Your name" : "you@example.invalid")\"" }
    }

    public var name: String, email: String
    public init(name: String, email: String) { self.name = name; self.email = email }
    public var description: String { "\(name) <\(email)>" }

    subscript(half: Half) -> String { half == .name ? name : email }

    /// Whether Git would commit with `halves` as they are, the ones to be given: what it has already is its own. A name has
    /// more in it than the marks Git drops from its ends, an email something on either side of its @, and neither what
    /// delimits them in a commit.
    public func isUsable(for halves: [Half]) -> Bool { halves.allSatisfy { $0 == .name ? nameIsUsable : emailIsUsable } }

    /// `value` to compare with what a commit has: Git drops these from its ends, the full stop in some versions only.
    static func recorded(_ value: String) -> String { value.trimmingCharacters(in: dropped) }
    private static let dropped = CharacterSet(charactersIn: ".,:;<>\"\\'").union(.whitespacesAndNewlines).union(.controlCharacters)
    private static let delimiters = CharacterSet(charactersIn: "<>").union(.newlines).union(.controlCharacters)
    private var nameIsUsable: Bool {
        name.rangeOfCharacter(from: Self.delimiters) == nil && !Self.recorded(name).isEmpty
    }
    private var emailIsUsable: Bool {
        let sides = email.split(separator: "@", omittingEmptySubsequences: false)
        return email.rangeOfCharacter(from: Self.delimiters.union(.whitespaces)) == nil && sides.count == 2 && sides.allSatisfy { !$0.isEmpty }
    }
}

/// What Git would commit with in a folder, the author and the committer apart: `author.*`, `committer.*` and the
/// environment can set one without the other. A half Git has no value for, or an empty one, is nil.
public struct GitIdentityReading: Equatable, Sendable {
    public struct Role: Equatable, Sendable {
        public var name: String?, email: String?
        public init(name: String? = nil, email: String? = nil) { self.name = name; self.email = email }
        subscript(half: GitIdentity.Half) -> String? { half == .name ? name : email }
        var identity: GitIdentity? { if let name, let email { GitIdentity(name: name, email: email) } else { nil } }
    }
    public var author: Role, committer: Role
    public init(author: Role, committer: Role = Role()) { self.author = author; self.committer = committer }
    /// The same for both, as `user.*` sets it.
    public init(name: String? = nil, email: String? = nil) {
        self.init(author: Role(name: name, email: email), committer: Role(name: name, email: email))
    }

    /// What Git lacks for one of the two at least, name first.
    public var missing: [GitIdentity.Half] { GitIdentity.Half.allCases.filter { author[$0] == nil || committer[$0] == nil } }
    /// `half` as Git has it, for the author at least or for the committer alone. Nothing AiTerm saves replaces it, so a commit
    /// by one person takes it as it is, for the other role too.
    func fixed(_ half: GitIdentity.Half) -> String? { author[half] ?? committer[half] }
    /// The halves neither has: what there is to choose.
    var open: [GitIdentity.Half] { GitIdentity.Half.allCases.filter { fixed($0) == nil } }
    /// Every value either has for `half`.
    func values(_ half: GitIdentity.Half) -> Set<String> { Set([author[half], committer[half]].compactMap { $0 }) }
    /// The complete ones, once each.
    var identities: [GitIdentity] {
        let all = [author.identity, committer.identity].compactMap { $0 }
        return all.count == 2 && all[0] == all[1] ? [all[0]] : all
    }
    /// The author and the committer differ in what they have.
    var isSplit: Bool { author != committer }
}

/// What the other projects say about who the person is.
public struct GitIdentityFindings: Equatable, Sendable {
    public struct Configured: Equatable, Sendable {
        public var project: String, reading: GitIdentityReading
        public init(project: String, reading: GitIdentityReading) { self.project = project; self.reading = reading }
    }
    /// An author name on commits with the known email, and the project they are in.
    public struct Author: Equatable, Sendable {
        public var project: String, name: String
        public init(project: String, name: String) { self.project = project; self.name = name }
    }
    public var configured: [Configured] = [], authors: [Author] = []
    /// The projects Git could not answer for: what they hold may contradict the rest.
    public var unread: [String] = []
    public init(configured: [Configured] = [], authors: [Author] = [], unread: [String] = []) {
        self.configured = configured; self.authors = authors; self.unread = unread
    }

    /// The email whose commits are worth a search: the one Git has here while it has no name, when no project has a name
    /// configured for it.
    func emailToSearch(for here: GitIdentityReading) -> String? {
        guard let email = here.fixed(.email), here.open == [.name],
              !configured.contains(where: { $0.reading.identities.contains { $0.email == email } }) else { return nil }
        return email
    }
}

/// What a form asks when no one identity is sure: what is missing, what Git has, and what was found.
public struct GitIdentityQuestion: Equatable, Sendable {
    /// An identity to pick, and the projects it was found in.
    public struct Found: Equatable, Sendable {
        public let identity: GitIdentity
        public fileprivate(set) var projects: [String]
        public init(identity: GitIdentity, projects: [String]) { self.identity = identity; self.projects = projects }
    }
    /// The reading it is about: an answer is for this one, and another is asked about again.
    public let here: GitIdentityReading
    public let found: [Found]
    public let unread: [String]
    public init(here: GitIdentityReading, found: [Found] = [], unread: [String] = []) {
        self.here = here; self.found = found; self.unread = unread
    }

    public var missing: [GitIdentity.Half] { here.missing }
    /// The missing halves there is something to choose for: one that only the author or only the committer has is missing
    /// for the other, and can only be the same.
    public var open: [GitIdentity.Half] { here.open }
    /// What Git has for `half`, which no answer changes.
    public func fixed(_ half: GitIdentity.Half) -> String? { here.fixed(half) }
}

/// The person's answer to a question, or the identity that needed none, with the reading it was chosen for.
public struct GitIdentityAnswer: Equatable, Sendable {
    public let here: GitIdentityReading, identity: GitIdentity
    public init(here: GitIdentityReading, identity: GitIdentity) { self.here = here; self.identity = identity }
}

/// Whether an identity is sure enough to use unasked, from what Git has here and in the other projects.
///
/// Sure means one email and one name with nothing that says otherwise: the email becomes part of the history, so two of
/// them always ask, and so does a project that could not be read. An author of commits counts only beside the known email:
/// any other may be a colleague.
public struct GitIdentityChoice: Equatable, Sendable {
    public let question: GitIdentityQuestion
    /// The one to use, when there is one.
    public let clear: GitIdentity?

    public init(here: GitIdentityReading, findings: GitIdentityFindings) {
        var found: [GitIdentityQuestion.Found] = []
        func add(_ identity: GitIdentity, in project: String) {
            if let index = found.firstIndex(where: { $0.identity == identity }) {
                if !found[index].projects.contains(project) { found[index].projects.append(project) }
            } else { found.append(.init(identity: identity, projects: [project])) }
        }
        let pairs = findings.configured.flatMap { source in source.reading.identities.map { (project: source.project, identity: $0) } }
        let sure: GitIdentity?
        switch (here.fixed(.name), here.fixed(.email)) {
        case (nil, let email?):
            for pair in pairs where pair.identity.email == email { add(pair.identity, in: pair.project) }
            if found.isEmpty { for author in findings.authors { add(GitIdentity(name: author.name, email: email), in: author.project) } }
            sure = found.count == 1 ? found[0].identity : nil
            // Names from elsewhere, for the form alone.
            for source in findings.configured {
                for identity in source.reading.identities { add(GitIdentity(name: identity.name, email: email), in: source.project) }
            }
        case (let name, nil):
            for pair in pairs { add(GitIdentity(name: name ?? pair.identity.name, email: pair.identity.email), in: pair.project) }
            let names = findings.configured.reduce(into: Set<String>()) { $0.formUnion($1.reading.values(.name)) }
            let emails = findings.configured.reduce(into: Set<String>()) { $0.formUnion($1.reading.values(.email)) }
            sure = names.count == 1 && emails.count == 1 && (name == nil || names.contains(name!)) ? found.first?.identity : nil
        case (_?, _?): sure = nil
        }
        // One Git would not take is no choice, and still counted above as another.
        question = GitIdentityQuestion(here: here, found: found.filter { $0.identity.isUsable(for: here.open) }, unread: findings.unread)
        clear = findings.unread.isEmpty && !here.isSplit && sure?.isUsable(for: here.open) == true ? sure : nil
    }
}

/// The first commit waits for the person to say who it is by.
public struct GitIdentityNeeded: Error, Equatable, LocalizedError {
    public let branch: String, question: GitIdentityQuestion
    public init(branch: String, question: GitIdentityQuestion) { self.branch = branch; self.question = question }
    public var errorDescription: String? { GitIdentity.Half.needed(question.missing) }
}
