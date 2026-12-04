import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// What a project heading draws right of its name, in order: the folded counts, the Jira badge, then the "+" under
/// Projects or the status line's slot in the Operator's section. The badge sits beside the "+" whatever the name, and
/// holds its place when the project folds. Where the parts land in points is the snapshots' proof: `FoldOnTap` combines
/// the row's children into one accessibility element, so they have no frames of their own to read.
@Suite struct HeadingRowBadgeTests {
    private static let site = URL(string: "https://example.atlassian.net")!
    private static let linked = [JiraProjectRef(id: "10001", key: "SHOP", name: "Storefront", siteURL: site),
                                 JiraProjectRef(id: "10002", key: "PAY", name: "Payments", siteURL: site)]
    private static let counts = [StatusCount(status: .working, count: 1), StatusCount(status: .needsInput, count: 1)]

    private func section(jira: [JiraProjectRef]) -> ProjectSection {
        ProjectSection(project: Project.make(name: "acme-storefront", jiraProjects: jira), tasks: [], terminals: [])
    }

    /// A heading as `HeadingValue` draws it: open, or folded with counts.
    private func heading(operator inOperator: Bool, jira: [JiraProjectRef], folded: Bool, finished: Int = 0) -> HeadingValue {
        let section = section(jira: jira)
        var value = inOperator ? HeadingValue(operatorSection: section) : HeadingValue(section)
        value.collapsed = folded
        value.counts = folded ? Self.counts : []
        value.finished = folded ? finished : 0
        return value
    }

    private func names(_ parts: [HeadingRow.TrailingPart]) -> [String] {
        parts.map {
            switch $0 {
            case .counts: "counts"
            case .connection(let connection): connection.name
            case .moreConnections(let rest): "+\(rest.count)"
            case .jira: "jira"
            case .add: "add"
            case .statusLineSlot: "slot"
            }
        }
    }

    @Test func aLinkedProjectUnderProjectsDrawsItsBadgeBesideThePlus() {
        let open = HeadingRow.trailingParts(of: heading(operator: false, jira: Self.linked, folded: false))
        #expect(names(open) == ["jira", "add"])
        let folded = HeadingRow.trailingParts(of: heading(operator: false, jira: Self.linked, folded: true))
        #expect(names(folded) == ["counts", "jira", "add"], "folding adds the counts left of the badge; the badge keeps its place")
    }

    @Test func theSameProjectInTheOperatorsSectionDrawsItsBadgeBeforeTheStatusLine() {
        let open = HeadingRow.trailingParts(of: heading(operator: true, jira: Self.linked, folded: false))
        #expect(names(open) == ["jira", "slot"])
        let folded = HeadingRow.trailingParts(of: heading(operator: true, jira: Self.linked, folded: true, finished: 1))
        #expect(names(folded) == ["counts", "jira", "slot"])
    }

    @Test func theBadgeIsTheProjectsOwnWithItsCountFollowingTheSetting() throws {
        let value = heading(operator: true, jira: Self.linked, folded: false)
        let shown = try #require(HeadingRow.trailingParts(of: value).first)
        #expect(shown == .jira(try #require(ProjectJiraBadge.badge(for: Project.make(jiraProjects: Self.linked)))))
        let bare = try #require(HeadingRow.trailingParts(of: value, showsJiraCount: false).first)
        guard case .jira(let badge) = bare else { Issue.record("expected the Jira badge first"); return }
        #expect(badge.label == nil)
        #expect(badge.items.count == 2)
    }

    @Test(arguments: [false, true]) func anUnlinkedProjectDrawsNoBadge(inOperator: Bool) {
        let end = inOperator ? "slot" : "add"
        #expect(names(HeadingRow.trailingParts(of: heading(operator: inOperator, jira: [], folded: false))) == [end])
        #expect(names(HeadingRow.trailingParts(of: heading(operator: inOperator, jira: [], folded: true))) == ["counts", end])
    }

    @Test func aFoldedHeadingWithNothingToCountDrawsNoCounts() {
        var value = heading(operator: false, jira: Self.linked, folded: true)
        value.counts = []
        #expect(names(HeadingRow.trailingParts(of: value)) == ["jira", "add"])
        value.finished = 2
        #expect(names(HeadingRow.trailingParts(of: value)) == ["counts", "jira", "add"], "finished tasks alone still draw their chip")
    }

    /// Under Projects a project's SSH connections sit before its Jira badge, past three behind `+n`; the Operator's
    /// section draws none.
    @Test func connectionsSitBeforeTheBadgeUnderProjectsOnly() {
        let connections = ["dev", "acc", "prd", "dr"].map { SSHConnection(id: UUID(), name: $0, host: "search-" + $0, auth: .config) }
        func heading(_ count: Int, operator inOperator: Bool = false, folded: Bool = false) -> HeadingValue {
            let section = ProjectSection(project: Project.make(name: "acme", jiraProjects: Self.linked,
                                                               sshConnections: Array(connections.prefix(count))), tasks: [], terminals: [])
            var value = inOperator ? HeadingValue(operatorSection: section) : HeadingValue(section)
            value.collapsed = folded; value.counts = folded ? Self.counts : []
            return value
        }
        #expect(names(HeadingRow.trailingParts(of: heading(3))) == ["dev", "acc", "prd", "jira", "add"])
        #expect(names(HeadingRow.trailingParts(of: heading(4, folded: true))) == ["counts", "dev", "acc", "prd", "+1", "jira", "add"])
        #expect(names(HeadingRow.trailingParts(of: heading(4, operator: true))) == ["jira", "slot"])
    }
}
