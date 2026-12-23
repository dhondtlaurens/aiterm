import SwiftUI
import AiTermUI
import AiTermCore

/// Add and Edit Project, in a pane of one step: the folder (chosen, or under the title of a project already added), its
/// Jira projects, its SSH connections and, for a new one, the worktrees it brings along.
struct ProjectSheet: View {
    @Bindable var model: ProjectSheetModel
    @State private var open = false

    private var provider: String {
        switch model.preparation.project.provider {
        case .gitlab: "GitLab"
        case .github: "GitHub"
        case .git: "Git"
        case .none: "Folder"
        }
    }

    var body: some View {
        SteppedPane(title: model.title, summary: model.editing ? summary : nil, steps: [step], step: $model.step,
                    createLabel: model.editing ? "Save" : "Add Project", creating: model.saving, create: model.save) {
            FormCard {
                if !model.editing { folder }
                jira
                connections
                if !model.editing { worktrees }
            }
            .disabled(model.saving)
        } following: {
            PaneSummary { Text(model.closing) }
        } notices: {
            if let error = model.error { Notice(title: error) }
        }
        .task { await model.loadProjects() }
        .task { await model.loadDefaultBranchName() }
        .task { await model.loadConnectionHosts() }
    }

    private var step: Step {
        Step(name: "", canAdvance: model.canSave, closeList: {
            guard open else { return false }
            open = false
            return true
        }, mark: .sign(.folder), hasFollowing: true)
    }

    /// Where a project already added is, under the pane's title: its folder, its host and its default branch.
    private var summary: Text {
        let path = Text(model.preparation.project.path.abbreviatedHome).font(Typography.mono.font)
        guard let branch = model.preparation.defaultBranch else { return Text("\(path) · \(provider)") }
        return Text("\(path) · \(provider) · \(Text(branch).font(Typography.mono.font))")
    }

    private var folder: some View {
        FormRow("Folder") {
            HStack(spacing: Space.gap) {
                Text(model.preparation.project.path.abbreviatedHome).font(Typography.monoCode).foregroundStyle(Palette.text)
                    .lineLimit(1).truncationMode(.middle).help(model.preparation.project.path)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Choose…") { Task { await model.chooseFolder() } }.buttonStyle(.push(.secondary)).disabled(model.preparing)
            }
            HelpText(model.preparing ? "Reading the folder…" : "\(provider) · \(model.preparation.defaultBranch ?? "No default branch yet")")
        }
    }

    private var jira: some View {
        FormRow("Jira projects") {
            ChipsPicker(placeholder: "Add a Jira project", picks: model.linked, open: $open, matches: model.matches,
                        mark: { _ in .brand(Palette.jira) }, words: { PickWords(key: $0.key, title: $0.name) },
                        row: { PickerResultRow(mark: .brand(Palette.jira), key: $0.key, keyWidth: Size.pickerProjectKey, title: $0.name, detail: nil) },
                        onPick: { model.linked.append($0) }, onRemove: { item in model.linked.removeAll { $0.id == item.id } },
                        query: $model.jiraQuery)
            HelpText("Optional. New Task looks for tickets here, and signals start these projects’ tickets in \(model.preparation.project.name). Empty: New Task searches every Jira project.")
            if model.loading { HelpText("Loading Jira projects…") }
            else if let error = model.loadingError { HelpText(error, tone: .warning) }
        }
    }

    private var connections: some View {
        EditableList(label: "SSH connections", addLabel: "Add Connection", items: model.connections, add: { model.addConnection() },
                     removeHelp: { $0.name.isEmpty ? "Remove this connection" : "Remove \($0.name)" },
                     remove: { model.removeConnection($0.id) }) { draft in
            connection(Binding(get: { model.connections.first { $0.id == draft.id } ?? draft }, set: { changed in
                if let index = model.connections.firstIndex(where: { $0.id == changed.id }) { model.connections[index] = changed }
            }))
        } notes: {
            if let issue = model.connectionIssue { HelpText(issue, tone: .warning) }
            HelpText("Optional. Hosts come from ~/.ssh/config, so their forwards and jump hosts stay there. A switched-on connection runs ssh -N in the background until you switch it off or quit AiTerm.")
        }
    }

    /// Name, host and auth on one line; a password connection's password on the line below, under the host.
    private func connection(_ draft: Binding<ConnectionDraft>) -> some View {
        let choices = model.hostChoices(for: draft.wrappedValue)
        return VStack(alignment: .leading, spacing: Space.snug) {
            HStack(spacing: Space.base) {
                Input(placeholder: "Name", text: draft.name).frame(width: Sheet.connectionNameWidth)
                Select(values: choices.isEmpty ? [""] : choices, selection: draft.host,
                       label: { $0.isEmpty ? "No hosts in ~/.ssh/config" : $0 }, monospaced: true)
                Select(values: SSHConnection.Auth.allCases, selection: draft.auth,
                       label: { $0 == .config ? "SSH config" : "Password" })
                    .frame(width: Sheet.connectionAuthWidth)
            }
            if draft.wrappedValue.auth == .password {
                Input(placeholder: draft.wrappedValue.hasSavedPassword ? "Saved in the Keychain" : "Password", text: draft.password, secure: true)
                    .padding(.leading, Sheet.connectionNameWidth + Space.base)
            }
        }
    }

    @ViewBuilder private var worktrees: some View {
        let count = model.preparation.worktrees.count, issue = model.preparation.importIssue
        if model.preparation.canImport || issue != nil {
            FormRow("Worktrees") {
                if model.preparation.canImport {
                    CheckRow(count == 1 ? "Import its worktree as a task" : "Import its \(count) worktrees as tasks", isOn: $model.importWorktrees,
                             help: "They show under \(model.preparation.project.name). No agent starts.")
                }
                if let issue { HelpText(issue.reason ?? issue.title, tone: .warning) }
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
