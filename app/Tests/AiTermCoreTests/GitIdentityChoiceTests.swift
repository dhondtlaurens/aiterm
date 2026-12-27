import Foundation
import Testing
@testable import AiTermCore

/// The rule alone: when an identity is sure enough to use unasked, and what a form offers when it is not.
@Suite struct GitIdentityChoiceTests {
    private typealias Configured = GitIdentityFindings.Configured
    private let robin = GitIdentity(name: "Robin Example", email: "robin@example.invalid")
    private let nobody = GitIdentityReading()

    private func project(_ name: String, _ who: String?, _ email: String?) -> Configured {
        Configured(project: name, reading: GitIdentityReading(name: who, email: email))
    }
    private func choice(_ here: GitIdentityReading, _ configured: [Configured], authors: [GitIdentityFindings.Author] = [],
                        unread: [String] = []) -> GitIdentityChoice {
        GitIdentityChoice(here: here, findings: .init(configured: configured, authors: authors, unread: unread))
    }

    @Test func oneIdentityEverywhereIsSure() {
        let same = [project("docs", robin.name, robin.email), project("api", robin.name, robin.email), project("empty", nil, nil)]
        let both = choice(nobody, same)
        #expect(both.clear == robin)
        #expect(both.question.found == [.init(identity: robin, projects: ["docs", "api"])])
        #expect(choice(.init(email: robin.email), same).clear == robin)
        #expect(choice(.init(name: robin.name), same).clear == robin)
        #expect(choice(nobody, []).clear == nil)
    }

    @Test func twoEmailsOrTwoSpellingsAsk() {
        let two = [project("docs", robin.name, robin.email), project("client", robin.name, "robin@studio.example.invalid")]
        #expect(choice(nobody, two).clear == nil && choice(nobody, two).question.found.count == 2)
        #expect(choice(.init(name: robin.name), two).clear == nil)
        let spelled = [project("docs", robin.name, robin.email), project("api", "R. Example", robin.email)]
        #expect(choice(nobody, spelled).clear == nil)
        #expect(choice(.init(email: robin.email), spelled).clear == nil)
        // The known email settles which of two it is: nothing is chosen but the name beside it.
        #expect(choice(.init(email: robin.email), two).clear == robin)
    }

    /// A project with only an email is no identity to offer, and still a second email.
    @Test func aHalfFoundAloneCountsAsAnother() {
        let found = [project("docs", robin.name, robin.email), project("client", nil, "robin@studio.example.invalid")]
        #expect(choice(nobody, found).clear == nil)
        #expect(choice(nobody, found).question.found.map(\.identity) == [robin])
    }

    @Test func aNameBesideAnotherEmailIsOnlySuggested() {
        let asked = choice(.init(email: "robin@new.example.invalid"), [project("docs", robin.name, robin.email)])
        #expect(asked.clear == nil)
        #expect(asked.question.found == [.init(identity: .init(name: robin.name, email: "robin@new.example.invalid"), projects: ["docs"])])
        #expect(choice(.init(name: "Someone Else"), [project("docs", robin.name, robin.email)]).clear == nil)
    }

    @Test func commitsCountOnlyWhereNothingIsConfigured() {
        let here = GitIdentityReading(email: robin.email)
        let author = GitIdentityFindings.Author(project: "docs", name: robin.name), older = GitIdentityFindings.Author(project: "old", name: "robin")
        #expect(choice(here, [], authors: [author]).clear == robin)
        let two = choice(here, [], authors: [author, older])
        #expect(two.clear == nil && two.question.found.map(\.identity.name) == [robin.name, "robin"])
        #expect(choice(here, [project("docs", robin.name, robin.email)], authors: [older]).clear == robin)

        #expect(GitIdentityFindings().emailToSearch(for: here) == robin.email)
        #expect(GitIdentityFindings(configured: [project("docs", robin.name, robin.email)]).emailToSearch(for: here) == nil)
        #expect(GitIdentityFindings().emailToSearch(for: nobody) == nil && GitIdentityFindings().emailToSearch(for: .init(name: robin.name)) == nil)
    }

    @Test func aProjectThatCouldNotBeReadAsks() {
        let asked = choice(nobody, [project("docs", robin.name, robin.email)], unread: ["api"])
        #expect(asked.clear == nil && asked.question.unread == ["api"] && asked.question.found.count == 1)
    }

    /// An email Git accepts and a form would not: never offered, and still a second email.
    @Test func whatGitWouldNotTakeIsNotOffered() {
        let odd = project("odd", "Robin", "robin")
        #expect(choice(nobody, [odd]).question.found.isEmpty && choice(nobody, [odd]).clear == nil)
        let both = choice(nobody, [odd, project("docs", robin.name, robin.email)])
        #expect(both.clear == nil && both.question.found.map(\.identity) == [robin])
    }

    /// Only a whole identity is suggested: a name alone says nothing about whose it is.
    @Test func aNameWithoutAnEmailIsNotSuggested() {
        #expect(choice(.init(email: robin.email), [project("docs", "Somebody", nil)]).question.found.isEmpty)
    }

    /// What only the author has cannot be replaced, so nothing beside it is offered, and it is asked: filling in the rest
    /// unasked could make one commit carry two people.
    @Test func aHalfOnlyTheAuthorHasAsks() {
        let here = GitIdentityReading(author: .init(email: "alex@example.invalid"))
        let asked = choice(here, [project("docs", robin.name, robin.email)])
        #expect(here.missing == [.name, .email] && asked.clear == nil)
        #expect(asked.question.fixed(.email) == "alex@example.invalid" && asked.question.open == [.name])
        #expect(asked.question.found.map(\.identity) == [.init(name: robin.name, email: "alex@example.invalid")])
    }

    @Test(arguments: [("Robin Example", "robin@example.invalid", true), ("Robin", "robin@localhost", true), ("罗宾", "r@example.invalid", true),
                      ("", "robin@example.invalid", false), (" . ", "robin@example.invalid", false), ("Robin <x>", "robin@example.invalid", false),
                      ("Robin", "", false), ("Robin", "robin", false), ("Robin", "robin@", false), ("Robin", "ro bin@example.invalid", false),
                      ("Robin", "a@b@c", false)])
    func onlyWhatGitTakesIsUsable(name: String, email: String, usable: Bool) {
        #expect(GitIdentity(name: name, email: email).isUsable(for: [.name, .email]) == usable)
    }

    /// An odd email that Git already has is no reason to refuse the name.
    @Test func whatGitHasIsNotJudged() {
        #expect(GitIdentity(name: "Robin", email: "robin").isUsable(for: [.name]))
    }
}
