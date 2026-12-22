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

/// Which agent picker is open: one at a time, closed by ⎋ before Settings is, and by another tab.
enum SettingsPicker: Hashable { case agent(AgentKind), operatorAgent, oracleAgent }

extension Binding where Value == SettingsPicker? {
    func isOpen(_ picker: SettingsPicker) -> Binding<Bool> {
        Binding<Bool>(get: { wrappedValue == picker },
                      set: { if $0 { wrappedValue = picker } else if wrappedValue == picker { wrappedValue = nil } })
    }
}

extension View {
    /// How a tab's rows read inside its cards: the label beside its field, the explanations at a form's own size.
    func settingsForm() -> some View {
        environment(\.formLabels, FormLabels(columnWidth: Sheet.settingsWidth - 2 * (Space.margin + Space.block)))
            .environment(\.helpStyle, Typography.caption)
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

struct SettingsView: View {
    /// What the Interface tab opens on, and where Save puts the badge switches: the sidebar's rows
    /// read them there, so they redraw without a relaunch.
    let preferences: InterfacePreferences
    /// Stores the switch and, when it moved, applies it to iTerm2.
    let setMatchItermBackground: (Bool) -> Void
    /// Stores the size and, when it moved, redraws the sidebar and resizes its window. Called as a
    /// size is picked, so the sidebar beside the window follows at once, and by Cancel to put back
    /// `openingSize`.
    let setInterfaceSize: (InterfaceSize) -> Void
    /// The size Settings opened on, which Cancel restores.
    private let openingSize: InterfaceSize
    /// Handed to the Agents tab, which is its one observer: this view only starts its load and
    /// its save, so a probe landing redraws that tab and not the whole sheet.
    let harnessModel: HarnessSettingsModel
    /// Where the Agents tab reads the installed CLIs and Claude's configuration path.
    let agents: AgentIntegrations
    /// The live state of the chain to iTerm2. A closure rather than a value so this view's own body
    /// reads the controller, and the card follows a reconnect while Settings is open.
    let itermConnection: () -> ItermConnection
    /// Asks the helper for a fresh snapshot and reads iTerm2's own installation and API setting.
    let checkIterm: () async -> ItermEnvironment
    /// How its window closes; none in a drawing.
    @Environment(\.formClose) private var close
    /// The Integrations tab's fields and tests, kept from the first init of a presentation.
    @State private var integrations: IntegrationSettingsModel
    /// Settings › Operator's edits, staged until Save and handed to the Operator tab, its one
    /// observer. Made once per presentation, as the sheet's task starts, not in `init`, which SwiftUI
    /// runs again on every redraw of the view that presents it; a test or a snapshot hands one in.
    @State var operatorSettings: OperatorSettingsModel?
    @State var tab: SettingsTab = .agents
    @State var openPicker: SettingsPicker?
    @State var matchItermBackground: Bool
    @State var badgeDetails: BadgeDetails
    @State var interfaceSize: InterfaceSize
    @State private var result: String? = nil
    @State private var itermEnvironment: ItermEnvironment? = nil
    @State private var itermTesting: Bool = false
    /// Backpack Mode: the Mac card shows its setup live.
    let backpack: BackpackController
    /// Claude Code's and Codex's Messaging, read for as long as Settings is open.
    let messaging: MessagingChecks
    /// The CLI versions this build was checked with (`compat/verified.json`), a line on each agent's card.
    let verified: CompatVerified
    /// Where it was asked for: a tab, or an agent's card, scrolled to on Agents (`SheetCoordinator.presentSettings(tab:agent:)`).
    let opening: SettingsOpening

    init(jiraConfig: JiraConfig?, gitLabConfig: GitLabConfig?, gitHubConfig: GitHubConfig? = nil,
         preparedIntegrations: IntegrationSettingsState = .empty, harnessModel: HarnessSettingsModel,
         // The default is for previews and tests only: the app must pass its own integrations.
         agents: AgentIntegrations = .inert(),
         messaging: MessagingChecks = .inert(),
         verified: CompatVerified = .bundled(),
         itermConnection: @escaping () -> ItermConnection,
         checkIterm: @escaping () async -> ItermEnvironment,
         preferences: InterfacePreferences,
         setMatchItermBackground: @escaping (Bool) -> Void,
         setInterfaceSize: @escaping (InterfaceSize) -> Void,
         opening: SettingsOpening? = nil,
         initialTab: SettingsTab? = nil,
         testRecord: ServiceTestRecord = .shared,
         // Asks before a saved key is reused; without one, as in previews and snapshots, nothing is approved.
         prompter: (any Prompter)? = nil,
         backpack: BackpackController = .inert(),
         operatorSettings: OperatorSettingsModel? = nil) {
        let opening = opening ?? SettingsOpening(tab: initialTab)
        self.opening = opening
        _tab = State(initialValue: opening.tab
                     ?? .opening(iterm: itermConnection(), serviceTestFailed: testRecord.anyFailed))
        self.harnessModel = harnessModel
        self.agents = agents
        self.messaging = messaging
        self.verified = verified
        _operatorSettings = State(initialValue: operatorSettings)
        _integrations = State(initialValue: IntegrationSettingsModel(jira: jiraConfig, gitLab: gitLabConfig, gitHub: gitHubConfig,
                                                                     defaults: preferences.defaults,
                                                                     prepared: preparedIntegrations,
                                                                     prompter: prompter,
                                                                     record: testRecord))
        self.itermConnection = itermConnection
        self.checkIterm = checkIterm
        self.preferences = preferences
        self.setMatchItermBackground = setMatchItermBackground
        self.setInterfaceSize = setInterfaceSize
        _matchItermBackground = State(initialValue: preferences.matchItermBackground)
        _badgeDetails = State(initialValue: preferences.badgeDetails)
        _interfaceSize = State(initialValue: preferences.interfaceSize)
        openingSize = preferences.interfaceSize
        self.backpack = backpack
    }

    var body: some View {
        // Around the sheet, so the Agents pane can scroll the sheet's own scroll view to a card.
        ScrollViewReader { scroll in sheet(scroll) }
    }

    private func sheet(_ scroll: ScrollViewProxy) -> some View {
        SheetLayout(title: "Settings", width: Sheet.settingsWidth, height: .fixed(Sheet.windowHeight), titleTop: Pane.gutter, headerEndsInTabs: true) {
            tabBar.padding(.top, Space.base)
        } content: {
            settingsContent(scroll).settingsForm()
                // A click anywhere closes Instructions' `/` popup, as one elsewhere in a pane does.
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { operatorSettings?.completions.close() })
        } footer: {
            SheetFooter(primary: "Save", closeList: closeOpenList, cancel: { close?.cancel() },
                        submit: { if save() { close?.done() } }) {
                if let result { Text(result).font(Typography.caption).foregroundStyle(Palette.muted).lineLimit(2) }
            }
        }
        // ⌘1–⌘4, on hidden buttons: a view carries one shortcut, and the tab bar's tabs are
        // not buttons of their own.
        .modifier(TabShortcuts(items: SettingsTab.allCases, title: \.rawValue, key: \.key, select: select))

        .onChange(of: openPicker) { _, picker in if picker != nil { operatorSettings?.completions.close() } }
        .onChange(of: opening.asks) { if let asked = opening.tab { select(asked) } }

        // A result is only true for the moment it was taken, so every opening checks again rather
        // than showing a remembered answer: iTerm2, each saved service, every harness and the Mac.
        // The Operator's profile is read beside them, so a slow catalogue holds none of them up.
        .task {
            testIterm()
            integrations.testConfigured()
            let operatorSettings = self.operatorSettings ?? agents.operatorSettings()
            if self.operatorSettings == nil { self.operatorSettings = operatorSettings }
            async let profile: Void = operatorSettings.loadIfNeeded()
            async let harnesses: Void = harnessModel.load()
            async let mac: Void = backpack.refreshSetup()
            _ = await (profile, harnesses, mac)
        }
        // The delivery check's file and the agents' versions, read again while Settings is open: a
        // check run by hand, or by Run check, reaches its card without reopening Settings.
        .task { await messaging.watch() }
    }

    /// ⎋ closes an open agent picker or Instructions' `/` popup, and only then Settings: they are the
    /// footer's to close, because the footer's hidden ⎋ button hears the key first.
    private func closeOpenList() -> Bool {
        if openPicker != nil { openPicker = nil; return true }
        guard let completions = operatorSettings?.completions, completions.isOpen else { return false }
        completions.close()
        return true
    }

    private func settingsContent(_ scroll: ScrollViewProxy) -> some View {
        Group {
            switch tab {
            case .agents: HarnessSettingsPane(model: harnessModel, agents: agents, messaging: messaging, verified: verified,
                                                 openPicker: $openPicker, focus: opening.agent, scroll: scroll)
            case .operator: if let operatorSettings { OperatorSettingsPane(model: operatorSettings, openPicker: $openPicker) }
            case .integrations: integrationSettings
            case .interface:
                InterfaceSettingsPane(matchItermBackground: $matchItermBackground,
                                      badgeDetails: $badgeDetails,
                                      interfaceSize: Binding(get: { interfaceSize }, set: { pickInterfaceSize($0) }))
            }
        }
    }

    /// Underline tabs on the header's rule (`TabBar`), ← and → among them while it has the keyboard; a
    /// pick clears the result, as ⌘1–⌘4 do.
    private var tabBar: some View {
        TabBar(values: SettingsTab.allCases, selection: Binding(get: { tab }, set: { select($0) })) { item in
            Text(item.rawValue)
        }
    }

    /// Core first — what AiTerm needs from this machine: iTerm2, then the Mac Backpack Mode keeps
    /// awake — then the optional services.
    /// Full-height snapshots render its initialized fixture state without starting the sheet's tasks.
    var integrationSettings: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            SettingsSection("Core") {
                ItermSettingsCard(card: ItermCardPresentation.card(for: itermConnection(), environment: itermEnvironment,
                                                                   testing: itermTesting))
                MacSettingsCard(backpack: backpack)
            }
            SettingsSection("Services") {
                ServiceCard(title: "Jira", service: .jira, connection: integrations.jira) { fields in
                    FormRow("Site URL") { Input(placeholder: "https://yourcompany.atlassian.net", text: fields.site) }
                    FormRow("Email") { Input(placeholder: "you@company.com", text: fields.email) }
                    FormRow("API token") { savedKeyButton(integrations.jira) } content: {
                        Input(placeholder: "Atlassian API token", text: fields.token, secure: true)
                        savedKeyHelp(fields.wrappedValue)
                        if !fields.wrappedValue.token.isEmpty { HelpText("Save stores your token in Keychain.") }
                    }
                }
                ServiceCard(title: "GitLab", service: .gitlab, connection: integrations.gitLab) { fields in
                    FormRow("Host URL") { Input(placeholder: "https://gitlab.com", text: fields.host) }
                    FormRow("Access token") { savedKeyButton(integrations.gitLab) } content: {
                        Input(placeholder: "Personal access token", text: fields.token, secure: true)
                        savedKeyHelp(fields.wrappedValue)
                        HelpText("Reading merge requests and issues needs read_api. An operator that opens or merges merge requests needs api.")
                        if !fields.wrappedValue.token.isEmpty { HelpText("Save stores your token in Keychain.") }
                    }
                }
                ServiceCard(title: "GitHub", service: .github, connection: integrations.gitHub) { fields in
                    FormRow("Access token") {
                        Input(placeholder: "Fine-grained or classic personal access token", text: fields.token, secure: true)
                        HelpText("Needs read access to pull requests. An operator that opens or merges them needs write access to pull requests and contents, and read access to administration to see branch protection.")
                        if !fields.wrappedValue.token.isEmpty { HelpText("Save stores your token in Keychain.") }
                    }
                }
            }
        }
    }

    /// Offered under the token's label for a key saved before origins were bound. The native question it opens names the
    /// server; nothing is sent or stored before it is answered.
    @ViewBuilder
    private func savedKeyButton<Fields: ServiceFields>(_ connection: ServiceConnection<Fields>) -> some View {
        if connection.canUseSavedKey {
            Button("Use Saved Key…") { Task { await connection.useSavedKey() } }
                .buttonStyle(.push(.secondary)).controlSize(.small)
        }
    }

    /// Says which server an approved saved key is for; the key itself is never shown.
    @ViewBuilder
    private func savedKeyHelp<Fields: ServiceFields>(_ fields: Fields) -> some View {
        if fields.usesSavedKey, let key = fields.savedKey {
            HelpText("Uses the saved key for \(key.origin). Save stores it approved for that server.")
        }
    }

    /// A tab picked by the bar or its key; the footer's result was about the tab left behind.
    private func select(_ item: SettingsTab) {
        tab = item
        result = nil
        openPicker = nil
        operatorSettings?.completions.close()
    }

    /// Validates integrations before committing the agents' defaults and the Operator's profile,
    /// so a refused save changes nothing those read. The agents' defaults go first: a profile not
    /// saved yet follows Claude's default, and the Save that first writes it takes that default as
    /// this Save leaves it, not as it was when Settings opened.
    /// Internal, not private, for `settingsSavesTheAgentsDefaultsBeforeTheOperatorsProfile`.
    func save() -> Bool {
        if let failure = integrations.save() { tab = .integrations; result = failure; return false }
        saveInterface()
        harnessModel.save()
        operatorSettings?.save(confirmOracleOff: tab == .operator)
        return true
    }

    /// Sidebar size is the one preference applied before Save: the sidebar stands beside the window,
    /// so the size shows there as it is picked.
    func pickInterfaceSize(_ size: InterfaceSize) {
        interfaceSize = size
        setInterfaceSize(size)
    }

    /// What its window's close, by any way but Save, comes with (`SettingsWindow`): nothing is kept, so a size picked
    /// since it opened is put back.
    func cancel() {
        setInterfaceSize(openingSize)
        harnessModel.dropPicks()
    }

    /// The Interface tab has nothing to validate, so it is stored and applied as it stands.
    func saveInterface() {
        setMatchItermBackground(matchItermBackground)
        preferences.badgeDetails = badgeDetails
        setInterfaceSize(interfaceSize)
    }

    /// The card follows `itermConnection` on its own; the test only refreshes it and the parts of
    /// iTerm2 the helper cannot see.
    private func testIterm() {
        itermTesting = true
        Task {
            itermEnvironment = await checkIterm()
            itermTesting = false
        }
    }
}

#if DEBUG
extension SettingsView {
    /// The sheet with iTerm2's check already answered: the test it runs on opening lands after
    /// `ImageRenderer` has drawn. For the snapshots.
    func seeded(itermEnvironment: ItermEnvironment) -> Self {
        var settings = self
        settings._itermEnvironment = State(initialValue: itermEnvironment)
        return settings
    }

    func seeded(openPicker: SettingsPicker) -> Self {
        var settings = self
        settings._openPicker = State(initialValue: openPicker)
        return settings
    }
}
#endif

/// A service's Settings card — Jira, GitLab or GitHub: its mark, its connection's status line, a trailing
/// Disconnect while it holds saved credentials, and the fields `content` lays out from the
/// connection's own binding. It alone reads the connection, so an edit or a test answer redraws
/// this card and not the window.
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
            VStack(alignment: .leading, spacing: Space.gap) { content($connection.fields) }
        }
    }
}
