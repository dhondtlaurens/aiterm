import SwiftUI
import AiTermCore
import AiTermUI

/// The roles and standing instructions, staged until Settings' Save.
struct OperatorSettingsPane: View {
    let model: OperatorSettingsModel
    var openPicker = Binding<SettingsPicker?>.constant(nil)
    static let operatorHelp = "One Operator chat while tasks remain. Click its sidebar row to open it. When work finishes the chat closes; signals keep watching and the next match starts a fresh chat."
    static func operatorUninstalledHelp(for agent: AgentKind) -> String {
        "\(agent.displayName) isn’t installed. Install it in Settings › Agents or choose another agent."
    }
    static func instructionsSkillHelp(for agent: AgentKind) -> String {
        let sigil = agent.harness.skillSigil
        return sigil == "/"
            ? "Type / for skills. You can also tell the Operator in its chat."
            : "Type \(sigil) for skills or / for commands. You can also tell the Operator in its chat."
    }
    static let operatorDoes = [
        "Starts a task for each ticket or merge request a signal picks up, in its own worktree and window.",
        "Reads every turn a worker ends and tells it what’s next: the next step, a check, done.",
        "Answers workers’ questions with the Oracle. What they can’t settle it asks you, in its chat.",
    ]
    static let operatorNever = "It never writes code, force-pushes, pushes to a default branch or answers a permission prompt. When its conversation grows long it starts a fresh one; nothing is lost."
    static let oracleHelp = "A second model, from another family, that the Operator checks with."
    static let oracleAsks = [
        "When a worker asks a question: they agree on the answer, in up to three rounds.",
        "When it isn’t sure about a step or a verdict.",
        "Before a risky shell command, a merge or a reply on a review thread.",
    ]
    static let oracleNever = "It never talks to a worker or to you. Turned off, every worker question comes to you in the Operator’s chat."
    static let instructionsHelp = "Standing instructions, in plain sentences. They hold in every signal; a signal’s own prompt comes on top."
    static let instructionsPlaceholder = "Rules the Operator follows in every signal, one per line."
    static func oracleFieldsDimmed(_ oracle: OracleSetting) -> Bool { !oracle.isOn }
    var body: some View {
        if model.isLoaded {
            FormCards {
                FormCard(grouped: true) {
                    FormCardHeading("Operator", Self.operatorHelp) {
                        SettingsRoleLines(lines: Self.operatorDoes)
                        HelpText(Self.operatorNever)
                    }
                    FormRow("Agent") {
                        AgentField(picker: picker, isOpen: openPicker.isOpen(.operatorAgent))
                        if !model.isOperatorAgentInstalled {
                            HelpText(Self.operatorUninstalledHelp(for: model.agent), tone: .warning)
                        } else {
                            AgentChoiceNote(picker: picker)
                        }
                    }
                }
                OracleGroup(model: model, isOpen: openPicker.isOpen(.oracleAgent))
                OperatorInstructionsGroup(model: model)
            }
        }
    }

    private var picker: AgentPicker {
        AgentPicker(agents: model.operatorAgentChoices, agent: model.agent, models: model.models[model.agent] ?? [], model: model.model,
                    reasoning: Binding(get: { model.reasoning }, set: { if let value = $0 { model.select(reasoning: value) } }),
                    keepsReasoning: true, noModels: model.agent.harness.noModelsExplanation,
                    selectAgent: { model.select(agent: $0) }, selectModel: { model.select(model: $0) })
    }
}

/// Under the Operator's and the Oracle's field, in full where the field cuts it: that there is no model to pick, or that
/// the picked one is gone.
private struct AgentChoiceNote: View {
    let picker: AgentPicker

    var body: some View {
        if picker.model.isEmpty {
            if picker.models.isEmpty { HelpText(picker.noModels) }
        } else if picker.selectedModel == nil {
            HelpText(AgentPicker.unavailableHelp, tone: .warning)
        }
    }
}

private struct SettingsRoleLines: View {
    let lines: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("•").font(Typography.caption).foregroundStyle(Palette.muted).frame(width: Space.block).accessibilityHidden(true)
                    HelpText(line)
                }
                .frame(minHeight: Size.slot)
            }
        }
    }
}

struct OracleGroup: View {
    let model: OperatorSettingsModel
    var isOpen = Binding.constant(false)
    var body: some View {
        let oracle = model.oracle
        let dimmed = OperatorSettingsPane.oracleFieldsDimmed(oracle)
        FormCard(grouped: true) {
            FormCardHeading("Oracle", OperatorSettingsPane.oracleHelp) {
                SettingsSwitch(title: "Oracle", isOn: Binding(get: { model.oracle.isOn }, set: { model.oracle.isOn = $0 }))
            } more: {
                HelpText("The Operator asks it")
                SettingsRoleLines(lines: OperatorSettingsPane.oracleAsks)
                HelpText(OperatorSettingsPane.oracleNever)
            }
            FormRow("Agent") {
                AgentField(picker: picker, isOpen: isOpen).disabled(dimmed).opacity(dimmed ? Opacity.disabled : 1)
                AgentChoiceNote(picker: picker)
            }
        }
    }

    private var picker: AgentPicker {
        let oracle = model.oracle
        return AgentPicker(agents: model.oracleAgentChoices, agent: oracle.agent, models: model.models[oracle.agent] ?? [], model: oracle.model,
                           reasoning: Binding(get: { oracle.reasoning }, set: { if let value = $0 { model.select(oracleReasoning: value) } }),
                           keepsReasoning: true, noModels: oracle.agent.harness.noModelsExplanation,
                           selectAgent: { model.select(oracleAgent: $0) }, selectModel: { model.select(oracleModel: $0) })
    }
}

private struct OperatorInstructionsGroup: View {
    let model: OperatorSettingsModel
    /// A few standing sentences, shorter than a creation form's prompt.
    private static let editorHeight: CGFloat = 96
    var body: some View {
        FormCard(grouped: true) {
            FormCardHeading("Steer the Operator", OperatorSettingsPane.instructionsHelp)
            FormRow("Instructions") {
                PromptField(text: Binding(get: { model.instructions }, set: { model.instructions = $0 }), agent: model.agent,
                            completions: model.completions, placeholder: OperatorSettingsPane.instructionsPlaceholder,
                            height: Self.editorHeight, focusOnAppear: false)
                    .accessibilityLabel("Instructions")
                HelpText(OperatorSettingsPane.instructionsSkillHelp(for: model.agent))
            }
        }
    }
}
