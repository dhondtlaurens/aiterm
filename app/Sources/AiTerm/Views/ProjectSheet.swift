import SwiftUI
import AiTermUI
import AiTermCore

struct ProjectSheet: View {
    @Bindable var model: ProjectSheetModel
    @State private var open = false
    @Environment(\.dismiss) private var dismiss
    private var providerName: String {
        switch model.preparation.project.provider {
        case .gitlab: "GitLab"
        case .github: "GitHub"
        case .git: "Git"
        case .none: "Folder"
        }
    }
    var body: some View {
        SheetLayout(title: model.title, height: .fitting(upTo: Sheet.height), onBackgroundTap: { open = false }) {
            if model.editing {
                HStack(spacing: Space.snug) {
                    Text(model.preparation.project.path).font(Typography.monoCode)
                        .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                        .help(model.preparation.project.path)
                    if let branch = model.preparation.defaultBranch {
                        Text("· " + providerName).font(Typography.caption)
                        Text("· " + branch).font(Typography.monoCode)
                    }
                }.foregroundStyle(Palette.muted)
            }
        } content: {
            FrontToBackStack(spacing: Space.block) {
                if !model.editing {
                    FormField("Folder") {
                        HStack(spacing: Space.gap) {
                            Text(model.preparation.project.path).font(Typography.monoCode).foregroundStyle(Palette.text)
                                .lineLimit(1).truncationMode(.middle).help(model.preparation.project.path)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Choose…") { Task { await model.chooseFolder() } }.buttonStyle(PushButtonStyle(.secondary))
                                .disabled(model.preparing || model.saving)
                        }
                        if model.preparing { HelpText("Reading the folder…") }
                        else if let error = model.error { HelpText(error, tone: .warning) }
                        else { HelpText("\(providerName) · \(model.preparation.defaultBranch ?? "No default branch yet")") }
                    }
                }
                FormField("Jira projects (optional)") {
                    ChipsPicker(placeholder: "Add a Jira project", picks: model.linked, open: $open, matches: model.matches,
                                mark: { _ in .brand(Palette.jira) }, label: { $0.key + " · " + $0.name },
                                row: { PickerResultRow(mark: .brand(Palette.jira), key: $0.key, keyWidth: Size.pickerProjectKey, title: $0.name, detail: nil) },
                                onPick: { model.linked.append($0) }, onRemove: { item in model.linked.removeAll { $0.id == item.id } })
                    HelpText("New Task looks for tickets here, and signals start these projects’ tickets in \(model.preparation.project.name). Empty: New Task searches every Jira project.")
                    if model.loading { HelpText("Loading Jira projects…") }
                    else if let error = model.loadingError { HelpText(error, tone: .warning) }
                }
                FormField("SSH connections (optional)", accessory: {
                    Button("Add Connection") { model.addConnection() }.buttonStyle(.push(.secondary)).controlSize(.small)
                        .disabled(model.saving)
                }) {
                    ForEach($model.connections) { $draft in connectionRow($draft) }
                    HelpText("Hosts come from ~/.ssh/config, so their forwards and jump hosts stay there. A switched-on connection runs ssh -N in the background until you switch it off or quit AiTerm.")
                    if let issue = model.connectionIssue { HelpText(issue, tone: .warning) }
                }
                if !model.editing, model.preparation.canImport {
                    DescriptionToggle(model.preparation.worktrees.count == 1 ? "Import its worktree as a task" : "Import its \(model.preparation.worktrees.count) worktrees as tasks", isOn: $model.importWorktrees,
                                      help: "They show under \(model.preparation.project.name). No agent starts.")
                }
                if let issue = model.preparation.importIssue { HelpText(issue.reason ?? issue.title, tone: .warning) }
                if model.editing, let error = model.error { HelpText(error, tone: .warning) }
                CreationClosingBlock { Text(model.closing).font(Typography.body).foregroundStyle(Palette.text) }
            }
        } footer: {
            SheetFooter(primary: model.editing ? "Save" : "Add Project", canSubmit: model.canSave,
                        closeList: { if open { open = false; return true }; return false },
                        cancel: { if !model.saving { dismiss.afterThisEvent() } },
                        submit: { Task { if await model.save() { dismiss() } } })
        }
        .interactiveDismissDisabled(model.saving)
        .task { await model.loadProjects() }
        .task { await model.loadDefaultBranchName() }
        .task { await model.loadConnectionHosts() }
    }

    /// Name, host and auth on one line; a password connection's password on the line below, under the host.
    @ViewBuilder private func connectionRow(_ draft: Binding<ConnectionDraft>) -> some View {
        let choices = model.hostChoices(for: draft.wrappedValue)
        VStack(alignment: .leading, spacing: Space.snug) {
            HStack(spacing: Space.gap) {
                Input(placeholder: "Name", text: draft.name).frame(width: Sheet.connectionNameWidth)
                Select(values: choices.isEmpty ? [""] : choices, selection: draft.host,
                       label: { $0.isEmpty ? "No hosts in ~/.ssh/config" : $0 }, monospaced: true)
                Select(values: SSHConnection.Auth.allCases, selection: draft.auth,
                       label: { $0 == .config ? "SSH config" : "Password" })
                PickerClearButton(help: "Remove this connection",
                                  accessibilityLabel: "Remove \(draft.wrappedValue.name.isEmpty ? "connection" : draft.wrappedValue.name)") {
                    model.removeConnection(draft.wrappedValue.id)
                }
            }
            if draft.wrappedValue.auth == .password {
                // Between the name's column and the remove button's, which a hidden one holds.
                HStack(spacing: Space.gap) {
                    Color.clear.frame(width: Sheet.connectionNameWidth, height: 0)
                    Input(placeholder: draft.wrappedValue.hasSavedPassword ? "Saved in the Keychain" : "Password",
                          text: draft.password, secure: true)
                    PickerClearButton(help: "", action: {}).hidden().accessibilityHidden(true)
                }
            }
        }
    }
}

#if DEBUG
extension ProjectSheet {
    func seeded(open: Bool) -> Self {
        var sheet = self; sheet._open = State(initialValue: open); return sheet
    }
}
#endif
