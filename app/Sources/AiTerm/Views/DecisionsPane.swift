import SwiftUI
import AiTermCore
import AiTermUI

/// Review Decisions: what the Operator may not do on its own, one decision at a time, with its exact action. Only a press on
/// Approve Once approves: ↩ and ⎋ are both Not Now, and ⌘↩ does nothing.
struct DecisionsPane: View {
    @Bindable var decisions: OperatorUserDecisions
    @Environment(\.formClose) private var close

    static let title = "Review Decisions"
    private var selected: String { decisions.selected ?? decisions.reviewable.first?.id ?? "" }

    var body: some View {
        if let presentation = decisions.presentation(for: selected) {
            let decision = presentation.decision
            FormPane(title: Self.title, mark: .sign(.shield), hasFollowing: !decision.reason.isEmpty) {
                FormCards {
                    FormCard(grouped: true) {
                        FormRow("Decision") {
                            Select(values: decisions.reviewable.map(\.id), selection: Binding(get: { selected }, set: { decisions.selected = $0 }), label: { id in
                                decisions.decisions.first(where: { $0.id == id }).map { decisions.label($0) } ?? ""
                            })
                        }
                    }
                    FormCard { DecisionAction(decision: decision, approved: decisions.available.contains(decision.id), status: status(presentation)) }
                }
            } following: {
                let reason = OperatorDecisionText(decision.reason)
                PaneSummary {
                    Text(reason.escaped ? "Operator / Oracle context (escaped)" : "Operator / Oracle context").foregroundStyle(Palette.muted)
                    Text(verbatim: reason.text).textSelection(.enabled)
                }
            } footer: {
                footer {
                    Button("Decline") { presentation.respond(.decline) }
                    Button("Approve Once") { presentation.respond(.approve) }
                        .buttonStyle(.push(.primary)).disabled(!presentation.canApprove)
                }
            }
        } else {
            ListPane(title: Self.title, mark: .sign(.shield)) {
                EmptyState(title: "No decision is waiting here.",
                           "The action may have finished, been withdrawn, or changed. Read the Operator’s current status.").onCard()
            } footer: {
                footer {}
            }
        }
    }

    private func footer(@ViewBuilder _ answers: @escaping () -> some View) -> some View {
        ListPaneFooter(closeList: { false }) {
            Button { close?.cancel() } label: { HStack(spacing: Space.base) { Text("Not Now"); Kbd("↩", "⎋") } }
                .keyboardShortcut(.return, modifiers: [])
        } primary: {
            answers()
        }
    }

    private func status(_ value: OperatorUserDecisions.Presentation) -> String {
        decisionStatus(value) + (value.decision.usesEscapedText
            ? ". Fields marked escaped use Unicode escapes; literal backslashes are doubled. Approval uses the original characters." : "")
    }

    private func decisionStatus(_ value: OperatorUserDecisions.Presentation) -> String {
        if decisions.available.contains(value.decision.id) { return "Approved once · waiting for the Operator" }
        switch value.decision.state {
        case .declined: return value.canApprove ? "Declined · approve only if you choose to reconsider"
            : "Declined · waiting for a current action before reconsideration"
        case .invalidated: return "The action or authority changed · waiting for a fresh proposal"
        default: return value.canApprove ? "Waiting for your decision" : "Approval unavailable while the Operator is paused or the action is changing"
        }
    }
}

/// What would be done, in its own characters: where the decision stands, the question, and each part of the action.
private struct DecisionAction: View {
    let decision: OperatorUserDecision
    let approved: Bool
    let status: String

    /// The dot of `status`.
    private static let dot: CGFloat = 8
    /// The most a sentence runs across.
    private static let line: CGFloat = 640
    /// What a line of code, and of body text, lacks of the 18 pt they are set on.
    private static let codeLeading: CGFloat = 3, bodyLeading: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: Space.gap) {
            VStack(alignment: .leading, spacing: Space.base) {
                HStack(alignment: .firstTextBaseline, spacing: Space.base) {
                    Circle().fill(approved ? Palette.green : Palette.amber).frame(width: Self.dot, height: Self.dot)
                        .accessibilityHidden(true)
                    Text(status).font(Typography.caption).foregroundStyle(Palette.muted)
                }
                Text(verbatim: OperatorDecisionText(decision.text).text).font(Typography.card).foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(decision.details.enumerated()), id: \.offset) { _, detail in
                let display = OperatorDecisionText(detail.text, code: detail.code)
                VStack(alignment: .leading, spacing: Space.tight) {
                    Text(verbatim: OperatorDecisionText(detail.label).text + (display.escaped ? " (escaped)" : ""))
                        .font(Typography.caption).foregroundStyle(Palette.muted)
                    if detail.code {
                        Text(verbatim: display.text).font(Typography.monoCode).lineSpacing(Self.codeLeading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Space.gap).padding(.vertical, Space.inset + Self.codeLeading / 2)
                            .background(Palette.field, in: RoundedRectangle(cornerRadius: Radius.control))
                    } else {
                        Text(verbatim: display.text).font(Typography.body).lineSpacing(Self.bodyLeading)
                            .frame(maxWidth: Self.line, alignment: .leading).padding(.vertical, Self.bodyLeading / 2)
                    }
                }
                .foregroundStyle(Palette.text)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}
