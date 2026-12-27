import Foundation
import AiTermCore

/// The footer's question of who a repository's first commit is by, as it is being answered. Several found identities wait
/// for a choice; a single one is filled in, for the person to confirm with the button.
struct IdentityEntry: Equatable {
    enum Choice: Hashable {
        case none
        /// One of `question.found`, by its place.
        case found(Int)
        case another
    }

    /// The button that saves the answer, commits and creates.
    static let commit = "Commit and Create Task"

    let question: GitIdentityQuestion
    var choice: Choice
    var name: String, email: String

    init(_ question: GitIdentityQuestion) {
        self.question = question
        let single = question.found.count == 1 ? question.found[0].identity : nil
        choice = Self.lists(question) ? (single == nil ? .none : .found(0)) : .another
        // With one half to choose, the only suggestion for it stands in its field.
        let suggested = Self.lists(question) ? nil : single
        name = question.fixed(.name) ?? suggested?.name ?? ""
        email = question.fixed(.email) ?? suggested?.email ?? ""
    }

    /// Whether there is anything to pick: several identities, or a whole one where both halves are open.
    private static func lists(_ question: GitIdentityQuestion) -> Bool {
        question.found.count > 1 || !question.found.isEmpty && question.open.count == 2
    }

    /// The list's rows, none when there is only something to type.
    var choices: [Choice] {
        guard Self.lists(question) else { return [] }
        return (question.found.count > 1 ? [.none] : []) + question.found.indices.map(Choice.found) + [.another]
    }

    /// Whether the two fields are shown.
    var isTyped: Bool { choice == .another }

    func label(_ choice: Choice) -> String {
        switch choice {
        case .none: "Choose an identity"
        case .another: "Another…"
        case .found(let index):
            [question.found[index].identity.name, question.found[index].identity.email, Self.places(question.found[index].projects)].joined(separator: " · ")
        }
    }

    private static func places(_ projects: [String]) -> String {
        guard let first = projects.first else { return "" }
        return projects.count == 1 ? first : "\(first) and \(projects.count - 1) more"
    }

    /// What the button gives Git; nil until there is a name and an email it would take.
    var answer: GitIdentityAnswer? {
        let identity: GitIdentity
        switch choice {
        case .none: return nil
        case .found(let index): identity = question.found[index].identity
        case .another:
            identity = GitIdentity(name: name.trimmingCharacters(in: .whitespacesAndNewlines), email: email.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return identity.isUsable(for: question.open) ? GitIdentityAnswer(here: question.here, identity: identity) : nil
    }

    static func title(_ question: GitIdentityQuestion) -> String {
        let halves = question.open.isEmpty ? question.missing : question.open
        let lacks = "Git has no \(halves.map(\.word).joined(separator: " or ")) for this project"
        if lists(question) { return lacks + ". Choose who its commits are by." }
        return lacks + ", and a first commit needs \(halves.count == 2 ? "both" : "one")."
    }

    static func note(_ question: GitIdentityQuestion) -> String {
        let saved = "Saved in this project’s own Git config, never in your global one."
        guard !question.unread.isEmpty else { return saved }
        return "Couldn’t read the identity in \(question.unread.sentenceList), so it may be missing here. " + saved
    }
}
