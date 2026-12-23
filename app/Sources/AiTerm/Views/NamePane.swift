import AppKit
import SwiftUI
import AiTermUI

/// The form of a `NameModel`: its one field, which has the keyboard with its text selected, and beside it what the primary
/// button does, for the two that make something. A plain ↩ in the field presses that button too, as the form asks one
/// question.
struct NamePane: View {
    @Bindable var model: NameModel
    @Environment(\.formClose) private var close

    var body: some View {
        FormPane(title: model.title, place: model.place, summary: model.summary, mark: .sign(sign), hasFollowing: model.closing != nil) {
            FormCard {
                FormRow(model.fieldLabel) {
                    Input(placeholder: model.placeholder, text: $model.name, focusOnAppear: true, onCommand: returnConfirms)
                    if let help = model.help { HelpText(help) }
                }
            }
        } following: {
            PaneSummary {
                if let destination = model.destination { DestinationLine(destination) }
                Text(model.closing ?? "")
            }
        } footer: {
            ListPaneFooter(closeList: { false }) {
                Button("Cancel") { close?.cancel() }
            } primary: {
                PrimaryButton(title: model.confirmLabel, enabled: model.canConfirm, action: confirm)
            }
        }
    }

    private var sign: StackSign {
        switch model.question {
        case .newTerminal, .rename(.terminal): .prompt
        case .newDivider, .rename(.divider): .divider
        case .rename(.task): .branch
        }
    }

    /// While it may not be confirmed the key stays with the field, as every other key does.
    private func returnConfirms(_ selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), model.canConfirm else { return false }
        confirm()
        return true
    }

    private func confirm() { if model.confirm() { close?.done() } }
}
