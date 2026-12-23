import AppKit
import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm
@testable import AiTermTestSupport

/// Review Decisions beside the sidebar. Nothing approves by default, and leaving it, however, is Not Now: an answer still on
/// its way is void.
@MainActor @Suite(.serialized, .blocking) struct DecisionsPaneTests {
    @MainActor private struct Opened {
        let fixture: RaceFixture
        let h: SignalHarness
        let decisions: OperatorUserDecisions
        let pane: PaneWindow
        var panes: PaneCoordinator { fixture.controller.panes }
        var focus: RowFocus { fixture.controller.focus }
        var isOpen: Bool { panes.lists[.decisions] != nil }

        /// Opens the pane and draws it.
        func review() throws -> NSView {
            panes.openDecisions(decisions)
            let content = try #require(pane.window?.contentView)
            settle(content)
            return content
        }

        func end() {
            pane.window?.orderOut(nil)
            fixture.controller.shutdown()
            fixture.cleanUp()
            h.cleanUp()
        }
    }

    private func open(_ world: SignalWorld? = nil, context: @escaping () -> String = { "" },
                      workerBinding: @escaping (UUID, String) -> String? = { _, _ in nil }) async throws -> Opened {
        var world = world ?? SignalWorld()
        if world.state.operatorSession == nil { world.state.operatorSession = OperatorSession(createdAt: world.now) }
        let h = try SignalHarness(world), now = world.now
        let fixture = try await RaceFixture()
        let controller = fixture.controller
        let pane = PaneWindow(controller: controller) {
            testWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.titled])
        }
        controller.focus.pane = pane
        controller.focus.browse(.project(fixture.project.id))
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { now }, context: context, workerBinding: workerBinding)
        return Opened(fixture: fixture, h: h, decisions: decisions, pane: pane)
    }

    private func shell(_ opened: Opened, command: String = "./inspect") -> OperatorUserDecisions.Candidate {
        .shell(command: command, directory: opened.h.folder.path, reason: "Review the action.")
    }

    private func press(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        let event = try #require(keyDown(characters, code: code, modifiers: modifiers, in: window))
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }

    enum Leaving: CaseIterable { case returnKey, escape, commandW, anotherRow }

    @Test(arguments: Leaving.allCases) func leavingItIsNotNowAndVoidsAnAnswerOnItsWay(_ leaving: Leaving) async throws {
        let opened = try await open(); defer { opened.end() }
        let candidate = shell(opened), decisions = opened.decisions
        let pending = try decisions.check(candidate)
        _ = try opened.review()
        let window = try #require(opened.pane.window)
        #expect(window.isVisible && decisions.showing && opened.focus.selection == .list(.decisions))
        let onItsWay = try #require(decisions.presentation(for: pending.decision.id))
        switch leaving {
        case .returnKey: try press("\r", 36, in: window)
        case .escape: try press("\u{1b}", 53, in: window)
        case .commandW: opened.pane.closeFront()
        case .anotherRow: opened.focus.browse(nil)
        }
        await eventually(describing: "the pane to close") { !opened.isOpen }
        #expect(!decisions.showing && !window.isVisible)
        #expect(opened.focus.selection == (leaving == .anotherRow ? nil : .project(opened.fixture.project.id)), "the row before it")
        onItsWay.respond(.approve)
        #expect(decisions.available.isEmpty && decisions.decisions.first?.state == .dismissed)
        #expect(decisions.decisions.first?.candidateAnswer == nil)
        #expect(try decisions.check(candidate).allowed == false)
        _ = try opened.review()
        #expect(decisions.selected == pending.decision.id, "asked again, it is still there")
    }

    @Test func commandReturnApprovesNothing() async throws {
        let opened = try await open(); defer { opened.end() }
        _ = try opened.decisions.check(shell(opened))
        let content = try opened.review()
        try press("\r", 36, .command, in: try #require(opened.pane.window))
        settle(content)
        #expect(opened.isOpen && opened.decisions.available.isEmpty)
    }

    /// Answered, it closes on the row before it, and the answer stands: closing is no Not Now.
    @Test(arguments: [false, true]) func anAnswerClosesItAndStands(approve: Bool) async throws {
        let opened = try await open(); defer { opened.end() }
        let candidate = shell(opened), decisions = opened.decisions
        let pending = try decisions.check(candidate)
        let content = try opened.review()
        try AccessibilityTree.with {
            let button = try #require(AccessibilityTree.elements(content).first { AccessibilityTree.label(of: $0) == (approve ? "Approve Once" : "Decline") })
            AccessibilityTree.press(button)
        }
        await eventually(describing: "the pane to close") { !opened.isOpen }
        #expect(opened.focus.selection == .project(opened.fixture.project.id))
        #expect(decisions.available == (approve ? [pending.decision.id] : []))
        #expect(decisions.decisions.first?.state == (approve ? .pending : .declined))
        #expect(try decisions.check(candidate).allowed == approve)
        #expect(try decisions.check(candidate).allowed == false, "once")
    }

    @Test func aLongActionScrollsAndIsShownWhole() async throws {
        let opened = try await open(); defer { opened.end() }
        let command = (1...80).map { "inspect --part \($0)" }.joined(separator: "\n")
        let pending = try opened.decisions.check(shell(opened, command: command))
        let content = try opened.review()
        let scroll = try #require(content.descendants(NSScrollView.self).first { ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height })
        // Every line is drawn, and the last one can be scrolled to: it ends the card the scroll ends on.
        func value(_ node: NSObject) -> String? { AccessibilityTree.value(.value, getter: "accessibilityValue", of: node) as? String }
        AccessibilityTree.with {
            let shown = AccessibilityTree.elements(content).first { value($0)?.contains("inspect --part 1") == true }
            #expect(shown.flatMap(value) == command)
            #expect((shown.flatMap { AccessibilityTree.frame(of: $0) }?.height ?? 0) > 80 * 12, "not cut")
        }
        #expect((scroll.documentView?.bounds.height ?? 0) > 80 * 12)
        #expect(opened.decisions.presentation(for: pending.decision.id)?.decision.details.first?.text == command)
        try press("\r", 36, in: try #require(opened.pane.window))
        await eventually(describing: "Not Now, still in reach") { !opened.isOpen }
        #expect(opened.decisions.available.isEmpty)
    }

    @Test(arguments: [false, true]) func withdrawingAnAttemptClosesItAndRejectsTheOldAnswer(declined: Bool) async throws {
        let opened = try await open(); defer { opened.end() }
        let candidate = shell(opened), decisions = opened.decisions
        let pending = try decisions.check(candidate)
        if declined { decisions.presentation(for: pending.decision.id)?.respond(.decline) }
        _ = try opened.review()
        let native = try #require(decisions.presentation(for: pending.decision.id))
        try decisions.withdraw(key: pending.decision.id, reason: "Dropped this attempt.")
        await eventually(describing: "the pane to close") { !opened.isOpen }
        #expect(opened.pane.window?.isVisible == false && !decisions.showing)
        native.respond(.approve)
        #expect(decisions.available.isEmpty && decisions.hasReferral(candidate.scope))
        #expect(decisions.decisions.first?.state == (declined ? .declined : .withdrawn))
        if declined {
            _ = try opened.review()
            try #require(decisions.presentation(for: pending.decision.id)).respond(.approve)
            #expect(try decisions.check(candidate).allowed)
            #expect(try decisions.check(candidate).allowed == false)
        }
    }

    @Test(arguments: [false, true]) func replacingTheActionClosesItUntilThePersonReopensIt(authorityChanged: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), taskID = world.workingTask(signal: signal)
        let question = QuestionRounds.Question(session: "worker", tab: "main", text: "Which label?", message: "Question: Which label?")
        let binding = QuestionRounds.binding(task: taskID, stage: 1, ownership: 0, question: question)
        var context = "original"
        let opened = try await open(world, context: { context }, workerBinding: { _, _ in binding }); defer { opened.end() }
        let decisions = opened.decisions, task = try #require(opened.h.workspace.state.task(id: taskID))
        func candidate(_ reply: String) -> OperatorUserDecisions.Candidate {
            .worker(task: task, question: question, binding: binding, proposal: reply, reason: "Review the reply.")
        }
        let first = try decisions.check(candidate("Use the first label."))
        _ = try opened.review()
        let old = try #require(decisions.presentation(for: first.decision.id))
        if authorityChanged { context = "changed"; decisions.refresh() }
        let replacement = candidate(authorityChanged ? "Use the first label." : "Use the second label.")
        let second = try decisions.check(replacement)
        await eventually(describing: "the pane to close") { !opened.isOpen }
        #expect(second.decision.id != first.decision.id && !decisions.showing)
        old.respond(.approve)
        #expect(decisions.available.isEmpty && !second.allowed)
        _ = try opened.review()
        let fresh = try #require(decisions.presentation(for: second.decision.id))
        #expect(fresh.canApprove && decisions.selected == second.decision.id)
        fresh.respond(.approve)
        #expect(try decisions.check(replacement).allowed)
        #expect(try decisions.check(replacement).allowed == false)
    }
}
