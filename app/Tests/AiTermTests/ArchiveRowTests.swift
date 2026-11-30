import Foundation
import Testing
@testable import AiTerm
import AiTermCore
@testable import AiTermTestSupport

@MainActor struct ArchiveRowTests {
    @Test func theRequestURLDecidesItsHost() {
        let task = TaskItem.make(project: UUID(), title: "Review", branch: "feat/review", worktreePath: "/w", kind: .review,
            mr: MergeRequestRef(iid: 12, title: "Fix", url: "https://github.com/org/repo/pull/12"), createdAt: Date())
        let row = ArchiveRow(entry: .init(archived: .init(task: task, archivedAt: Date()), projectName: "Repo", provider: .gitlab), commands: [])
        #expect(row.badges.mrHost == .gitHub)
        #expect(row.badges.mr == "#12")
    }

    /// The project is the row's caption at the end of its title line, not a word on its detail line.
    @Test func theProjectIsTheCaption() {
        let task = TaskItem.make(project: UUID(), title: "Login flow", branch: "feat/login", worktreePath: "/w", createdAt: Date())
        let row = ArchiveRow(entry: .init(archived: .init(task: task, archivedAt: Date()), projectName: "acme-storefront",
                                          provider: .gitlab), commands: [])
        #expect(row.caption == "acme-storefront")
    }
}
