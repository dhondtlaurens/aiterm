import AppKit
import SwiftUI
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// The New Review form, submitted with ⌘Return, reaches the daemon as the selected agent's
/// interactive command carrying the prompt typed, and nothing the person left unticked.
@MainActor @Suite(.blocking) struct ReviewLaunchTests {
    @Test(arguments: [false, true])
    func sheetCoordinatorSubmitsInteractiveReviewFromTheForm(existing: Bool) async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        if existing { _ = try await fixture.addTask(windowId: "alive") }
        else { try fixture.git.run(["branch", "feat/work"], in: fixture.repo.path) }
        fixture.controller.agents.availableAgents = [.claude]
        let daemon = RecordingDaemon()
        fixture.controller.helper.setDaemonClient(daemon)
        let model = try await fixture.openReview()
        model.draft.apply(mr: MergeRequest(iid: 7, title: "Review work", sourceBranch: "feat/work", targetBranch: "main",
                                          author: nil, state: "opened", draft: false,
                                          url: "https://example.com/repo/merge_requests/7", description: "Omitted request description"))
        model.draft.apply(ticket: JiraTicket(key: "DEMO-7", summary: "Work", description: "Omitted ticket description",
                                             issueType: nil, status: nil, url: "https://example.com/DEMO-7"))
        model.draft.appendRequest = false; model.draft.appendTicket = false
        model.promptText = "Start on my prompt now"
        var closed = false
        let form = NewReviewSheet(model: model).seeded(step: ReviewCreation.promptStep)
            .environment(\.formClose, FormClose(cancel: {}, done: { closed = true }, leave: {}))
        let host = testHost(form, size: CGSize(width: 1080, height: 800))
        let window = testWindow(hosting: host)
        defer { window.orderOut(nil) }
        try #require(await eventually { model.agentIsReady })
        settle(host)
        let event = try #require(keyDown("\r", code: 36, modifiers: [.command], in: window))
        _ = window.performKeyEquivalent(with: event)
        try #require(await eventually { closed })
        let method = existing ? "tab.create" : "window.createTask"
        let command = try #require(daemon.requests(method).first?.params["agentCommand"] as? String)
        #expect(command.hasPrefix("claude ") && command.contains("Start on my prompt now"))
        #expect(!command.contains("Omitted"))
    }
}
