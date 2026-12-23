import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

/// One field, one name. The sheet behind New terminal, Add divider and the renames of a task, a
/// review, a terminal and a divider: every flow whose whole question is "what should this be
/// called?".
///
/// Creation sheets end in a closing block. Renames retain their subtitle. A sheet that opens
/// a window — New terminal — ends its content with its `DestinationLine`. It is as tall as that content,
/// never past `Sheet.height` (`SheetHeight.fitting`): one field does not stand in an empty sheet.
///
/// It is a pattern, not a primitive: it composes `SheetLayout` and `SheetFooter`, which encode
/// where *this app* puts a sheet's nav, content and actions.
struct NameSheet: View {
    let title: String
    let subtitle: String?
    let fieldLabel: String
    let placeholder: String
    let help: String?
    let destination: Destination?
    let closing: ((String) -> String)?
    let confirmLabel: String
    let canSubmit: Bool
    let submit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(title: String, subtitle: String? = nil, fieldLabel: String, placeholder: String, help: String? = nil,
         destination: Destination? = nil, closing: ((String) -> String)? = nil, confirmLabel: String, initialName: String, canSubmit: Bool,
         submit: @escaping (String) -> Void) {
        self.title = title; self.subtitle = subtitle; self.fieldLabel = fieldLabel; self.placeholder = placeholder
        self.help = help; self.destination = destination; self.closing = closing
        self.confirmLabel = confirmLabel; self.canSubmit = canSubmit; self.submit = submit
        _name = State(initialValue: initialName)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SheetLayout(title: title, height: .fitting(upTo: Sheet.height)) {
            if let subtitle { SheetSubtitle(subtitle) }
        } content: {
            VStack(alignment: .leading, spacing: Space.section) {
                FormRow(fieldLabel) {
                    Input(placeholder: placeholder, text: $name, onCommand: returnSubmits)
                    if let help { HelpText(help) }
                }
                if let closing {
                    PaneSummary {
                        if let destination { DestinationLine(destination) }
                        Text(closing(trimmed))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(Space.inset).raisedCard()
                }
            }
        } footer: {
            SheetFooter(primary: confirmLabel, canSubmit: canSubmit, cancel: { dismiss.afterThisEvent() }, submit: confirm)
        }
    }

    /// A plain ↩ in the field presses the primary button, as the sheet asks one question; with
    /// `canSubmit` false the key stays with the field. Every other key is the field's.
    private func returnSubmits(_ selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), canSubmit else { return false }
        confirm()
        return true
    }

    /// The name reaches `submit` trimmed. What an empty one means is the caller's business: a new
    /// terminal falls back to its suggestion, a divider draws a plain rule, a renamed task or
    /// terminal keeps its name.
    private func confirm() {
        guard canSubmit else { return }
        submit(trimmed)
        dismiss.afterThisEvent()
    }
}

extension NameSheet {
    /// Add divider, between projects, as the sidebar and the snapshots both build it.
    static func newDivider(canSubmit: Bool, submit: @escaping (String) -> Void) -> NameSheet {
        NameSheet(title: "Add divider",
                  fieldLabel: "Name (optional)", placeholder: "Heading for the projects under it", help: "Empty: a plain line.",
                  closing: { $0.isEmpty ? "Adds a plain line between projects." : "Adds a heading over the projects under it." },
                  confirmLabel: "Add Divider", initialName: "", canSubmit: canSubmit, submit: submit)
    }

    /// Rename a task, a review, a terminal or a divider: the copy is the target's own.
    static func rename(_ target: AppController.RenameTarget, canSubmit: Bool,
                       submit: @escaping (String) -> Void) -> NameSheet {
        NameSheet(title: target.title, subtitle: target.subtitle, fieldLabel: target.fieldLabel,
                  placeholder: target.name, confirmLabel: "Rename", initialName: target.name,
                  canSubmit: canSubmit, submit: submit)
    }

    /// New terminal: the name the sidebar row carries, and nothing else — a terminal opens in the
    /// project folder and starts no agent, unlike `NewTaskSheet`'s four steps. Its iTerm2 tabs are
    /// titled with their branch, as every AiTerm window's are, not with this name.
    ///
    /// The suggestion and the branch are computed by `SheetCoordinator.presentNewTerminal(project:)`
    /// and passed in: SwiftUI re-creates a sheet's root view on every state change of the
    /// presenting view, so a name computed here would jump back to the suggestion mid-typing and
    /// the branch would be looked up on every one of those rebuilds. `branch` is the
    /// project's checked-out one, for the destination line: terminals run in the repository itself,
    /// not in a worktree, so there is nothing to derive it from but the repo.
    static func newTerminal(project: Project, suggestedName: String, branch: String, canCreate: Bool,
                            createTerminal: @escaping (String) -> Void) -> NameSheet {
        NameSheet(title: "New terminal in \(project.name)",
                  fieldLabel: "Name", placeholder: TerminalItem.defaultName,
                  destination: .projectFolder(project, branch: branch), closing: { _ in "Opens a shell in iTerm2. No agent starts." }, confirmLabel: "Create Terminal",
                  initialName: suggestedName, canSubmit: canCreate,
                  // An emptied field is not an error: `newTerminal(project:name:)` falls back to
                  // the same suggestion this sheet opened with.
                  submit: createTerminal)
    }
}
