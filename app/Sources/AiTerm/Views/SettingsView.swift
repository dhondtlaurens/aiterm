import SwiftUI
import AiTermUI
import AiTermCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case agents = "Agents"
    case `operator` = "Operator"
    case integrations = "Integrations"
    case interface = "Interface"
    var id: Self { self }

    /// ⌘1–⌘4 pick the tabs in the order the tab bar draws them.
    var key: KeyEquivalent {
        KeyEquivalent(Character(String(Self.allCases.firstIndex(of: self)! + 1)))
    }

    /// The tab Settings opens on: Integrations while something there is broken — iTerm2 is not
    /// connected, or a saved service's last test failed — and Agents otherwise. It is decided once,
    /// from what is known as Settings opens; a test answering afterwards never switches the tab.
    static func opening(iterm: ItermConnection, serviceTestFailed: Bool) -> SettingsTab {
        guard case .connected = iterm, !serviceTestFailed else { return .integrations }
        return .agents
    }
}

extension SettingsTab {
    /// The tab's sheet of the stack in the header.
    var mark: StackMark {
        switch self {
        case .agents: .sign(.agents)
        case .operator: .sign(.chat)
        case .integrations: .sign(.plug)
        case .interface: .sign(.panels)
        }
    }
}

/// Which agent picker is open: one at a time, closed by ⎋ before Settings is, and by another tab.
enum SettingsPicker: Hashable { case agent(AgentKind), operatorAgent, oracleAgent }

extension Binding where Value == SettingsPicker? {
    func isOpen(_ picker: SettingsPicker) -> Binding<Bool> {
        Binding<Bool>(get: { wrappedValue == picker },
                      set: { if $0 { wrappedValue = picker } else if wrappedValue == picker { wrappedValue = nil } })
    }
}

/// A service's connection test, held per card so its answer lands on that card. It runs when
/// Settings opens and again shortly after the card's fields stop changing; there is no Test button.
enum ConnectionTest: Equatable {
    case running
    case connected(String)
    case failed(String)
}

enum IntegrationCardPresentation {
    static func status(configured: Bool, test: ConnectionTest?) -> SettingsStatus {
        switch test {
        case .running: SettingsStatus(.idle, "Testing…")
        case .connected(let name): SettingsStatus(.ready, "Connected as \(name)")
        case .failed(let explanation): SettingsStatus(.attention, explanation)
        case nil: SettingsStatus(.idle, configured ? "Not tested yet" : "Not set up")
        }
    }
}

/// Settings in the pane window: four tabs that are one form, with one Save. Everything it holds is its model's, so it is
/// drawn again as it was left.
struct SettingsView: View {
    @Bindable var model: SettingsModel
    @Environment(\.formClose) private var close
    static let atOnce = "Install and Run check take effect immediately; Cancel does not undo them."

    var body: some View {
        TabbedPane(title: "Settings", tabs: SettingsTab.allCases, name: \.rawValue, mark: \.mark,
                   selection: Binding(get: { model.tab }, set: { model.select($0) }), onGround: { while model.closeList() {} }) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                // A click on a card's own words closes Instructions' `/` popup too, as one elsewhere in the pane does.
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { model.operatorSettings.completions.close() })
        } footer: {
            // ⎋ closes an open list first, and only then leaves: Settings closes, or stays with what is unsaved in it.
            ListPaneFooter(closeList: model.closeList) {
                Button("Cancel") { close?.cancel() }
                Group {
                    if let refusal = model.refusal { HelpText(refusal, tone: .warning) } else if model.tab == .agents { HelpText(Self.atOnce) }
                }
                .environment(\.helpStyle, Typography.caption).padding(.leading, Space.tight)
            } primary: {
                SheetPrimaryButton(title: "Save") { if model.save() { close?.done() } }
            }
        }
        // ⌘1–⌘4, on hidden buttons: a view carries one shortcut, and the tab bar's tabs are
        // not buttons of their own.
        .modifier(TabShortcuts(items: SettingsTab.allCases, title: \.rawValue, key: \.key, select: model.select))
        .task { model.start() }
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .agents: HarnessSettingsPane(model: model.harnessModel, agents: model.agents, messaging: model.messaging, verified: model.verified,
                                          openPicker: $model.openPicker, card: $model.card)
        case .operator: OperatorSettingsPane(model: model.operatorSettings, openPicker: $model.openPicker)
        case .integrations: IntegrationSettingsPane(model: model)
        case .interface:
            InterfaceSettingsPane(matchItermBackground: $model.matchItermBackground, badgeDetails: $model.badgeDetails,
                                  interfaceSize: Binding(get: { model.interfaceSize }, set: { model.pickInterfaceSize($0) }))
        }
    }
}

/// The Integrations tab. Core first — what AiTerm needs from this machine: iTerm2, then the Mac Backpack Mode keeps
/// awake — then the optional services.
struct IntegrationSettingsPane: View {
    let model: SettingsModel

    var body: some View {
        let integrations = model.integrations
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection("Core") {
                ItermSettingsCard(card: ItermCardPresentation.card(for: model.itermConnection(), environment: model.itermEnvironment,
                                                                   testing: model.itermTesting))
                MacSettingsCard(backpack: model.backpack)
            }
            SettingsSection("Services", follows: true) {
                ServiceCard(title: "Jira", service: .jira, connection: integrations.jira) { fields in
                    FormRow("Site URL") { Input(placeholder: "https://yourcompany.atlassian.net", text: fields.site) }
                    FormRow("Email") { Input(placeholder: "you@company.com", text: fields.email) }
                    FormRow("API token") {
                        HStack(spacing: Space.base) {
                            Input(placeholder: "Atlassian API token", text: fields.token, secure: true)
                            savedKeyButton(integrations.jira)
                        }
                        savedKeyHelp(fields.wrappedValue)
                        if integrations.jira.hasEdits, !fields.wrappedValue.token.isEmpty { HelpText("Save stores your token in Keychain.") }
                    }
                }
                ServiceCard(title: "GitLab", service: .gitlab, connection: integrations.gitLab) { fields in
                    FormRow("Host URL") { Input(placeholder: "https://gitlab.com", text: fields.host) }
                    FormRow("Access token") {
                        HStack(spacing: Space.base) {
                            Input(placeholder: "Personal access token", text: fields.token, secure: true)
                            savedKeyButton(integrations.gitLab)
                        }
                        savedKeyHelp(fields.wrappedValue)
                        HelpText("Reading merge requests and issues needs read_api. An operator that opens or merges merge requests needs api.")
                        if integrations.gitLab.hasEdits, !fields.wrappedValue.token.isEmpty { HelpText("Save stores your token in Keychain.") }
                    }
                }
                ServiceCard(title: "GitHub", service: .github, connection: integrations.gitHub) { fields in
                    FormRow("Access token") {
                        Input(placeholder: "Fine-grained or classic personal access token", text: fields.token, secure: true)
                        HelpText("Needs read access to pull requests. An operator that opens or merges them needs write access to pull requests and contents, and read access to administration to see branch protection.")
                        if integrations.gitHub.hasEdits, !fields.wrappedValue.token.isEmpty { HelpText("Save stores your token in Keychain.") }
                    }
                }
            }
        }
    }

    /// Offered beside the token's field for a key saved before origins were bound. The native question it opens names the
    /// server; nothing is sent or stored before it is answered.
    @ViewBuilder
    private func savedKeyButton<Fields: ServiceFields>(_ connection: ServiceConnection<Fields>) -> some View {
        if connection.canUseSavedKey {
            Button("Use Saved Key…") { Task { await connection.useSavedKey() } }.buttonStyle(.push(.secondary)).fixedSize()
        }
    }

    /// Says which server an approved saved key is for; the key itself is never shown.
    @ViewBuilder
    private func savedKeyHelp<Fields: ServiceFields>(_ fields: Fields) -> some View {
        if fields.usesSavedKey, let key = fields.savedKey {
            HelpText("Uses the saved key for \(key.origin). Save stores it approved for that server.")
        }
    }
}

/// A service's Settings card — Jira, GitLab or GitHub: its mark, its connection's status line, a trailing
/// Disconnect while it holds saved credentials, and the fields `content` lays out from the
/// connection's own binding. It alone reads the connection, so an edit or a test answer redraws
/// this card and not the pane.
struct ServiceCard<Fields: ServiceFields, Content: View>: View {
    let title: String
    let service: IntegrationMark.Service
    @Bindable var connection: ServiceConnection<Fields>
    @ViewBuilder let content: (Binding<Fields>) -> Content

    var body: some View {
        SettingsCard(title: title, status: connection.status) {
            IntegrationMark(service: service, size: Size.control)
        } chips: {
            EmptyView()
        } actions: {
            if connection.canDisconnect {
                Button("Disconnect") { connection.disconnect() }
            }
        } content: {
            content($connection.fields)
        }
    }
}
