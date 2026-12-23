#if DEBUG
import AiTermCore

/// The Operator tab's model as the Settings snapshots fill it.
@MainActor enum SignalSettingsSnapshots {
    static func model(agent: AgentKind = .claude, off: Bool) -> OperatorSettingsModel {
        let profile: OperatorProfile
        if agent == .codex {
            profile = OperatorProfile(agent: .codex, model: "gpt-6-astra", reasoning: "medium",
                                      oracle: OracleSetting(isOn: !off, agent: .claude, model: "claude-opus-5-5", reasoning: "high"))
        } else {
            var value = OperatorProfile(agent: .claude, model: "claude-opus-5-5", reasoning: "high")
            value.oracle.isOn = !off
            profile = value
        }
        let loaded = OperatorSettingsModel.Loaded(profile: profile, models: [
            .claude: [AgentModel(id: "claude-opus-5-5", label: "Opus 5.5", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "high")],
            .codex: [AgentModel(id: "gpt-6-astra", label: "gpt-6-astra", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "medium")],
        ], agentDefaults: [:], skills: [])
        let model = OperatorSettingsModel(installed: { [.claude, .codex] }, load: { loaded }, save: { _ in })
        model.received(loaded); return model
    }
}
#endif
