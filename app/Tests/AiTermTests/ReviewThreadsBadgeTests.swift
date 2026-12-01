import Foundation
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm

/// What a merge request's badge says about its review: `2/5` behind a bubble once it has a thread, the
/// same bubble when all are resolved, an orange approval check with threads open and green with none, the joined branches and no
/// bubble once merged, and nothing it does not know.
@Suite struct ReviewThreadsBadgeTests {
    private let mr = MergeRequestRef(iid: 87, title: "Add diff setting", url: "https://gitlab.example.com/web/shop/-/merge_requests/87")
    private let bubble = IconSource.symbol("bubble.left")

    private func row(mr: MergeRequestRef?) -> TaskRow {
        TaskRow(id: UUID(), title: "t", jiraKey: nil, jiraUrl: nil, mr: mr, branch: .none,
                avatars: AvatarGroup(marks: [], overflow: 0), status: .idle)
    }

    private func badge(_ threads: ReviewThreads?, details: BadgeDetails = BadgeDetails()) -> TaskRowBadges.Link? {
        TaskRowBadges(row: row(mr: mr), details: details, threads: threads).mergeRequest
    }

    @Test func someResolvedReadsAsResolvedOfTotalBehindTheBubble() {
        let link = badge(ReviewThreads(resolved: 2, total: 5))
        #expect(link?.label == "!87")
        #expect(link?.threads == Badge.Suffix(icon: bubble, text: "2/5"))
        #expect(link?.help == "Add diff setting · 2 of 5 threads resolved")
        #expect(link?.accessibilityLabel == "!87, 2 of 5 threads resolved")
    }

    /// Covered, not finished: the count stays, behind the same bubble, with no check and no colour
    /// for the badge to carry.
    @Test func allResolvedStaysTheSameBubble() {
        let link = badge(ReviewThreads(resolved: 6, total: 6))
        #expect(link?.threads == Badge.Suffix(icon: bubble, text: "6/6"))
        #expect(link?.help == "Add diff setting · 6 of 6 threads resolved")
    }

    /// No thread yet, nothing read yet (a host not connected, no good read so far): the badge as it
    /// was before there were counts.
    @Test func noThreadOrNothingReadIsTheBadgeAsToday() {
        let today = TaskRowBadges(row: row(mr: mr), details: BadgeDetails()).mergeRequest
        #expect(today == .init(label: "!87", help: "Add diff setting", url: mr.url, host: .gitLab))
        #expect(badge(ReviewThreads(resolved: 0, total: 0)) == today)
        #expect(badge(nil) == today)
    }

    /// With the number switched off the mark keeps the count; the tooltip already names the reference.
    @Test func withTheNumberOffTheMarkKeepsTheCount() {
        let link = badge(ReviewThreads(resolved: 2, total: 5), details: BadgeDetails(mergeRequest: false))
        #expect(link?.label == nil)
        #expect(link?.threads == Badge.Suffix(icon: bubble, text: "2/5"))
        #expect(link?.help == "!87 · Add diff setting · 2 of 5 threads resolved")
        #expect(link?.accessibilityLabel == "!87 · Add diff setting, 2 of 5 threads resolved")
    }

    @Test func oneThreadIsSingular() {
        #expect(TaskRowBadges.words(ReviewThreads(resolved: 1, total: 1)) == "1 of 1 thread resolved")
        #expect(TaskRowBadges.words(ReviewThreads(resolved: 0, total: 1)) == "0 of 1 thread resolved")
        #expect(TaskRowBadges.words(ReviewThreads(resolved: 0, total: 2)) == "0 of 2 threads resolved")
    }

    @Test func aRowWithoutAMergeRequestHasNoCountToWear() {
        #expect(TaskRowBadges(row: row(mr: nil), details: BadgeDetails(), threads: ReviewThreads(resolved: 2, total: 5)).mergeRequest == nil)
    }

    /// Merged: the request carries joined branches, the bubble goes, since the review is over, and the tooltip leads
    /// with merged, which VoiceOver says in place of the count.
    @Test func aMergedRequestWearsTheMergedMarkWithoutItsBubble() {
        let link = badge(ReviewThreads(resolved: 4, total: 4, merged: true))
        #expect(link?.isMerged == true)
        #expect(link?.corner == nil)
        #expect(link?.hoverChip == "Merged")
        #expect(link?.threads == nil)
        #expect(link?.help == "Merged · Add diff setting")
        #expect(link?.accessibilityLabel == "!87, merged")
    }

    /// Merged without a thread, and with the number off: still marked, still said.
    @Test func aMergedRequestWithoutThreadsOrNumberIsStillMarked() {
        let bare = badge(ReviewThreads(resolved: 0, total: 0, merged: true))
        #expect(bare?.isMerged == true)
        #expect(bare?.corner == nil)
        #expect(bare?.threads == nil)
        #expect(bare?.help == "Merged · Add diff setting")
        #expect(bare?.accessibilityLabel == "!87, merged")
        let markOnly = badge(ReviewThreads(resolved: 0, total: 0, merged: true), details: BadgeDetails(mergeRequest: false))
        #expect(markOnly?.isMerged == true)
        #expect(markOnly?.corner == nil)
        #expect(markOnly?.accessibilityLabel == "!87 · Add diff setting, merged")
    }

    /// Merged wins over approved: the approval is history once it merged.
    @Test(arguments: [0, 2, 5]) func aMergedRequestThatWasApprovedIsMerged(resolved: Int) {
        let link = badge(ReviewThreads(resolved: resolved, total: 5, merged: true, approved: true))
        #expect(link?.isMerged == true)
        #expect(link?.corner == nil)
        #expect(link?.hoverChip == "Merged")
        #expect(link?.help == "Merged · Add diff setting")
    }

    /// Approval is visible before every thread is resolved, on either host and without a printed number.
    @Test(arguments: [true, false], [true, false])
    func anApprovedRequestWithThreadsOpenWearsAnAttentionCheck(gitHub: Bool, number: Bool) {
        let request = gitHub
            ? MergeRequestRef(iid: 87, title: mr.title, url: "https://github.com/acme/shop/pull/87") : mr
        for resolved in [0, 2] {
            let link = TaskRowBadges(row: row(mr: request), details: BadgeDetails(mergeRequest: number),
                                     threads: ReviewThreads(resolved: resolved, total: 5, approved: true)).mergeRequest
            #expect(link?.corner == .attention)
            #expect(link?.hoverChip == "Approved")
            #expect(link?.threads?.text == "\(resolved)/5")
            #expect(link?.url == request.url)
            let title = number ? request.title : "\(request.reference) · \(request.title)"
            #expect(link?.help == "Approved · \(title) · \(resolved) of 5 threads resolved")
            let spoken = number ? request.reference : title
            #expect(link?.accessibilityLabel == "\(spoken), \(resolved) of 5 threads resolved, approved")
        }
    }

    /// Approved with every thread resolved: ready, and the mark wears the green check.
    @Test func anApprovedRequestWithEveryThreadResolvedWearsTheCheck() {
        let link = badge(ReviewThreads(resolved: 5, total: 5, approved: true))
        #expect(link?.corner == .finished)
        #expect(link?.hoverChip == "Approved")
        #expect(link?.threads?.text == "5/5")
        #expect(link?.help == "Approved · Add diff setting · 5 of 5 threads resolved")
    }

    /// A request without threads has none open: its approval alone gives the check.
    @Test func anApprovedRequestWithoutThreadsWearsTheCheck() {
        let link = badge(ReviewThreads(resolved: 0, total: 0, approved: true))
        #expect(link?.corner == .finished)
        #expect(link?.threads == nil)
        #expect(link?.accessibilityLabel == "!87, approved")
    }

    @Test func anOpenUnapprovedRequestHasNoCorner() {
        #expect(badge(ReviewThreads(resolved: 5, total: 5))?.corner == nil)
        #expect(badge(ReviewThreads(resolved: 2, total: 5))?.corner == nil)
        #expect(badge(nil)?.corner == nil)
        #expect(badge(ReviewThreads(resolved: 5, total: 5))?.hoverChip == nil)
        #expect(badge(nil)?.hoverChip == nil)
    }

    /// A Jira ticket in a Done lane wears the check on its own mark; a GitLab issue is never asked,
    /// so it never does, whatever it is handed.
    @Test func aDoneJiraTicketIsCheckedAndAGitLabIssueNever() {
        func ticket(_ gitLabIssue: Bool, done: Bool) -> TaskRowBadges.Link? {
            var row = TaskRow(id: UUID(), title: "t", jiraKey: gitLabIssue ? "#53" : "SHOP-12", jiraUrl: "https://example/t", mr: nil,
                              branch: .none, avatars: AvatarGroup(marks: [], overflow: 0), status: .idle)
            row.ticketIsGitLabIssue = gitLabIssue
            return TaskRowBadges(row: row, details: BadgeDetails(), ticketDone: done).ticket
        }
        let done = ticket(false, done: true)
        #expect(done?.corner == .finished)
        #expect(done?.hoverChip == "Done")
        #expect(done?.help == "Done · https://example/t")
        #expect(done?.accessibilityLabel == "SHOP-12, done")
        #expect(ticket(false, done: false)?.corner == nil)
        #expect(ticket(false, done: false)?.hoverChip == nil)
        #expect(ticket(true, done: true)?.corner == nil)
        #expect(ticket(true, done: true)?.hoverChip == nil)
        #expect(ticket(true, done: true)?.help == "https://example/t")
    }

    @Test func aGitHubPullRequestCountsTheSameWay() {
        let pull = MergeRequestRef(iid: 12, title: "Faster images", url: "https://github.com/acme/shop/pull/12")
        let link = TaskRowBadges(row: row(mr: pull), details: BadgeDetails(), threads: ReviewThreads(resolved: 1, total: 4)).mergeRequest
        #expect(link?.host == .gitHub)
        #expect(link?.threads?.text == "1/4")
        #expect(link?.accessibilityLabel == "#12, 1 of 4 threads resolved")
        let merged = TaskRowBadges(row: row(mr: pull), details: BadgeDetails(),
                                   threads: ReviewThreads(resolved: 1, total: 4, merged: true)).mergeRequest
        #expect(merged?.isMerged == true)
        #expect(merged?.threads == nil)
        #expect(merged?.hoverChip == "Merged")
        #expect(merged?.accessibilityLabel == "#12, merged")
    }
}
