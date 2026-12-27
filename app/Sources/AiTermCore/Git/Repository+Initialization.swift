import Foundation

/// A task base that names the current branch before its first commit. The form can offer
/// initialization; other callers still get an actionable explanation without promising a button, and which half of an
/// identity Git has yet to be given for that commit.
public struct UnbornBranchError: Error, Equatable, LocalizedError {
    public let branch: String
    public let missing: [GitIdentity.Half]
    public init(branch: String, missing: [GitIdentity.Half] = []) { self.branch = branch; self.missing = missing }
    public var errorDescription: String? {
        "“\(branch)” has no commits. Create an empty first commit to start a task. Existing files stay uncommitted in the project folder."
            + (missing.isEmpty ? "" : " " + GitIdentity.Half.needed(missing))
    }
}

extension GitIdentity.Half {
    /// What Git lacks and the commands that give it, for whoever has no form to ask in.
    static func needed(_ missing: [GitIdentity.Half]) -> String {
        "Git has no \(missing.map(\.word).joined(separator: " or ")) for this project: in its folder, run \(missing.map(\.command).joined(separator: " and "))."
    }
}

public enum RepositoryInitializationError: Error, Equatable, LocalizedError {
    case headChanged
    /// Git could not say who it would commit as: nothing was written.
    case identityUnread(branch: String, cause: GitError)
    /// Git has no name, no email or neither. `mayFill` when the repository has no commit at all, so AiTerm may give it one.
    case identityMissing(branch: String, here: GitIdentityReading, mayFill: Bool)
    /// The identity could not be saved, or Git did not go by it. The configuration is as it was, but for the halves in
    /// `left`, which could not be taken back.
    case identityUnsaved(branch: String, reason: String, cause: GitError?, left: [GitIdentity.Half] = [])
    /// `saved` is the identity AiTerm had just given the repository, which stays.
    case commitFailed(branch: String, cause: GitError, saved: GitIdentity? = nil)

    public var errorDescription: String? {
        switch self {
        case .headChanged:
            return "The project’s checked-out branch changed. Retry task creation to check the base again."
        case .identityUnread(_, let cause):
            return "Couldn’t check which name and email Git uses here. " + GitError.sentence(of: cause)
        case .identityMissing(_, let here, _):
            return GitIdentity.Half.needed(here.missing)
        case .identityUnsaved(_, let reason, _, _):
            return "Couldn’t save the identity. " + reason
        case .commitFailed(_, let cause, let saved):
            return "Couldn’t create the empty first commit. " + GitError.sentence(of: cause)
                + (saved.map { " \($0) is saved for this project." } ?? "")
        }
    }

    /// Git's own failure under it.
    public var cause: GitError? {
        switch self {
        case .headChanged, .identityMissing: nil
        case .identityUnread(_, let cause), .commitFailed(_, let cause, _): cause
        case .identityUnsaved(_, _, let cause, _): cause
        }
    }
    /// The branch to try the first commit on again; nil once that is another one.
    public var branch: String? {
        switch self {
        case .headChanged: nil
        case .identityUnread(let branch, _), .identityMissing(let branch, _, _), .identityUnsaved(let branch, _, _, _), .commitFailed(let branch, _, _): branch
        }
    }
}

extension Repository {
    /// Git's symbolic HEAD when it has no commit. A detached HEAD or an unreadable repository
    /// is never guessed to be unborn. Uses Git rather than its on-disk ref format.
    func unbornBranch() throws -> String? {
        guard let head = try git.ask(["symbolic-ref", "--quiet", "HEAD"], in: path, none: [1]),
              head.hasPrefix("refs/heads/"), try commit("HEAD") == nil else { return nil }
        return String(head.dropFirst("refs/heads/".count))
    }

    /// Only after explicit consent to an empty first commit on `branch`. A repository initialized
    /// elsewhere meanwhile needs no further commit; a changed checkout needs a fresh decision.
    ///
    /// Git's identity is checked first and never guessed. `answer` gives it what it lacks, saved for this repository alone,
    /// and only while Git still has what it had when the answer was chosen: a half set meanwhile could be someone else's.
    /// Returns who the commit is by when that took an answer, and nil when Git needed none.
    @discardableResult
    public func initializeEmptyRepository(on branch: String, answer: GitIdentityAnswer? = nil) throws -> GitIdentity? {
        guard try git.ask(["symbolic-ref", "--quiet", "HEAD"], in: path, none: [1]) == "refs/heads/" + branch else {
            throw RepositoryInitializationError.headChanged
        }
        guard try commit("HEAD") == nil else { return nil }
        let saved = try fillIdentity(on: branch, answer: answer)
        do {
            // --only with no paths excludes the real index, including staged files. Disable hooks
            // for this empty commit so a global hook cannot stage files or rewrite the checkout.
            // Require a configured identity instead of letting Git guess the person's email.
            try git.run(["-c", "core.hooksPath=/dev/null", "-c", "user.useConfigOnly=true",
                         "commit", "--only", "--allow-empty", "-m", "Initial commit"], in: path,
                        timeout: GitRunner.checkoutTimeout)
        } catch let cause as GitError {
            throw RepositoryInitializationError.commitFailed(branch: branch, cause: cause, saved: saved)
        }
        // The author as Git recorded it: the environment can still set one over what was saved.
        return saved.map { saved in
            Log.git.attempt("Reading the first commit's author in \(path)") {
                let author = try git.run(["-c", "log.showSignature=false", "log", "-1", "--format=%an%x09%ae"], in: path).split(separator: "\t")
                return author.count == 2 ? GitIdentity(name: String(author[0]), email: String(author[1])) : saved
            } ?? saved
        }
    }

    /// The identity given to the repository, or nil when Git has its own.
    private func fillIdentity(on branch: String, answer: GitIdentityAnswer?) throws -> GitIdentity? {
        let here: GitIdentityReading, mayFill: Bool
        do {
            here = try identityReading()
            if here.missing.isEmpty { return nil }
            mayFill = try !hasCommits()
        } catch let cause as GitError {
            throw RepositoryInitializationError.identityUnread(branch: branch, cause: cause)
        }
        guard mayFill, let answer, answer.here == here else {
            throw RepositoryInitializationError.identityMissing(branch: branch, here: here, mayFill: mayFill)
        }
        do { try saveIdentity(answer.identity, halves: here.missing) } catch let unsaved as IdentityUnsaved {
            throw RepositoryInitializationError.identityUnsaved(branch: branch, reason: GitError.displayReason(of: unsaved.cause),
                                                                cause: unsaved.cause as? GitError, left: unsaved.left)
        }
        return answer.identity
    }
}
