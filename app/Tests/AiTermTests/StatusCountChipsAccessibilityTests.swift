import AppKit
import SwiftUI
import Testing
import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// A folded OPERATOR or PROJECTS heading's chips are one button each, named for their own count; a folded project's
/// strip stays one label.
@MainActor @Suite(.serialized) struct StatusCountChipsAccessibilityTests {
    private let counts = [StatusCount(status: .working, count: 2), StatusCount(status: .needsInput, count: 1)]

    private func hosted(_ view: some View, until ready: ([NSObject]) -> Bool) -> (NSWindow, NSView, [NSObject]) {
        let host = testHost(AnyView(view), size: CGSize(width: 320, height: 40))
        let window = testWindow(hosting: host, styleMask: [])
        settle(host, describing: "the status chips' accessibility") { ready(AccessibilityTree.elements(host)) }
        return (window, host, AccessibilityTree.elements(host))
    }

    @Test func withAnActionEachChipIsAButtonNamedForItsCount() throws {
        var opened: [ChipTarget] = []
        try AccessibilityTree.with {
            let buttons = { (nodes: [NSObject]) in nodes.filter { AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue } }
            let (window, host, nodes) = hosted(StatusCountChips(counts: counts, open: { opened.append($0) })) { buttons($0).count == 2 }
            defer { window.orderOut(nil) }
            let found = buttons(nodes)
            #expect(found.compactMap(AccessibilityTree.label(of:)) == ["2 working", "1 needs input"])
            #expect(found.compactMap(AccessibilityTree.help(of:)) == ["2 working", "1 needs input"])
            let needs = try #require(found.last)
            AccessibilityTree.press(needs)
            settle(host, describing: "the chip's press") { !opened.isEmpty }
            #expect(opened == [.status(.needsInput)], "pressing a chip opens at its status")
        }
    }

    /// In the folded heading itself, the chips stay buttons of their own beside the heading's words, which keep its
    /// name and fold.
    @Test func aFoldedSectionHeadingKeepsEachChipAButton() {
        AccessibilityTree.with {
            let fold = SectionFold(folds: true, folded: true, counts: counts)
            let label = SectionFoldLabel(title: "Projects", fold: fold, hovering: false, enabled: true, toggle: {}, open: { _ in })
            let buttons = { (nodes: [NSObject]) in nodes.filter { AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue } }
            let chips = { (nodes: [NSObject]) in buttons(nodes).compactMap(AccessibilityTree.label(of:)).filter { $0 != "Projects" } }
            let (window, _, nodes) = hosted(label) { chips($0).count == 2 }
            defer { window.orderOut(nil) }
            #expect(chips(nodes) == ["2 working", "1 needs input"])
            #expect(nodes.contains { AccessibilityTree.label(of: $0) == "Projects" }, "the heading's words keep its name")
        }
    }

    /// The Operator's own chip leads and the finished chip ends, each a button named for what it counts.
    @Test func theOperatorChipAndTheFinishedChipAreButtonsOfTheirOwn() {
        AccessibilityTree.with {
            let chip = OperatorChip(mark: .status(.working), tasks: 3)
            let buttons = { (nodes: [NSObject]) in nodes.filter { AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue } }
            let (window, _, nodes) = hosted(StatusCountChips(counts: [], lead: chip, finished: 1, open: { _ in })) { buttons($0).count == 2 }
            defer { window.orderOut(nil) }
            #expect(buttons(nodes).compactMap(AccessibilityTree.label(of:)) == ["3 tasks, working", "1 finished"])
        }
    }

    /// The OPERATOR heading's signals icon is a button that says its count in words, and its press opens the sheet.
    @Test func theSignalsIconIsAButtonNamedForItsCount() throws {
        var opened = 0
        try AccessibilityTree.with {
            let buttons = { (nodes: [NSObject]) in nodes.filter { AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue } }
            let icon = SectionSignalsButton(section: .operator, count: 3, enabled: true) { opened += 1 }
            let (window, host, nodes) = hosted(icon) { buttons($0).count == 1 }
            defer { window.orderOut(nil) }
            let button = try #require(buttons(nodes).first)
            #expect(AccessibilityTree.label(of: button) == "3 Operator signals")
            AccessibilityTree.press(button)
            settle(host, describing: "the icon's press") { opened > 0 }
            #expect(opened == 1)
        }
    }

    /// The OPERATOR heading's decisions button appears when a native decision waits, opens Review Decisions… on press,
    /// clears immediately on Approve Once, and stays quietly visible when only declined decisions remain.
    @Test func theDecisionsButtonAppearsOpensThePanelAndDisappearsWithDecisions() throws {
        #expect(SectionDecisionsButton.label(waiting: 1, declined: 0) == "1 decision waiting")
        #expect(SectionDecisionsButton.label(waiting: 2, declined: 0) == "2 decisions waiting")
        #expect(SectionDecisionsButton.label(waiting: 2, declined: 1) == "2 decisions waiting")
        #expect(SectionDecisionsButton.label(waiting: 0, declined: 1) == "1 declined decision")
        #expect(SectionDecisionsButton.label(waiting: 0, declined: 2) == "2 declined decisions")
        #expect(SectionDecisionsButton.help(waiting: 2, declined: 0) == "2 decisions waiting. Review Decisions…")
        #expect(SectionDecisionsButton.help(waiting: 2, declined: 1) == "2 decisions waiting, 1 declined. Review Decisions…")
        #expect(SectionDecisionsButton.help(waiting: 0, declined: 1) == "1 declined decision. Review Decisions…")

        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        try controller.workspace.load()
        controller.workspace.mutate { $0.operatorSession = OperatorSession(createdAt: Date()) }
        let decisions = controller.signalController.userDecisions
        controller.signalController.decisionPanel = OperatorDecisionPanelPresenter(decisions: decisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true
        })

        try AccessibilityTree.with {
            let decisionButtons = { (nodes: [NSObject]) in
                nodes.filter {
                    AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue
                        && (AccessibilityTree.label(of: $0)?.contains("decision") == true)
                }
            }
            let host = testHost(SectionHeading(controller: controller, kind: .operator), size: CGSize(width: 360, height: 40))
            let window = testWindow(hosting: host, styleMask: [])
            defer { window.orderOut(nil); controller.signalController.decisionPanel.close() }
            settle(host, for: 0.05)
            #expect(decisionButtons(AccessibilityTree.elements(host)).isEmpty, "hidden while no decisions wait")

            let pending = try decisions.check(.shell(command: "./inspect", directory: "/synthetic", reason: "Check."))
            settle(host, describing: "pending decisions button appears") {
                decisionButtons(AccessibilityTree.elements(host)).compactMap(AccessibilityTree.label(of:)) == ["1 decision waiting"]
            }
            let button = try #require(decisionButtons(AccessibilityTree.elements(host)).first)
            #expect(AccessibilityTree.help(of: button) == "1 decision waiting. Review Decisions…")
            AccessibilityTree.press(button)
            settle(host, describing: "panel opens on click") { decisions.showing }
            #expect(decisions.selected == pending.decision.id)

            // Approve Once clears the waiting badge immediately, before the Operator retries to consume it.
            let presentation = try #require(decisions.presentation(for: pending.decision.id))
            presentation.respond(.approve)
            settle(host, describing: "decisions button hides after Approve Once") {
                decisionButtons(AccessibilityTree.elements(host)).isEmpty
            }

            // A declined decision stays quietly reachable for reconsideration until withdrawn/cleared.
            let second = try decisions.check(.shell(command: "./deploy-dry-run", directory: "/synthetic", reason: "Check."))
            settle(host, describing: "second pending decision appears") {
                decisionButtons(AccessibilityTree.elements(host)).compactMap(AccessibilityTree.label(of:)) == ["1 decision waiting"]
            }
            try #require(decisions.presentation(for: second.decision.id)).respond(.decline)
            settle(host, describing: "declined decision switches to quiet label") {
                decisionButtons(AccessibilityTree.elements(host)).compactMap(AccessibilityTree.label(of:)) == ["1 declined decision"]
            }
            controller.workspace.mutate { $0.operatorSession?.userDecisions.removeAll() }
            settle(host, describing: "decisions button disappears when cleared") {
                decisionButtons(AccessibilityTree.elements(host)).isEmpty
            }
        }
    }

    @Test func withoutAnActionTheStripIsOneLabel() {
        AccessibilityTree.with {
            let label = "2 working, 1 needs input"
            let (window, _, nodes) = hosted(StatusCountChips(counts: counts)) { $0.contains { AccessibilityTree.label(of: $0) == label } }
            defer { window.orderOut(nil) }
            #expect(nodes.contains { AccessibilityTree.label(of: $0) == label })
            #expect(!nodes.contains { AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue })
        }
    }
}
