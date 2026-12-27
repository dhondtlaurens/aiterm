import AppKit
import Observation
import SwiftUI
import AiTermUI
import Testing
@testable import AiTerm
@testable import AiTermTestSupport

/// The stepped panes' frame, driven over a fake form of three steps in a window, by the buttons and
/// keys a person uses: Cancel on every step and Back from the second, Continue until the create, ⌘↩
/// only while the step can advance, nothing but an open list's closing while a create runs, and a
/// background click closing the step's list.
@MainActor
@Suite(.serialized) struct StepNavigationTests {
    @Test func onlyCompletedStepsCanBeClickedOrReachedByTheirNumber() {
        #expect(StepNavigation.canNavigate(from: 3, to: 1, count: 4))
        #expect(StepNavigation.canNavigate(from: 3, to: 2, count: 4))
        #expect(!StepNavigation.canNavigate(from: 3, to: 4, count: 4))
        #expect(!StepNavigation.canNavigate(from: 3, to: 0, count: 4))
    }

    /// VoiceOver reads the steps as one sentence: where you are, of how many, and the step's name.
    @Test func theStepsReadAsOneSentence() {
        #expect(StepNavigation.accessibilityLabel(step: 2, names: ["Task", "Agent", "Prompt"]) == "Step 2 of 3, Agent")
        #expect(StepNavigation.accessibilityLabel(step: 1, names: SignalModel.stepNames) == "Step 1 of 5, Signal")
    }

    @Test func cancelIsOnEveryStepBackFromTheSecondAndThePrimaryCreatesOnTheLast() throws {
        let h = Harness()
        defer { h.close() }
        var seen: [[String]] = []
        for step in 1...3 {
            h.sheet.step = step
            h.settle()
            seen.append(h.buttons().filter { ["Cancel", "Back", "Continue", "Make It"].contains($0) })
        }
        #expect(seen == [["Cancel", "Continue"], ["Cancel", "Back", "Continue"], ["Cancel", "Back", "Make It"]])
    }

    @Test func clickingBackGoesOneStepBack() throws {
        let h = Harness(step: 3)
        defer { h.close() }
        try h.press("Back")
        #expect(h.sheet.step == 2)
        try h.press("Back")
        #expect(h.sheet.step == 1)
    }

    @Test func commandReturnDoesNothingWhileTheStepCannotAdvance() {
        let h = Harness()
        defer { h.close() }
        h.sheet.canAdvance = false
        h.settle()
        h.key("\r", code: 36, [.command])
        #expect(h.sheet.step == 1)
        h.sheet.canAdvance = true
        h.settle()
        h.key("\r", code: 36, [.command])
        #expect(h.sheet.step == 2)
    }

    @Test func aDisabledStepSaysWhyOnlyWhileNoCreateRuns() {
        let h = Harness()
        defer { h.close() }
        h.sheet.whyNot = "Add an agent."
        h.sheet.canAdvance = false
        h.settle()
        #expect(h.texts().contains("Add an agent."))
        h.sheet.canAdvance = true
        h.settle()
        #expect(!h.texts().contains("Add an agent."))
        h.sheet.canAdvance = false
        h.sheet.creating = true
        h.settle()
        #expect(!h.texts().contains("Add an agent."))
    }

    /// Leaving a step closes its lists, every one of them.
    @Test func continuingClosesTheStepsLists() {
        let h = Harness()
        defer { h.close() }
        h.sheet.open = [2, 0, 0]
        h.key("\r", code: 36, [.command])
        #expect(h.sheet.step == 2 && h.sheet.open == [0, 0, 0])
    }

    /// ⎋ closes the step's list first, and with none open hands the keyboard back: the draft stays.
    @Test func escapeClosesTheListAndThenLeaves() {
        let h = Harness(step: 2)
        defer { h.close() }
        h.sheet.open = [0, 1, 0]
        h.settle()
        h.key("\u{1b}", code: 53)
        #expect(h.sheet.open == [0, 0, 0] && h.closes.left == 0)
        h.key("\u{1b}", code: 53)
        #expect(h.closes.left == 1 && h.closes.cancelled == 0 && h.sheet.step == 2)
    }

    /// While a create runs nothing moves the form: ⎋ closes an open list, and Cancel, Back and ⌘1 are refused.
    @Test func whileACreateRunsOnlyAnOpenListCloses() async throws {
        let h = Harness(step: 3)
        defer { h.close() }
        h.sheet.creating = true
        h.sheet.open = [0, 0, 1]
        h.settle()
        h.key("\u{1b}", code: 53)
        #expect(h.sheet.open == [0, 0, 0], "⎋ still closes the list")
        h.key("\u{1b}", code: 53)
        await h.pause()
        #expect(h.closes.cancelled == 0, "⎋ with none open does not cancel")
        try h.press("Cancel")
        await h.pause()
        #expect(h.closes.cancelled == 0, "Cancel is refused")
        try h.press("Back")
        #expect(h.sheet.step == 3, "Back is refused")
        h.key("1", code: 18, [.command])
        #expect(h.sheet.step == 3, "⌘1 is refused")
    }

    @Test func aCreateThatFailsKeepsTheLastStep() async {
        let h = Harness(step: 3)
        defer { h.close() }
        h.key("\r", code: 36, [.command])
        await eventually { h.sheet.creates == 1 }
        await h.pause()
        #expect(h.closes.done == 0 && h.sheet.step == 3)
    }

    @Test func aCreateThatSucceedsClosesTheForm() async {
        let h = Harness(step: 3)
        defer { h.close() }
        h.sheet.createSucceeds = true
        h.key("\r", code: 36, [.command])
        await eventually(describing: "the form to close") { h.closes.done == 1 }
        #expect(h.sheet.creates == 1)
    }

    /// A failure with a fix: the fix beside Cancel, the primary dim until it is done, and Back still working.
    @Test func aFixStandsBesideCancelAndHoldsTheCreate() async throws {
        let h = Harness(step: 3)
        defer { h.close() }
        h.sheet.fixable = true
        h.settle()
        #expect(h.buttons().contains("Create Empty Commit"))
        h.key("\r", code: 36, [.command])
        await h.pause()
        #expect(h.sheet.creates == 0, "the primary waits for the fix")
        try h.press("Back")
        #expect(h.sheet.step == 2)
        h.key("\r", code: 36, [.command])
        h.settle()
        #expect(h.sheet.step == 3, "Continue works on the steps before it")
        h.sheet.fixSucceeds = false
        try h.press("Create Empty Commit")
        await eventually { h.sheet.fixes == 1 }
        #expect(h.closes.done == 0)
        h.sheet.fixSucceeds = true
        try h.press("Create Empty Commit")
        await eventually(describing: "the form to close") { h.closes.done == 1 }
    }

    /// The fix changes the repository, so it waits, as the create it stopped does, for what every step needs; and it closes
    /// an open list, whose rows could still change what is being created.
    @Test func aFixWaitsForEveryStepAndClosesTheList() async throws {
        let h = Harness(step: 2)
        defer { h.close() }
        h.sheet.fixable = true
        h.sheet.canAdvance = false
        h.sheet.open = [0, 1, 0]
        h.settle()
        try h.press("Create Empty Commit")
        await h.pause()
        #expect(h.sheet.fixes == 0 && h.sheet.open == [0, 1, 0])
        h.sheet.canAdvance = true
        h.settle()
        try h.press("Create Empty Commit")
        await eventually { h.sheet.fixes == 1 }
        #expect(h.sheet.open == [0, 0, 0])
    }

    /// A fix that asks something first waits for its answer, and the create it stopped waits with it.
    @Test func aFixWaitsForWhatItAsks() async throws {
        let h = Harness(step: 3)
        defer { h.close() }
        h.sheet.fixable = true; h.sheet.fixReady = false
        h.settle()
        try h.press("Create Empty Commit")
        h.key("\r", code: 36, [.command])
        await h.pause()
        #expect(h.sheet.fixes == 0 && h.sheet.creates == 0)
        h.sheet.fixReady = true
        h.settle()
        try h.press("Create Empty Commit")
        await eventually { h.sheet.fixes == 1 }
    }

    @Test func aBackgroundClickClosesTheCurrentStepsList() throws {
        let h = Harness(step: 2)
        defer { h.close() }
        h.sheet.open = [1, 1, 0]
        h.settle()
        try h.clickBackground()
        #expect(h.sheet.open == [1, 0, 0], "the second step's list, not the first's")
        // The bare ground of the step's card is the form's ground too.
        h.sheet.open = [1, 1, 0]
        h.settle()
        try h.clickBackground(down: Pane.header + Space.margin + Space.base)
        #expect(h.sheet.open == [1, 0, 0])
    }
}

/// Three steps whose lists are counted, and a create that answers `createSucceeds`.
@MainActor @Observable private final class FakeSheet {
    var step = 1
    var canAdvance = true
    var whyNot: String?
    var creating = false
    var createSucceeds = false
    var creates = 0
    var fixable = false
    var fixSucceeds = false
    var fixReady = true
    var fixes = 0
    var fix: FooterFix? { fixable ? FooterFix(title: "Create Empty Commit", help: "", isReady: fixReady) { self.fixes += 1; return self.fixSucceeds } : nil }
    /// How many lists each step has open.
    var open = [0, 0, 0]

    func closeList(_ step: Int) -> Bool {
        guard open[step - 1] > 0 else { return false }
        open[step - 1] -= 1
        return true
    }

    func create() async -> Bool {
        creates += 1
        return createSucceeds
    }
}

private struct FakeSheetView: View {
    @Bindable var sheet: FakeSheet
    var body: some View {
        SteppedPane(title: "Fake",
                    steps: (1...3).map { number in
                        Step(name: "Step \(number)", canAdvance: sheet.canAdvance, whyNot: sheet.whyNot, closeList: { sheet.closeList(number) },
                             hasFollowing: number == 3)
                    },
                    step: $sheet.step, createLabel: "Make It", creating: sheet.creating, fix: sheet.fix, create: sheet.create) {
            FormCard { Text("Content of step \(sheet.step)") }
        } following: {
            Text("What it makes")
        } notices: {
            EmptyView()
        }
    }
}

/// How the form was asked to close.
@MainActor private final class Closes { var cancelled = 0, done = 0, left = 0 }

/// The fake form in a window of its own, closing as the pane window has its drafts close.
@MainActor private final class Harness {
    let sheet: FakeSheet
    let closes = Closes()
    private let window: NSWindow
    private let content: NSView

    init(step: Int = 1) {
        let sheet = FakeSheet(), closes = closes
        sheet.step = step
        let close = FormClose(cancel: { closes.cancelled += 1 }, done: { closes.done += 1 }, leave: { closes.left += 1 })
        content = testHost(FakeSheetView(sheet: sheet).environment(\.formClose, close), size: CGSize(width: 1080, height: 700))
        window = testWindow(hosting: content, styleMask: [])
        self.sheet = sheet
        content.layoutSubtreeIfNeeded()
        settle()
    }

    func close() { window.orderOut(nil) }

    func settle() { AiTermTestSupport.settle(content) }

    /// A main-actor turn or two, so a dismiss sent after an event would have landed.
    func pause() async {
        for _ in 0..<5 {
            await Task.yield()
            settle()
        }
    }

    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        let event = keyDown(characters, code: code, modifiers: modifiers, in: window)!
        _ = window.performKeyEquivalent(with: event)
        settle()
    }

    /// The labels of the form's buttons, as AppKit's accessibility tree reads them.
    func buttons() -> [String] { AccessibilityTree.with { buttonNodes().compactMap(AccessibilityTree.label) } }

    func texts() -> [String] {
        AccessibilityTree.with {
            AccessibilityTree.elements(content).filter { AccessibilityTree.role(of: $0) == NSAccessibility.Role.staticText.rawValue }
                .compactMap { AccessibilityTree.value(.value, getter: "accessibilityValue", of: $0) as? String }
        }
    }

    /// The button labelled `label`, pressed as VoiceOver or a click would.
    func press(_ label: String) throws {
        try AccessibilityTree.with {
            AccessibilityTree.press(try #require(buttonNodes().first { AccessibilityTree.label(of: $0) == label }))
        }
        settle()
    }

    /// A click on the form's ground above its step's name, where no control is.
    func clickBackground(down: CGFloat = 4) throws {
        let point = NSPoint(x: content.bounds.midX, y: content.isFlipped ? down : content.bounds.maxY - down)
        let location = content.convert(point, to: nil)
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                        clickCount: 1, pressure: pressure))
            window.sendEvent(event)
        }
        settle()
    }

    private func buttonNodes() -> [NSObject] {
        AccessibilityTree.elements(content).filter { AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue }
    }
}
