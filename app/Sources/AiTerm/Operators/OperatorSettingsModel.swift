import Foundation
import Observation
import AiTermCore

/// Settings › Operator's edits, staged until the sheet's Save writes them through
/// `OperatorProfileStore.save`; Cancel drops the model and with it every edit. Each part of the
/// profile is its own property, so a keystroke in Instructions redraws that group alone.
@MainActor
@Observable
final class OperatorSettingsModel {
    /// What `load` reads off the main actor: the saved profile, the catalogues the Selects offer, the
    /// model each agent defaults to (which picking the Operator's or Oracle's agent takes), and what `/` / `$` lists.
    struct Loaded: Sendable {
        var profile: OperatorProfile
        var models: [AgentKind: [AgentModel]]
        var agentDefaults: [AgentKind: ModelPreference]
        var skills: [AgentCompletion]
        var skillsByAgent: [AgentKind: [AgentCompletion]] = [:]
    }

    /// The agents that can host the Operator chat (`launch.operator` in `compat/capabilities.json`).
    nonisolated static var operatorAgents: [AgentKind] { AgentKind.allCases.filter { $0.harness.supportsOperator } }

    /// The agents that can be the Oracle: every one, since `OracleLaunch` runs each headless.
    nonisolated static let oracleAgents: [AgentKind] = AgentKind.allCases

    private(set) var isLoaded = false
    /// The Operator's agent, model and reasoning.
    private(set) var agent: AgentKind = .operatorAgent
    private(set) var model = ""
    private(set) var reasoning: String?
    var oracle = OracleSetting.standard
    var instructions = ""
    private(set) var models: [AgentKind: [AgentModel]] = [:]
    /// What `/` (or `$` on Codex) lists in Instructions.
    let completions = PromptCompletions()
    @ObservationIgnored private var allSkills: [AgentCompletion] = []
    @ObservationIgnored private var skillsByAgent: [AgentKind: [AgentCompletion]] = [:]
    @ObservationIgnored private var agentDefaults: [AgentKind: ModelPreference] = [:]
    /// The profile as loaded, so ordinary Save writes only a change.
    @ObservationIgnored private var original: OperatorProfile?
    @ObservationIgnored private let read: @Sendable () -> Loaded
    @ObservationIgnored private let write: @MainActor (OperatorProfile) -> Void
    /// The agent CLIs this machine has, read live (`AgentIntegrations.availableAgents`), so the
    /// Operator's and Oracle's Agent pickers follow a probe or an install landing while Settings is open.
    @ObservationIgnored private let installed: @MainActor () -> Set<AgentKind>

    /// Whether a profile is saved already (`OperatorProfileStore.saved`). Until one is, the profile
    /// follows the Operator agent's default and the Oracle-off choice shown is only the preloaded one.
    @ObservationIgnored private let isSaved: @MainActor () -> Bool
    /// The Operator agent's default as it stands now, from the catalogue loaded with Settings: Settings saves
    /// the agents' defaults before this profile, so this reads the one the same Save just picked.
    @ObservationIgnored private let operatorDefault: @MainActor (AgentKind, [AgentModel]) -> ModelPreference?
    /// This model wrote a profile, which then holds the Oracle-off choice whatever `isSaved` says.
    @ObservationIgnored private var wrote = false

    init(installed: @escaping @MainActor () -> Set<AgentKind> = { Set(AgentKind.allCases) },
         load: @escaping @Sendable () -> Loaded, save: @escaping @MainActor (OperatorProfile) -> Void,
         isSaved: @escaping @MainActor () -> Bool = { false },
         operatorDefault: @escaping @MainActor (AgentKind, [AgentModel]) -> ModelPreference? = { _, _ in nil }) {
        self.installed = installed
        self.isSaved = isSaved
        self.operatorDefault = operatorDefault
        read = load
        write = save
    }

    /// What the Operator's Agent offers: Operator-capable harnesses installed here, and the one saved
    /// or picked even when it is not installed, shown as it is rather than swapped for another.
    var operatorAgentChoices: [AgentKind] {
        let present = installed()
        var ordered = Self.operatorAgents.filter { present.contains($0) || $0 == agent || $0 == original?.agent }
        for retained in [agent, original?.agent].compactMap({ $0 }) where !ordered.contains(retained) {
            ordered.append(retained)
        }
        return ordered
    }

    /// Whether the currently picked Operator agent CLI is installed on this machine.
    var isOperatorAgentInstalled: Bool { installed().contains(agent) }

    /// What the Oracle's Agent offers: the Oracle agents installed here, and the one saved or picked
    /// even when it is not, shown as it is rather than swapped for another.
    var oracleAgentChoices: [AgentKind] {
        let present = installed()
        return Self.oracleAgents.filter { present.contains($0) || $0 == oracle.agent || $0 == original?.oracle.agent }
    }

    /// The profile as it stands, edits and all.
    var profile: OperatorProfile {
        OperatorProfile(agent: agent, model: model, reasoning: reasoning, oracle: oracle, instructions: instructions)
    }

    /// Reads the profile, the catalogues and the skills off the main actor, as Settings opens.
    func load() async {
        let read = self.read
        let loaded = await BackgroundWork.run { read() }
        guard !Task.isCancelled else { return }
        received(loaded)
    }

    /// Loads unless a test or a snapshot has already handed the model what it would find.
    func loadIfNeeded() async {
        guard !isLoaded else { return }
        await load()
    }

    /// What a load found; the snapshots hand it in directly.
    func received(_ loaded: Loaded) {
        let profile = loaded.profile
        agent = profile.agent
        model = profile.model
        reasoning = profile.reasoning
        oracle = profile.oracle
        instructions = profile.instructions
        models = loaded.models
        agentDefaults = loaded.agentDefaults
        original = profile
        allSkills = loaded.skills
        skillsByAgent = loaded.skillsByAgent
        refreshCompletions()
        isLoaded = true
    }

    /// Save writes a change, or confirms the visible Operator tab's unchanged Oracle-off choice
    /// while no profile is saved yet. A saved profile already holds that choice, and writing it
    /// again would post `didSave` for nothing: that wakes the Operator and invalidates the decisions
    /// waiting on it. Other unchanged profiles keep following the Operator agent's default in Settings › Agents,
    /// so the Save that first writes a profile takes that default as it is now, unless an agent, model or
    /// reasoning was picked here. An empty model is never written: the loaded agent and model stand in for it.
    func save(confirmOracleOff: Bool = false) {
        guard let original else { return }
        var saving = profile
        if saving.model.isEmpty {
            saving.agent = original.agent
            saving.model = original.model
            saving.reasoning = original.reasoning
        }
        if saving.oracle.model.isEmpty {
            saving.oracle = OracleSetting(isOn: saving.oracle.isOn, agent: original.oracle.agent,
                                          model: original.oracle.model, reasoning: original.oracle.reasoning)
        }
        let unsaved = !wrote && !isSaved()
        guard saving != original || (confirmOracleOff && !saving.oracle.isOn && unsaved) else { return }
        if unsaved, saving.agent == original.agent, saving.model == original.model, saving.reasoning == original.reasoning,
           let current = operatorDefault(saving.agent, models[saving.agent] ?? []), !current.model.isEmpty {
            saving.model = current.model
            saving.reasoning = current.reasoning
        }
        write(saving)
        self.original = saving
        agent = saving.agent
        model = saving.model
        reasoning = saving.reasoning
        wrote = true
    }

    // -- picking --------------------------------------------------------------------

    /// Switches the Operator's harness, adopting that agent's default model/reasoning and refreshing
    /// completions. An agent with no model to take is no pick.
    func select(agent picked: AgentKind) {
        guard picked != agent else { return }
        let choice = defaultChoice(for: picked)
        guard !choice.model.isEmpty else { return }
        agent = picked
        model = choice.model
        reasoning = choice.reasoning
        refreshCompletions()
    }

    func select(model picked: AgentModel) {
        model = picked.id
        reasoning = Self.reasoning(keeping: reasoning, on: picked)
    }

    func select(reasoning picked: String) { reasoning = picked }

    private func refreshCompletions() {
        completions.all = skillsByAgent[agent] ?? allSkills
        completions.close()
    }

    /// Takes the agent's default model at its reasoning; the Oracle stays on or off as it was.
    /// An agent with no model to take is no pick.
    func select(oracleAgent agent: AgentKind) {
        guard agent != oracle.agent else { return }
        let choice = defaultChoice(for: agent)
        guard !choice.model.isEmpty else { return }
        oracle = OracleSetting(isOn: oracle.isOn, agent: agent, model: choice.model, reasoning: choice.reasoning)
    }

    func select(oracleModel picked: AgentModel) {
        oracle.model = picked.id
        oracle.reasoning = Self.reasoning(keeping: oracle.reasoning, on: picked)
    }

    func select(oracleReasoning picked: String) { oracle.reasoning = picked }

    /// The agent's default (Settings › Agents' card, else its catalogue's first model), else the
    /// first model its catalogue lists, else the standard Oracle's for Codex.
    private func defaultChoice(for agent: AgentKind) -> ModelPreference {
        if let choice = agentDefaults[agent], !choice.model.isEmpty { return choice }
        if let first = models[agent]?.first { return ModelPreference(model: first.id, reasoning: first.defaultEffort ?? first.efforts.first) }
        if agent == OracleSetting.standard.agent {
            return ModelPreference(model: OracleSetting.standard.model, reasoning: OracleSetting.standard.reasoning)
        }
        return ModelPreference(model: "", reasoning: nil)
    }

    /// The reasoning a picked model runs at: the one kept while it can, else its own default.
    private static func reasoning(keeping current: String?, on model: AgentModel) -> String? {
        if let current, model.efforts.contains(current) { return current }
        return model.defaultEffort ?? model.efforts.first
    }

    // -- what the Selects offer -----------------------------------------------------

    /// A model's reasoning levels, led by the saved one when the model does not list it. Empty: the
    /// model takes no reasoning, and Reasoning is not drawn.
    static func efforts(of model: AgentModel, keeping reasoning: String?) -> [String] {
        guard let reasoning, !model.efforts.contains(reasoning) else { return model.efforts }
        return [reasoning] + model.efforts
    }
}

extension OperatorSettingsModel {
    /// The live model: the profile, the catalogues and the skills as these defaults and this machine
    /// have them, and Save writing to the same defaults.
    static func live(defaults: UserDefaults, catalogue: ModelCatalogue, installed: @escaping @MainActor () -> Set<AgentKind>,
                     skills: @escaping @Sendable (AgentKind) -> [AgentCompletion] = { SkillCatalog.discover(agent: $0, projectPath: nil) }) -> OperatorSettingsModel {
        // UserDefaults is thread-safe, though not marked Sendable.
        nonisolated(unsafe) let store = defaults
        let installedNow = installed()
        return OperatorSettingsModel(installed: installed, load: {
            var models: [AgentKind: [AgentModel]] = [:], agentDefaults: [AgentKind: ModelPreference] = [:]
            for agent in oracleAgents {
                let listed = (try? catalogue.models(for: agent)) ?? []
                models[agent] = listed
                agentDefaults[agent] = ModelSettings.resolve(for: agent, catalog: listed, defaults: store)
            }
            let savedAgent = OperatorProfileStore.saved(store)?.agent ?? AgentKind.operatorAgent
            for opAgent in operatorAgents {
                let opDefault = OperatorProfileStore.operatorDefault(for: opAgent, models: models[opAgent] ?? [], defaults: store)
                if !opDefault.model.isEmpty {
                    agentDefaults[opAgent] = ModelPreference(model: opDefault.model, reasoning: opDefault.reasoning)
                }
            }
            let defaultChoice = OperatorProfileStore.operatorDefault(for: savedAgent, models: models[savedAgent] ?? [], defaults: store)
            var skillsByAgent: [AgentKind: [AgentCompletion]] = [:]
            for opAgent in operatorAgents {
                skillsByAgent[opAgent] = skills(opAgent)
            }
            return Loaded(profile: OperatorProfileStore.load(store, operatorDefault: defaultChoice, installed: installedNow), models: models,
                          agentDefaults: agentDefaults,
                          skills: OperatorSkills.listed(at: [nil]) { agent, _ in skills(agent) },
                          skillsByAgent: skillsByAgent)
        }, save: { OperatorProfileStore.save($0, store) },
           isSaved: { OperatorProfileStore.saved(store) != nil },
           operatorDefault: { agent, models in
               let defaultChoice = OperatorProfileStore.operatorDefault(for: agent, models: models, defaults: store)
               return ModelPreference(model: defaultChoice.model, reasoning: defaultChoice.reasoning)
           })
    }
}
