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
}
