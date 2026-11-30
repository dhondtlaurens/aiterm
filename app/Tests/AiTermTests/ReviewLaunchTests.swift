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
        fixture.controller.sheets.presentNewReview(project: fixture.project)
        await fixture.controller.sheets.preparingSheet?.value
        guard case .newReview(let model) = fixture.controller.sheets.sheet else {
            Issue.record("New Review did not prepare its form"); return
        }
        model.draft.apply(mr: MergeRequest(iid: 7, title: "Review work", sourceBranch: "feat/work", targetBranch: "main",
                                          author: nil, state: "opened", draft: false,
                                          url: "https://example.com/repo/merge_requests/7", description: "Omitted request description"))
        model.draft.apply(ticket: JiraTicket(key: "DEMO-7", summary: "Work", description: "Omitted ticket description",
                                             issueType: nil, status: nil, url: "https://example.com/DEMO-7"))
        model.draft.appendRequest = false; model.draft.appendTicket = false
        model.promptText = "Start on my prompt now"
        let presentation = ReviewPresentation()
        let host = testHost(Color.clear.sheet(isPresented: Binding(get: { presentation.open }, set: { presentation.open = $0 })) {
            NewReviewSheet(model: model).seeded(step: ReviewCreation.promptStep)
        }, size: CGSize(width: 700, height: 800))
        let window = testWindow(hosting: host)
        defer { window.orderOut(nil) }
        try #require(await eventually { window.attachedSheet != nil && model.agentIsReady })
        let sheet = try #require(window.attachedSheet)
        settle(try #require(sheet.contentView))
        let event = try #require(keyDown("\r", code: 36, modifiers: [.command], in: sheet))
        _ = sheet.performKeyEquivalent(with: event)
        try #require(await eventually { !presentation.open })
        let method = existing ? "tab.create" : "window.createTask"
        let command = try #require(daemon.requests(method).first?.params["agentCommand"] as? String)
        #expect(command.hasPrefix("claude ") && command.contains("Start on my prompt now"))
        #expect(!command.contains("Omitted"))
    }
}

@MainActor @Observable private final class ReviewPresentation { var open = true }
