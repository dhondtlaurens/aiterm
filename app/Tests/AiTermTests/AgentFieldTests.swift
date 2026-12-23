import AppKit
import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm
@testable import AiTermTestSupport

/// The agent picker behind its field, in New Signal: what the field says, and how the picker opens over the form,
/// takes the keyboard and gives it back.
@MainActor @Suite(.serialized, .blocking) struct AgentFieldTests {
    private func hosted(_ model: SignalModel, height: CGFloat = 760, leave: @escaping @MainActor () -> Void = {}) -> (NSView, NSWindow) {
        model.step = SignalModel.agentsStep
        let close = FormClose(cancel: {}, done: {}, leave: leave)
        let host = testHost(SignalSheet(model: model).environment(\.formClose, close), size: CGSize(width: 1080, height: height))
        let window = testWindow(hosting: host, styleMask: [])
        settle(host)
        return (host, window)
    }

    private func nodes(_ host: NSView, _ matches: (NSObject) -> Bool) -> [NSObject] {
        AccessibilityTree.with { AccessibilityTree.elements(host).filter(matches) }
    }
    private func isOpen(_ host: NSView) -> Bool { !nodes(host) { AccessibilityTree.label(of: $0) == "Model" }.isEmpty }
    private func openFirst(_ host: NSView) throws {
        let field = try #require(nodes(host) { AccessibilityTree.label(of: $0) == "Agent" }.first)
        AccessibilityTree.with { AccessibilityTree.press(field) }
        settle(host)
    }
    private func escape(_ window: NSWindow, _ host: NSView) {
        _ = window.performKeyEquivalent(with: keyDown("\u{1b}", code: 53, in: window)!)
        settle(host)
    }

    private func picker(agents: [AgentKind], model: String = "opus", reasoning: String? = nil) -> AgentPicker {
        AgentPicker(agents: agents, agent: .claude, models: [AgentModel(id: "opus", label: "Opus 5.5", detail: nil, efforts: ["low", "high"], defaultEffort: "high")],
                    model: model, reasoning: .constant(reasoning), noModels: "Loading models…", selectAgent: { _ in }, selectModel: { _ in })
    }

    @Test func theFieldSaysTheWholeChoice() {
        #expect(picker(agents: [.claude]).choice == "Opus 5.5 · High")
        #expect(picker(agents: [.claude]).spoken == "Claude Code, Opus 5.5, High")
        #expect(picker(agents: []).spoken == "Opus 5.5, High", "where the agent is given, it is not said again")
        #expect(picker(agents: [.claude], model: "gone").choice == "Unavailable: gone")
    }

    /// ⎋ closes the picker first, then leaves the form: the picker is the step's open list.
    @Test func escapeClosesThePickerBeforeItLeavesTheForm() throws {
        var left = 0
        let (host, window) = hosted(SignalSnapshots.model(.jira), leave: { left += 1 })
        defer { window.orderOut(nil) }
        #expect(!isOpen(host))
        try openFirst(host)
        #expect(isOpen(host))
        escape(window, host)
        #expect(!isOpen(host) && left == 0)
        escape(window, host)
        #expect(left == 1)
    }

    /// A click elsewhere closes the picker and does nothing else, as with a menu.
    @Test func aClickElsewhereOnlyClosesIt() throws {
        let model = SignalSnapshots.model(.jira), (host, window) = hosted(model)
        defer { window.orderOut(nil) }
        try openFirst(host)
        let point = host.convert(NSPoint(x: host.bounds.midX, y: host.isFlipped ? host.bounds.maxY - 140 : 140), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        settle(host)
        #expect(!isOpen(host) && model.step == SignalModel.agentsStep)
    }

    /// A long catalogue in a short window scrolls inside the picker, with the reasoning under it still in reach.
    @Test func aLongCatalogueScrollsAndKeepsTheReasoningInView() throws {
        let models = (1...30).map { AgentModel(id: "m\($0)", label: "Model \($0)", detail: nil, efforts: ["low", "high"], defaultEffort: "high") }
        let choice = AgentChoice(agent: .claude, model: "m28", reasoning: "high")
        let model = SignalModel(projects: [], context: SignalContext(models: [.claude: models], defaults: [.claude: choice]), save: { _ in })
        let (host, window) = hosted(model, height: 640)
        defer { window.orderOut(nil) }
        try openFirst(host)
        #expect(isOpen(host))
        let scroll = try #require(host.descendants(NSScrollView.self).first { ($0.documentView?.frame.height ?? 0) >= 30 * Size.control })
        let shown = scroll.convert(scroll.bounds, to: host)
        #expect(shown.minY >= 0 && shown.maxY + Size.control < host.bounds.height, "\(shown)")
        #expect(scroll.documentVisibleRect.minY > 0, "the chosen model is scrolled into view")
        #expect(shown.height >= 4 * Size.control)
    }

    /// Older models unfolded in a window with no room for all of them stay unfolded, though the picker is drawn anew to
    /// scroll them, and the keyboard is still in the list.
    @Test func olderModelsStayUnfoldedWhereTheyHaveToScroll() throws {
        let models = (1...15).map { AgentModel(id: "m\($0)", label: "Model \($0)", detail: nil, efforts: ["low", "high"], defaultEffort: "high", isOlder: $0 > 4) }
        var picked: String?
        let picker = AgentPicker(agents: AgentKind.allCases, agent: .claude, models: models, model: "m4", reasoning: .constant("high"),
                                 selectAgent: { _ in }, selectModel: { picked = $0.id })
        let form = VStack { AgentField(picker: picker, isOpen: .constant(true)); Spacer() }.padding(Space.margin).fieldListHost()
        let host = testHost(form, size: CGSize(width: 700, height: 480)), window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host)
        func button(_ label: String) -> NSObject? { nodes(host) { AccessibilityTree.label(of: $0) == label && AccessibilityTree.role(of: $0) == "AXButton" }.first }
        #expect(button("Model 15") == nil)
        AccessibilityTree.with { AccessibilityTree.press(button("11 older models") ?? NSObject()) }
        settle(host, for: 0.2)
        #expect(button("Model 15") != nil && button("11 older models") != nil)
        press(125, NSDownArrowFunctionKey, window, host)
        #expect(picked == "m5", "↓ from the last current one")
    }

    /// A long catalogue opening above its field shrinks, and still stands on the field it opened from.
    @Test func aShrunkListOpeningAboveStandsOnItsField() throws {
        let models = (1...30).map { AgentModel(id: "m\($0)", label: "Model \($0)", detail: nil, efforts: ["low", "high"], defaultEffort: "high") }
        let picker = AgentPicker(agents: [], agent: .claude, models: models, model: "m1", reasoning: .constant("high"), selectAgent: { _ in }, selectModel: { _ in })
        let form = VStack { Spacer(); AgentField(picker: picker, isOpen: .constant(true)) }.padding(Space.margin).fieldListHost()
        let host = testHost(form, size: CGSize(width: 700, height: 560))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host)
        func frame(_ label: String) throws -> CGRect {
            try #require(AccessibilityTree.with { AccessibilityTree.elements(host).filter { AccessibilityTree.label(of: $0) == label }.compactMap(AccessibilityTree.frame(of:)).last })
        }
        let high = try frame("High"), pane = window.convertToScreen(host.convert(host.bounds, to: nil))
        // The reasoning is the picker's last row: its own padding, the gap and the field are under it.
        #expect(high.minY - pane.minY < Space.margin + Size.control + Space.tight + Space.block + Size.control, "\(high) in \(pane)")
        #expect(high.minY - pane.minY > Space.margin + Size.control)
    }

    private func press(_ code: UInt16, _ key: Int, _ window: NSWindow, _ host: NSView) {
        window.sendEvent(keyDown(String(UnicodeScalar(key)!), code: code, modifiers: [.numericPad, .function], in: window)!)
        settle(host)
    }

    /// The picker takes the keyboard as it opens, the arrows move the agent, and ⎋ gives the keyboard back to the field,
    /// where Space opens it again.
    @Test func theArrowsMoveTheChoiceAndTheFieldGetsTheKeyboardBack() throws {
        let model = SignalSnapshots.model(.jira), (host, window) = hosted(model)
        defer { window.orderOut(nil) }
        let before = try #require(model.agentRows.first?.choice.agent), offered = AgentKind.allCases.filter(model.offeredAgents.contains)
        try openFirst(host)
        let left = offered.first == before
        press(left ? 124 : 123, left ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey, window, host)
        let after = try #require(model.agentRows.first?.choice.agent)
        #expect(after != before && isOpen(host))
        escape(window, host)
        #expect(!isOpen(host))
        window.sendEvent(keyDown(" ", code: 49, in: window)!)
        settle(host)
        #expect(isOpen(host))
    }

    /// The model it is on can be picked, which makes a default only shown the person's own; one no longer offered cannot.
    @Test func theModelShownCanBePicked() throws {
        let offered = AgentModel(id: "opus", label: "Opus", detail: nil, efforts: [], defaultEffort: nil)
        for (shown, picks) in [("opus", ["opus"]), ("gone", [])] {
            var picked: [String] = []
            let picker = AgentPicker(agents: [], agent: .claude, models: [offered], model: shown, reasoning: .constant(nil),
                                     selectAgent: { _ in }, selectModel: { picked.append($0.id) })
            let host = testHost(picker, size: CGSize(width: 700, height: 200))
            let window = testWindow(hosting: host, styleMask: [])
            defer { window.orderOut(nil) }
            settle(host)
            let row = try #require(nodes(host) { AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue }.first)
            AccessibilityTree.with { AccessibilityTree.press(row) }
            settle(host)
            #expect(picked == picks, "\(shown)")
        }
    }

    @MainActor @Observable fileprivate final class Choice { var model = "m1" }
    /// The models in the open, in a step's own scroll, with the keyboard.
    private struct OpenModels: View {
        let choice: Choice
        var body: some View {
            PaneScroll(axis: .vertical) {
                AgentPicker(agents: [], agent: .claude,
                            models: (1...30).map { AgentModel(id: "m\($0)", label: "Model \($0)", detail: nil, efforts: [], defaultEffort: nil) },
                            model: choice.model, reasoning: .constant(nil), selectAgent: { _ in }, selectModel: { choice.model = $0.id })
                    .modelRow(takesFocus: true, older: .constant(OlderModels()))
            }
        }
    }

    /// In the open every model is in view, so the step scrolls with the keyboard's choice, both ways.
    @Test func theStepFollowsTheModelTheArrowsMoveTo() throws {
        let choice = Choice(), host = testHost(OpenModels(choice: choice), size: CGSize(width: 700, height: 300))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host)
        let scroll = try #require(host.firstDescendant(NSScrollView.self))
        for _ in 0..<24 { press(125, NSDownArrowFunctionKey, window, host) }
        #expect(choice.model == "m25" && scroll.documentVisibleRect.minY > 0, "\(choice.model) at \(scroll.documentVisibleRect)")
        for _ in 0..<24 { press(126, NSUpArrowFunctionKey, window, host) }
        #expect(choice.model == "m1" && scroll.documentVisibleRect.minY <= Size.control)
    }
}
