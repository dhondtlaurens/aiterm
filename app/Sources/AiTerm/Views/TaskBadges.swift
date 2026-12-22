import SwiftUI
import AiTermCore
import AiTermUI

struct TaskBadges: View {
    let ticket: String?
    let ticketSummary: String?
    let mr: String?
    let mrHost: CodeHost?
    let mrTitle: String?
    var ticketIsGitLabIssue = false

    /// The ticket's badge alone, and the request's, where each has a column of its own.
    var ticketOnly: TaskBadges {
        TaskBadges(ticket: ticket, ticketSummary: ticketSummary, mr: nil, mrHost: nil, mrTitle: nil, ticketIsGitLabIssue: ticketIsGitLabIssue)
    }
    var requestOnly: TaskBadges { TaskBadges(ticket: nil, ticketSummary: nil, mr: mr, mrHost: mrHost, mrTitle: mrTitle) }

    var body: some View {
        let host = mrHost ?? .gitLab
        QuietBadgeLine(ticket: ticket.map { QuietBadgeValue(label: $0, icon: .brand(ticketIsGitLabIssue ? Palette.gitlab : Palette.jira), help: ticketSummary) },
                       request: mr.map { QuietBadgeValue(label: $0, icon: .brand(host.brand), help: mrTitle) },
                       sharesMark: ticketIsGitLabIssue && host == .gitLab,
                       fixed: true)
    }

}
