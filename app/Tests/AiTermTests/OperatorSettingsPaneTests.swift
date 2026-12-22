import SwiftUI
import Testing
import Foundation
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// Settings › Operator: its agent, its autonomy, the Oracle and its instructions, staged in
/// `OperatorSettingsModel` and written by the sheet's Save through `OperatorProfileStore.save`.
@MainActor struct OperatorSettingsPaneTests {
    nonisolated static let opus = AgentModel(id: "claude-opus-5-5", label: "Opus 5.5", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "high")
    nonisolated static let sonnet = AgentModel(id: "claude-sonnet-5", label: "Sonnet 5", detail: nil, efforts: [], defaultEffort: nil)
    nonisolated static let astra = AgentModel(id: "gpt-6-astra", label: "gpt-6-astra", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "medium")
    nonisolated static let mini = AgentModel(id: "gpt-6-mini", label: "gpt-6-mini", detail: nil, efforts: ["low", "high"], defaultEffort: "low")
    nonisolated static let sol = AgentModel(id: "openai-codex/gpt-5.6-sol", label: "openai-codex / gpt-5.6-sol", detail: nil,
                                            efforts: AgentKind.pi.harness.efforts(for: nil), defaultEffort: "medium")

    /// A model over `defaults`, as Settings makes it: the saved profile loaded from them, Claude's and
    /// Codex's catalogues, and Save writing back to them. Claude's default is read from them as
    /// `OperatorSettingsModel.live` reads it: Settings › Agents' pick, else Opus 5.5 at high.
    private func settings(_ defaults: UserDefaults, installed: Set<AgentKind> = Set(AgentKind.allCases)) -> OperatorSettingsModel {
        // UserDefaults is thread-safe, though not marked Sendable.
        nonisolated(unsafe) let defaults = defaults
        return OperatorSettingsModel(installed: { installed }, load: {
            let claude = OperatorProfileStore.operatorDefault(models: [Self.opus, Self.sonnet], defaults: defaults)
            return OperatorSettingsModel.Loaded(
                profile: OperatorProfileStore.load(defaults, operatorDefault: claude, installed: installed),
                models: [.claude: [Self.opus, Self.sonnet], .codex: [Self.mini, Self.astra], .pi: [Self.sol]],
                agentDefaults: [.claude: ModelPreference(model: claude.model, reasoning: claude.reasoning),
                                .codex: ModelPreference(model: "gpt-6-mini", reasoning: "low"),
                                .pi: ModelPreference(model: "openai-codex/gpt-5.6-sol", reasoning: "medium")],
                skills: [])
        }, save: { OperatorProfileStore.save($0, defaults) },
           isSaved: { OperatorProfileStore.saved(defaults) != nil },
           operatorDefault: { agent, models in
               let chosen = OperatorProfileStore.operatorDefault(for: agent, models: models, defaults: defaults)
               return ModelPreference(model: chosen.model, reasoning: chosen.reasoning)
           })
    }

    /// Counts `OperatorProfileStore.didSave` posted for `defaults` while it is held.
    private final class SaveCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var posted = 0
        private var token: (any NSObjectProtocol)?
        var count: Int { lock.withLock { posted } }
        init(_ defaults: UserDefaults) {
            token = NotificationCenter.default.addObserver(forName: OperatorProfileStore.didSave, object: defaults, queue: nil) { [weak self] _ in
                self?.add()
            }
        }
        private func add() { lock.withLock { posted += 1 } }
        deinit { token.map(NotificationCenter.default.removeObserver) }
    }

    /// A model already loaded with `profile`, over `installed` agents and the catalogues given.
    private func loaded(_ profile: OperatorProfile, installed: Set<AgentKind>,
                        models: [AgentKind: [AgentModel]] = [.claude: [Self.opus], .codex: [Self.astra]],
                        agentDefaults: [AgentKind: ModelPreference] = [:],
                        into defaults: UserDefaults = ScratchDefaults.make()) -> OperatorSettingsModel {
        nonisolated(unsafe) let defaults = defaults
        let settings = OperatorSettingsModel(installed: { installed }, load: { fatalError("handed in") },
                                             save: { OperatorProfileStore.save($0, defaults) })
        settings.received(.init(profile: profile, models: models, agentDefaults: agentDefaults, skills: []))
        return settings
    }

    private func saved(_ defaults: UserDefaults) -> OperatorProfile {
        OperatorProfileStore.load(defaults, operatorDefault: (model: "unsaved", reasoning: nil))
    }

    @Test(arguments: [false, true])
    func savingTheVisibleUnchangedOffChoiceCreatesAReadableProfile(unreadable: Bool) async {
        let defaults = ScratchDefaults.make()
        if unreadable { defaults.set(Data("unreadable".utf8), forKey: "operator.profile") }
        let settings = settings(defaults, installed: [.claude])
        await settings.load()
        #expect(!settings.oracle.isOn && OperatorProfileStore.saved(defaults) == nil)
        settings.save()
        #expect(OperatorProfileStore.saved(defaults) == nil, "An unrelated Settings tab does not confirm the preloaded off choice.")
        settings.save(confirmOracleOff: true)
        #expect(OperatorProfileStore.saved(defaults) == settings.profile)
        #expect(OperatorProfileStore.oracleRevision(defaults) == 1)
    }

    /// Confirming the Oracle off records a choice no profile holds yet. Once a profile is saved,
    /// an unchanged Save from the Operator tab writes nothing: each write posts `didSave`, which
    /// wakes the Operator and invalidates the decisions it is waiting on.
    @Test func confirmingTheOracleOffWritesOnlyTheFirstTime() async {
        let defaults = ScratchDefaults.make()
        let posts = SaveCounter(defaults)
        let first = settings(defaults, installed: [.claude])
        await first.load()
        #expect(!first.oracle.isOn && OperatorProfileStore.saved(defaults) == nil)
        first.save(confirmOracleOff: true)
        #expect(OperatorProfileStore.saved(defaults) == first.profile && posts.count == 1, "the first confirmation writes")
        first.save(confirmOracleOff: true)
        #expect(posts.count == 1, "a second unchanged Save in the same sheet writes nothing")

        let reopened = settings(defaults, installed: [.claude])
        await reopened.load()
        reopened.save(confirmOracleOff: true)
        #expect(posts.count == 1, "nor does an unchanged Save after Settings opens again")
        reopened.instructions = "Ask before merging."
        reopened.save(confirmOracleOff: true)
        #expect(posts.count == 2 && saved(defaults).instructions == "Ask before merging.", "a change still writes")
    }

    /// An unsaved profile follows Claude's default in Settings › Agents, so the Save that first
    /// writes it takes that default as it is when saving, not as it was when Settings opened.
    @Test func theFirstWriteOfAnUnsavedProfileTakesClaudesCurrentDefault() async {
        let defaults = ScratchDefaults.make()
        let settings = settings(defaults, installed: [.claude])
        await settings.load()
        #expect(settings.model == "claude-opus-5-5")
        ModelSettings.save(ModelPreference(model: "claude-sonnet-5", reasoning: nil), for: .claude, defaults: defaults)
        settings.save(confirmOracleOff: true)
        #expect(saved(defaults).model == "claude-sonnet-5" && saved(defaults).reasoning == nil)
        #expect(!saved(defaults).oracle.isOn)

        // A model picked on the Operator tab is the person's, whatever the default.
        let picked = ScratchDefaults.make()
        let choosing = self.settings(picked, installed: [.claude])
        await choosing.load()
        choosing.select(reasoning: "low")
        ModelSettings.save(ModelPreference(model: "claude-sonnet-5", reasoning: nil), for: .claude, defaults: picked)
        choosing.save()
        #expect(saved(picked).model == "claude-opus-5-5" && saved(picked).reasoning == "low")
    }

    /// One Save that confirms the Oracle off and picks a new Claude default in Settings › Agents
    /// writes the agents' defaults first, so the Operator's first profile carries the new default.
    @Test func settingsSavesTheAgentsDefaultsBeforeTheOperatorsProfile() async {
        let defaults = ScratchDefaults.make()
        let harness = HarnessSettingsModel(service: TwoClaudeModels(), rememberedModels: { [:] }, defaults: defaults)
        await harness.load([.claude])
        let operatorSettings = settings(defaults, installed: [.claude])
        await operatorSettings.load()
        #expect(operatorSettings.model == "claude-opus-5-5" && !operatorSettings.oracle.isOn)
        harness.select(Self.sonnet, for: .claude)
        let view = SettingsView(jiraConfig: nil, gitLabConfig: nil, harnessModel: harness,
                                itermConnection: { .connected(version: "3.7.2") },
                                checkIterm: { ItermEnvironment(installed: true, pythonAPIEnabled: true) },
                                preferences: .scratch(), setMatchItermBackground: { _ in }, setInterfaceSize: { _ in },
                                initialTab: .operator, testRecord: ServiceTestRecord(), operatorSettings: operatorSettings)
        #expect(view.save())
        #expect(ModelSettings.load(for: .claude, defaults: defaults)?.model == "claude-sonnet-5")
        #expect(saved(defaults).model == "claude-sonnet-5", "the Operator is not pinned to the default Settings opened with")
        #expect(!saved(defaults).oracle.isOn)
    }

    /// Save writes what was changed, through `OperatorProfileStore.save`; with nothing changed it
    /// writes nothing, so Claude's default from Settings › Agents keeps flowing into an unsaved profile.
    @Test func savesTheProfile() async {
        let defaults = ScratchDefaults.make()
        let settings = settings(defaults)
        settings.save()
        #expect(defaults.data(forKey: "operator.profile") == nil, "nothing loaded yet, nothing written")
        await settings.load()
        #expect(settings.isLoaded)
        settings.save(confirmOracleOff: true)
        #expect(defaults.data(forKey: "operator.profile") == nil, "nothing changed, nothing written")

        settings.select(model: Self.sonnet)
        #expect(settings.reasoning == nil, "Sonnet 5 takes no reasoning")
        settings.instructions = "Draft MRs only on Fridays."
        settings.save()
        #expect(saved(defaults) == OperatorProfile(model: "claude-sonnet-5", reasoning: nil,
                                                   oracle: .standard, instructions: "Draft MRs only on Fridays."))
    }

    /// Cancel is not saving: the edits stay in the model the sheet drops.
    @Test func cancelDiscards() async throws {
        let defaults = ScratchDefaults.make()
        let kept = OperatorProfile(model: "claude-opus-5-5", reasoning: "low")
        OperatorProfileStore.save(kept, defaults)
        let settings = settings(defaults)
        await settings.load()
        #expect(settings.profile == kept)
        settings.select(reasoning: "high")
        #expect(saved(defaults) == kept)
    }

    /// The Oracle off dims its fields and keeps them: Save writes it off with its agent, model and
    /// reasoning as they were, and turning it back on finds them there.
    @Test func oracleOffDimsAndKeeps() async {
        let defaults = ScratchDefaults.make()
        let settings = settings(defaults)
        await settings.load()
        #expect(!OperatorSettingsPane.oracleFieldsDimmed(settings.oracle))
        settings.oracle.isOn = false
        #expect(OperatorSettingsPane.oracleFieldsDimmed(settings.oracle))
        #expect(settings.oracle == OracleSetting(isOn: false, agent: .codex, model: "gpt-6-astra", reasoning: "medium"))
        settings.save()
        #expect(saved(defaults).oracle == OracleSetting(isOn: false, agent: .codex, model: "gpt-6-astra", reasoning: "medium"))
        settings.oracle.isOn = true
        #expect(settings.oracle == .standard)
    }

    /// Picking the Oracle's agent takes that agent's default model at its reasoning; picking a model
    /// keeps the reasoning it can run at, else takes the model's own.
    @Test func pickingTheOraclesAgentTakesItsDefault() async {
        let settings = settings(ScratchDefaults.make())
        await settings.load()
        #expect(OperatorSettingsModel.oracleAgents == [.claude, .codex, .agy, .pi])
        #expect(settings.oracleAgentChoices == [.claude, .codex, .agy, .pi], "all installed")
        settings.select(oracleAgent: .claude)
        #expect(settings.oracle == OracleSetting(isOn: true, agent: .claude, model: "claude-opus-5-5", reasoning: "high"))
        settings.select(oracleAgent: .codex)
        #expect(settings.oracle == OracleSetting(isOn: true, agent: .codex, model: "gpt-6-mini", reasoning: "low"))
        settings.select(oracleModel: Self.astra)
        #expect(settings.oracle.reasoning == "low", "Astra runs at low too")
        settings.select(oracleReasoning: "medium")
        settings.select(oracleModel: Self.mini)
        #expect(settings.oracle.reasoning == "low", "Mini has no medium, so its own default")
        settings.select(oracleAgent: .pi)
        #expect(settings.oracle == OracleSetting(isOn: true, agent: .pi, model: "openai-codex/gpt-5.6-sol", reasoning: "medium"))
    }

    /// The Oracle's Agent offers the agents installed here; the saved one stays, shown as it is,
    /// though it is not installed, and one neither installed nor saved is no pick.
    @Test func theOraclesAgentIsOneInstalled() {
        let opusProfile = OperatorProfile(model: "claude-opus-5-5", reasoning: "high")
        let codexSaved = loaded(opusProfile, installed: [.claude])
        #expect(codexSaved.oracleAgentChoices == [.claude, .codex], "Codex is saved: shown, not swapped")
        codexSaved.select(oracleAgent: .claude)
        #expect(codexSaved.oracle.agent == .claude)
        #expect(codexSaved.oracleAgentChoices == [.claude, .codex], "still the saved one, to go back to")

        let claudeOracle = OracleSetting(isOn: true, agent: .claude, model: "claude-opus-5-5", reasoning: "high")
        let claudeSaved = loaded(OperatorProfile(model: "claude-opus-5-5", reasoning: "high", oracle: claudeOracle), installed: [.claude])
        #expect(claudeSaved.oracleAgentChoices == [.claude])
        let both = loaded(OperatorProfile(model: "claude-opus-5-5", reasoning: "high", oracle: claudeOracle), installed: [.claude, .codex])
        #expect(both.oracleAgentChoices == [.claude, .codex])

        let piOracle = OracleSetting(isOn: true, agent: .pi, model: "openai-codex/gpt-5.6-sol", reasoning: "medium")
        let piSaved = loaded(OperatorProfile(model: "claude-opus-5-5", reasoning: "high", oracle: piOracle), installed: [.claude])
        #expect(piSaved.oracleAgentChoices == [.claude, .pi], "PI is saved: shown, not swapped")
    }

    /// No pick leaves a model empty, and Save never writes one: the loaded model stands in.
    @Test func anEmptyModelIsNeverSaved() {
        let defaults = ScratchDefaults.make()
        let profile = OperatorProfile(model: "claude-opus-5-5", reasoning: "high")
        let settings = loaded(profile, installed: [.claude, .codex], models: [:], into: defaults)
        settings.select(oracleAgent: .claude)
        #expect(settings.oracle == .standard, "Claude has no model to take here, so it is no pick")

        settings.select(model: AgentModel(id: "", label: "Unavailable", detail: nil, efforts: [], defaultEffort: nil))
        settings.oracle.model = ""
        settings.instructions = "Keep this instruction."
        settings.save()
        let written = saved(defaults)
        #expect(written.model == "claude-opus-5-5" && written.reasoning == "high")
        #expect(written.oracle == .standard)
        #expect(written.instructions == "Keep this instruction.")
    }

    @Test func aSavedModelOffTheCatalogueShowsAsUnavailableAndSaveKeepsIt() {
        let defaults = ScratchDefaults.make()
        let profile = OperatorProfile(model: "removed", reasoning: "high", oracle: .standard, instructions: "")
        let settings = loaded(profile, installed: [.claude, .codex], into: defaults)
        func picker(_ model: String, _ reasoning: String?) -> AgentPicker {
            AgentPicker(agents: [.claude], agent: .claude, models: settings.models[.claude]!, model: model, reasoning: .constant(reasoning),
                        keepsReasoning: true, selectAgent: { _ in }, selectModel: { _ in })
        }
        #expect(picker(settings.model, settings.reasoning).modelChoices.first?.label == "Unavailable: removed")
        #expect(picker(settings.model, settings.reasoning).efforts.isEmpty, "a model that is gone has no levels")
        settings.instructions = "Keep this instruction."
        settings.save()
        #expect(saved(defaults).model == "removed" && saved(defaults).reasoning == "high")
        #expect(picker(Self.opus.id, "xhigh").efforts == ["xhigh", "low", "medium", "high"])
        #expect(picker(Self.sonnet.id, nil).efforts.isEmpty)
    }

    @Test func theCopyDescribesSignalsQuestionsAndHowToSteerThem() {
        typealias Pane = OperatorSettingsPane
        #expect(Pane.operatorHelp.contains("One Operator chat"))
        #expect(Pane.operatorDoes.count == 3 && Pane.oracleAsks.count == 3)
        #expect(Pane.oracleNever.contains("every worker question comes to you"))
        #expect(Pane.operatorUninstalledHelp(for: .codex).contains("Codex isn’t installed"))
        #expect(Pane.instructionsSkillHelp(for: .claude).contains("Type / for skills"))
        #expect(Pane.instructionsSkillHelp(for: .codex).contains("Type $ for skills"))
        #expect(!Pane.instructionsPlaceholder.contains("\n"), "A one-line hint of what goes there, not a worked example.")
        let copy = [Pane.operatorHelp, Pane.operatorNever, Pane.oracleHelp, Pane.oracleNever, Pane.instructionsHelp]
            + Pane.operatorDoes + Pane.oracleAsks
        #expect(copy.allSatisfy { !$0.contains("broadcast") && !$0.contains("slice") && !$0.contains("digest") })
    }

    @Test func operatorAgentPickerFiltersToSupportedHarnessesAdoptsDefaultAndRefreshesCompletions() async {
        let defaults = ScratchDefaults.make()
        let claudeSkill = AgentCompletion(name: "plan", kind: .skill, detail: nil, source: .user)
        let codexSkill = AgentCompletion(name: "review", kind: .skill, detail: nil, source: .user)
        let model = OperatorSettingsModel(
            installed: { [.claude, .codex, .agy, .pi] },
            load: { fatalError("handed in") },
            save: { OperatorProfileStore.save($0, defaults) }
        )
        model.received(.init(
            profile: OperatorProfile(agent: .claude, model: "claude-opus-5-5", reasoning: "high"),
            models: [.claude: [Self.opus, Self.sonnet], .codex: [Self.mini, Self.astra], .pi: [Self.sol]],
            agentDefaults: [.claude: ModelPreference(model: "claude-opus-5-5", reasoning: "high"),
                            .codex: ModelPreference(model: "gpt-6-mini", reasoning: "low")],
            skills: [claudeSkill, codexSkill],
            skillsByAgent: [.claude: [claudeSkill], .codex: [codexSkill]]
        ))

        #expect(OperatorSettingsModel.operatorAgents == [.claude, .codex])
        #expect(model.operatorAgentChoices == [.claude, .codex], "only Operator-capable harnesses appear")
        #expect(model.isOperatorAgentInstalled)
        #expect(model.completions.all == [claudeSkill])

        model.select(agent: .codex)
        #expect(model.agent == .codex && model.model == "gpt-6-mini" && model.reasoning == "low")
        #expect(model.completions.all == [codexSkill])
        model.save()
        #expect(saved(defaults).agent == .codex && saved(defaults).model == "gpt-6-mini" && saved(defaults).reasoning == "low")

        // A saved Operator agent that is not installed stays in choices (not swapped) and reports uninstalled.
        let uninstalled = OperatorSettingsModel(
            installed: { [.claude] },
            load: { fatalError("handed in") },
            save: { _ in }
        )
        uninstalled.received(.init(
            profile: OperatorProfile(agent: .codex, model: "gpt-6-astra", reasoning: "medium"),
            models: [.claude: [Self.opus], .codex: [Self.astra]],
            agentDefaults: [:],
            skills: []
        ))
        #expect(uninstalled.operatorAgentChoices == [.claude, .codex])
        #expect(!uninstalled.isOperatorAgentInstalled)
        uninstalled.select(agent: .claude)
        #expect(uninstalled.isOperatorAgentInstalled)
        #expect(uninstalled.operatorAgentChoices == [.claude, .codex], "saved Codex stays selectable to revert")
    }
}

/// Claude's card in Settings › Agents, ready with Opus 5.5 and Sonnet 5 to pick between.
private actor TwoClaudeModels: HarnessServicing {
    private let claude = HarnessSnapshot.reduce(
        agent: .claude, cliAvailable: true, integrationState: .current,
        models: [OperatorSettingsPaneTests.opus, OperatorSettingsPaneTests.sonnet],
        checks: [HarnessCheck(.cli, passed: true, explanation: nil), HarnessCheck(.integration, passed: true, explanation: nil)])
    func probe(_ agent: AgentKind) async -> HarnessSnapshot { claude }
    func install(_ agent: AgentKind) async throws -> HarnessSnapshot { claude }
    func test(_ snapshot: HarnessSnapshot) async -> HarnessSnapshot { claude }
}
