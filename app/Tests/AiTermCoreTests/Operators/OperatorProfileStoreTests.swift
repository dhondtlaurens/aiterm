import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

/// Settings › Operator's one profile, kept as JSON under `operator.profile`.
@Suite struct OperatorProfileStoreTests {
    @Test func firstLoadUsesClaudesDefaultAndTheStandardOracle() {
        let profile = OperatorProfileStore.load(ScratchDefaults.make(), operatorDefault: (model: "claude-opus-5-5", reasoning: "high"))
        #expect(profile.model == "claude-opus-5-5")
        #expect(profile.reasoning == "high")
        #expect(profile.oracle == .standard)
        #expect(profile.instructions == "")
    }

    @Test func theStandardOracleIsCodexOnAstraAtMedium() {
        #expect(OracleSetting.standard == OracleSetting(isOn: true, agent: .codex, model: "gpt-6-astra", reasoning: "medium"))
    }

    @Test func oldAutonomyKeysDoNotSurviveTheNextProfileSave() throws {
        let defaults = ScratchDefaults.make()
        let old = Data(#"{"model":"opus","reasoning":"high","slices":{"jira":true,"merge":true,"review":true},"oracle":{"isOn":false,"agent":"codex","model":"gpt-6-astra","reasoning":"medium"},"instructions":"Keep draft requests."}"#.utf8)
        defaults.set(old, forKey: "operator.profile")
        let profile = OperatorProfileStore.load(defaults, operatorDefault: (model: "opus", reasoning: "high"))
        #expect(profile.instructions == "Keep draft requests.")
        OperatorProfileStore.save(profile, defaults)
        let object = try JSONDecoder().decode(JSONValue.self, from: #require(defaults.data(forKey: "operator.profile")))
        #expect(object["slices"] == nil)
    }

    @Test func saveThenLoadRoundTrips() throws {
        let defaults = ScratchDefaults.make()
        let profile = OperatorProfile(model: "claude-sonnet-5", reasoning: nil,
                                      oracle: OracleSetting(isOn: false, agent: .claude, model: "claude-opus-5-5", reasoning: "low"),
                                      instructions: "Run the linter before you accept.")
        OperatorProfileStore.save(profile, defaults)
        #expect(OperatorProfileStore.load(defaults, operatorDefault: (model: "claude-opus-5-5", reasoning: "high")) == profile)
        #expect(defaults.data(forKey: "operator.profile") != nil, "kept as JSON under operator.profile")
    }

    /// What is saved but cannot be read starts over from the defaults, rather than blocking the Operator.
    @Test func anUnreadableProfileLoadsTheDefaults() {
        let defaults = ScratchDefaults.make()
        defaults.set(Data("not json".utf8), forKey: "operator.profile")
        let profile = OperatorProfileStore.load(defaults, operatorDefault: (model: "claude-opus-5-5", reasoning: nil))
        #expect(profile == OperatorProfile(model: "claude-opus-5-5", reasoning: nil))
    }

    /// Claude's default from Settings › Agents, else the catalogue's first model, else Claude's own alias.
    @Test func claudesDefaultComesFromSettingsThenTheCatalogue() {
        let models = [AgentModel(id: "claude-opus-5-5", label: "Opus 5.5", detail: nil, efforts: ["low", "high"], defaultEffort: "high"),
                      AgentModel(id: "claude-sonnet-5", label: "Sonnet 5", detail: nil, efforts: ["low", "medium"], defaultEffort: "medium")]
        let fromCatalogue = OperatorProfileStore.operatorDefault(models: models, defaults: ScratchDefaults.make())
        #expect(fromCatalogue.model == "claude-opus-5-5" && fromCatalogue.reasoning == "high")
        let none = OperatorProfileStore.operatorDefault(models: [], defaults: ScratchDefaults.make())
        #expect(none.model == "opus" && none.reasoning == "high")
        let defaults = ScratchDefaults.make()
        ModelSettings.save(ModelPreference(model: "claude-sonnet-5", reasoning: "low"), for: .claude, defaults: defaults)
        let saved = OperatorProfileStore.operatorDefault(models: models, defaults: defaults)
        #expect(saved.model == "claude-sonnet-5" && saved.reasoning == "low")
    }

    /// The first profile's Oracle is on only with Codex installed; a saved choice wins over that.
    @Test func firstRunOracleNeedsCodexButSavedPreferenceWins() throws {
        let defaults = ScratchDefaults.make()
        let first = OperatorProfileStore.load(defaults, operatorDefault: ("opus", nil), installed: [.claude])
        #expect(!first.oracle.isOn)
        var chosen = first
        chosen.oracle.isOn = true
        OperatorProfileStore.save(chosen, defaults)
        #expect(OperatorProfileStore.load(defaults, operatorDefault: ("opus", nil), installed: [.claude]).oracle.isOn)
    }

    @Test func legacyUserDefaultsWithoutAgentDecodeAsDefaultOperatorAndCodexRoundTrips() throws {
        let defaults = ScratchDefaults.make()
        let legacy = Data(#"{"model":"claude-opus-5-5","reasoning":"high","oracle":{"isOn":true,"agent":"codex","model":"gpt-6-astra","reasoning":"medium"},"instructions":"Keep it brief."}"#.utf8)
        defaults.set(legacy, forKey: "operator.profile")
        let migrated = OperatorProfileStore.load(defaults, operatorDefault: (model: "opus", reasoning: "high"))
        #expect(migrated.agent == AgentKind.operatorAgent && migrated.model == "claude-opus-5-5")

        let codexProfile = OperatorProfile(agent: .codex, model: "gpt-6-astra", reasoning: "medium",
                                           oracle: OracleSetting(isOn: true, agent: .claude, model: "claude-opus-5-5", reasoning: "high"),
                                           instructions: "Use repo scripts.")
        OperatorProfileStore.save(codexProfile, defaults)
        #expect(OperatorProfileStore.load(defaults, operatorDefault: (model: "opus", reasoning: "high")) == codexProfile)

        let codexModels = [AgentModel(id: "gpt-6-astra", label: "Astra", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "medium")]
        let codexDefault = OperatorProfileStore.operatorDefault(for: .codex, models: codexModels, defaults: ScratchDefaults.make())
        #expect(codexDefault.model == "gpt-6-astra" && codexDefault.reasoning == "medium")
    }
}
