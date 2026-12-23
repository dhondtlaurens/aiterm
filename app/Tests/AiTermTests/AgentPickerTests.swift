import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm
@testable import AiTermTestSupport

/// What the one agent picker says in each state its callers can hand it.
@MainActor struct AgentPickerTests {
    private static let opus = AgentModel(id: "opus", label: "Opus", detail: "For complex work", efforts: ["low", "high"], defaultEffort: "high")
    private static let plain = AgentModel(id: "plain", label: "Plain", detail: nil, efforts: [], defaultEffort: nil)

    private func picker(_ models: [AgentModel], model: String, reasoning: String? = nil, unverified: Bool = false) -> AgentPicker {
        AgentPicker(agents: [.claude], agent: .claude, models: models, model: model, reasoning: .constant(reasoning),
                    unverified: unverified, selectAgent: { _ in }, selectModel: { _ in })
    }

    @Test func aModelOnOfferIsPickedWithItsOwnReasoning() {
        let picker = picker([Self.opus, Self.plain], model: "opus")
        #expect(picker.modelChoices == [Self.opus, Self.plain])
        #expect(picker.effort == "high", "the model's default until one is picked")
        #expect(self.picker([Self.opus], model: "opus", reasoning: "low").effort == "low")
        #expect(self.picker([Self.opus], model: "opus", reasoning: "gone").effort == "high")
    }

    @Test func aModelWithoutLevelsShowsNoReasoning() {
        #expect(picker([Self.plain], model: "plain", reasoning: "high").effort == nil)
    }

    /// A picked model that is gone leads the list as Unavailable, so it is never silently another one.
    @Test func aModelThatIsGoneStaysInViewAsUnavailable() {
        let picker = picker([Self.opus], model: "retired", reasoning: "high")
        #expect(picker.modelChoices.map(\.label) == ["Unavailable: retired", "Opus"])
        #expect(picker.effort == nil)
    }

    /// While the catalogue is unread nothing says the model is gone, and its reasoning is kept.
    @Test func anUnverifiedModelIsShownAsItWasSaved() {
        let picker = picker([], model: "opus", reasoning: "high", unverified: true)
        #expect(picker.modelChoices.map(\.label) == ["opus"])
        #expect(picker.effort == "high")
    }

    @Test func nothingPickedAndNothingOfferedListsNothing() {
        #expect(picker([], model: "").modelChoices.isEmpty)
    }

    // MARK: current and older models

    private static func model(_ id: String, older: Bool = false) -> AgentModel {
        AgentModel(id: id, label: id, detail: nil, efforts: [], defaultEffort: nil, isOlder: older)
    }
    private static let both = [model("a"), model("b"), model("old1", older: true), model("old2", older: true)]

    @Test func olderModelsStandBehindACount() {
        let folded = ModelFold(Self.both, chosen: "a", isOpen: false)
        #expect(folded.shown.map(\.id) == ["a", "b"] && folded.row == 2 && folded.title == "2 older models")
        let open = ModelFold(Self.both, chosen: "a", isOpen: true)
        #expect(open.shown.map(\.id) == ["a", "b", "old1", "old2"] && open.row == 2)
    }

    @Test func aChosenOlderModelStaysInSightOverTheFold() {
        let fold = ModelFold(Self.both, chosen: "old2", isOpen: false)
        #expect(fold.shown.map(\.id) == ["a", "b", "old2"] && fold.row == 3)
    }

    @Test func oneSortOfModelIsNotFolded() {
        #expect(ModelFold([Self.model("a")], chosen: "a", isOpen: false).row == nil)
        let old = ModelFold([Self.model("x", older: true)], chosen: "", isOpen: false)
        #expect(old.row == nil && old.shown.count == 1)
    }

    /// The real list: the fold opens on a click, an older model is picked, and folded again it stays while the arrows
    /// pass the hidden ones.
    @Test func theListFoldsAroundAnOlderChoice() {
        AccessibilityTree.with {
            let picks = Picks()
            let host = NSHostingView(rootView: PickHarness(picks: picks, models: Self.both).frame(width: 480))
            host.frame.size = host.fittingSize
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            @MainActor func labels() -> [String] {
                settle(host)
                return AccessibilityTree.elements(host).filter { AccessibilityTree.role(of: $0) == "AXButton" }.compactMap { AccessibilityTree.label(of: $0) }
            }
            @MainActor func press(_ label: String) {
                settle(host)
                let row = AccessibilityTree.elements(host).first { AccessibilityTree.label(of: $0) == label && AccessibilityTree.role(of: $0) == "AXButton" }
                if let row { AccessibilityTree.press(row) } else { Issue.record("no row \(label)") }
            }
            #expect(!labels().contains("old1") && labels().contains("2 older models"))
            press("2 older models")
            #expect(labels().contains("old1"))
            press("old2")
            #expect(picks.model == "old2")
            press("2 older models")
            #expect(labels().contains("old2") && !labels().contains("old1"))
            // Its keyboard: up from the older one to the last recent, and down past the hidden one.
            window.makeKeyAndOrderFront(nil)
            @MainActor func arrow(_ code: UInt16, _ key: Int) {
                settle(host)
                window.sendEvent(keyDown(String(UnicodeScalar(key)!), code: code, modifiers: [.numericPad, .function], in: window)!)
                settle(host)
            }
            window.selectNextKeyView(nil)
            arrow(126, NSUpArrowFunctionKey)
            #expect(picks.model == "b")
            arrow(125, NSDownArrowFunctionKey)
            #expect(picks.model == "b", "folded and not the choice, the older ones are passed")
        }
    }
}

@MainActor @Observable private final class Picks { var model = "a" }

private struct PickHarness: View {
    let picks: Picks
    let models: [AgentModel]
    var body: some View {
        AgentPicker(agents: [], agent: .claude, models: models, model: picks.model, reasoning: .constant(nil),
                    selectAgent: { _ in }, selectModel: { picks.model = $0.id })
    }
}
