#if DEBUG
import SwiftUI
import AiTermCore
import AiTermUI

@MainActor enum SignalSettingsSnapshots {
    static var all: [Snapshot] {
        [
            Snapshot("settings-operator-full.png", hostedOnly: true) {
                OperatorSettingsPane(model: model(agent: .claude, off: false)).settingsForm().padding(Space.margin)
                    .frame(width: Sheet.settingsWidth).background(Palette.surface)
            },
            Snapshot("settings-operator-oracle-off.png", hostedOnly: true) {
                OperatorSettingsPane(model: model(agent: .claude, off: true)).settingsForm().padding(Space.margin)
                    .frame(width: Sheet.settingsWidth).background(Palette.surface)
            },
            Snapshot("settings-operator-codex.png", hostedOnly: true) {
                OperatorSettingsPane(model: model(agent: .codex, off: false)).settingsForm().padding(Space.margin)
                    .frame(width: Sheet.settingsWidth).background(Palette.surface)
            },
        ]
    }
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
