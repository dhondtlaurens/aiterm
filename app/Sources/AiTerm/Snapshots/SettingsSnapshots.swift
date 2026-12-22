import SwiftUI
import AiTermUI
import AiTermCore

#if DEBUG
/// The Jira projects sheet and every Settings tab.
@MainActor
enum SettingsSnapshots {
    static var all: [Snapshot] {
        [
            // Two projects linked and the picker's list down, leaving them out. Seeded rather than
            // loaded: `loadProjects` runs from `.task`, which the renderer never waits for.
            Snapshot("edit-project.png") {
                projectSheet(editing: true, open: true)
            },
            // Its SSH connections: dev by the SSH config, prd by a password already in the Keychain.
            Snapshot("edit-project-ssh.png") { projectSheet(editing: true, open: false) },
            Snapshot("add-project.png") { projectSheet(editing: false, open: false) },
        // Operator’s full role groups are drawn by SignalSettingsSnapshots.
        ] + SettingsTab.allCases.filter { $0 != .operator }.map { tab in
            // A Jira site and email typed in, no token yet.
            Snapshot("settings-\(tab.rawValue.lowercased()).png") {
                let jira = JiraConfig(siteURL: URL(string: "https://example.atlassian.net")!, email: "you@example.com", token: "")
                return settings(jira: jira, iterm: .connected(version: "3.7.2"), environment: ready, tab: tab)
            }
        } + [
            // The window clips a tab to its height, and the Interface tab runs on past it into the
            // keyboard section, so the whole tab is drawn once more at full length, on the window's
            // ground and inside its margins.
            Snapshot("settings-interface-full.png") {
                let preferences = Fixture.preferences
                return InterfaceSettingsPane(matchItermBackground: .constant(preferences.matchItermBackground),
                                             badgeDetails: .constant(preferences.badgeDetails),
                                             interfaceSize: .constant(preferences.interfaceSize))
                    .settingsForm().padding(Space.margin).frame(width: Sheet.settingsWidth).background(Palette.surface)
            },
            // An agent's default picked: the picker over the cards, from its field.
            Snapshot("settings-agents-picker.png", hostedOnly: true) {
                settings(jira: nil, iterm: .connected(version: "3.7.2"), environment: ready, tab: .agents).seeded(openPicker: .agent(.codex))
            },
            Snapshot("settings-operator-picker.png", hostedOnly: true) {
                settings(jira: nil, iterm: .connected(version: "3.7.2"), environment: ready, tab: .operator,
                         operatorSettings: SignalSettingsSnapshots.model(off: false)).seeded(openPicker: .operatorAgent)
            },
            // The iTerm card's other shape: a broken link, and the numbered steps that mend it.
            Snapshot("settings-iterm-off.png") {
                let apiOff = ItermEnvironment(installed: true, pythonAPIEnabled: false)
                return settings(jira: nil, iterm: .waitingForIterm, environment: apiOff, tab: .integrations)
                    .seeded(itermEnvironment: apiOff)
            },
            Snapshot("settings-credential-mismatch.png") {
                let prepared = IntegrationSettingsState(
                    jira: .init(address: "https://jira-b.invalid", email: "person@example.invalid", hasSavedSetup: true,
                                state: .mismatched(CredentialOrigin(URL(string: "https://jira-a.invalid")!)!)),
                    gitLab: .init(address: "https://gitlab-b.invalid", hasSavedSetup: true,
                                  state: .mismatched(CredentialOrigin(URL(string: "https://gitlab-a.invalid")!)!)))
                return settings(jira: nil, iterm: .connected(version: "3.7.2"), environment: ready,
                                tab: .integrations, prepared: prepared).integrationSettings
                    .settingsForm().padding(Space.margin).frame(width: Sheet.settingsWidth).background(Palette.surface)
            },
            // Keys saved before origins were bound: Use Saved Key… on each token's label row.
            Snapshot("settings-credential-legacy.png") {
                let prepared = IntegrationSettingsState(
                    jira: .init(address: "https://jira-a.invalid", email: "person@example.invalid", hasSavedSetup: true,
                                state: .legacy(SavedKeyFingerprint("synthetic-legacy-jira"))),
                    gitLab: .init(address: "https://gitlab-a.invalid", hasSavedSetup: true,
                                  state: .legacy(SavedKeyFingerprint("synthetic-legacy-gitlab"))))
                return settings(jira: nil, iterm: .connected(version: "3.7.2"), environment: ready,
                                tab: .integrations, prepared: prepared).integrationSettings
                    .settingsForm().padding(Space.margin).frame(width: Sheet.settingsWidth).background(Palette.surface)
            },
        ]
    }

    static func projectSheet(editing: Bool, open: Bool = false, width: CGFloat = 1080) -> some View {
        ProjectSheet(model: projectModel(editing: editing)).seeded(open: open).frame(width: width, height: 860)
    }
    static func projectModel(editing: Bool) -> ProjectSheetModel {
        var project = Fixture().project
        project.path = "/Users/sam/Sites/acme-storefront"
        if editing {
            project.sshConnections = [SSHConnection(id: UUID(), name: "dev", host: "search-dev", auth: .config),
                                      SSHConnection(id: UUID(), name: "prd", host: "search-prd", auth: .password)]
        }
        let preparation = ProjectPreparation(project: project,
            worktrees: [Worktree(path: project.path + "/.worktrees/topic", branch: "feat/topic", lockReason: Worktree.taskLockReason)], defaultBranch: "main")
        let model = ProjectSheetModel(preparation: preparation, editing: editing, git: Fixture.git, canChange: { true }, inspect: { _ in preparation },
                                     chooseFolder: { nil }, loadProjects: { jiraProjects }, commit: { _, _ in })
        model.seedProjects(jiraProjects)
        model.seedHosts(["search-dev", "search-acc", "search-prd"])
        return model
    }
    /// Both project forms in the widest and the narrowest window.
    static var projectWidths: [Snapshot] {
        [1536, 608].flatMap { width in
            [true, false].map { editing in
                Snapshot("pane-\(editing ? "edit" : "add")-project-\(width).png", hostedOnly: true) { projectSheet(editing: editing, width: CGFloat(width)) }
            }
        }
    }

    private static let site = URL(string: "https://example.atlassian.net")!
    private static let jiraProjects = [
        // The fixture project's two, by the same ids, as Jira would list them.
        JiraProjectRef(id: "10001", key: "SHOP", name: "Storefront", siteURL: site),
        JiraProjectRef(id: "10002", key: "PAY", name: "Payments", siteURL: site),
        JiraProjectRef(id: "3", key: "SUP", name: "Customer support", siteURL: site),
        JiraProjectRef(id: "4", key: "MOB", name: "Mobile", siteURL: site),
        JiraProjectRef(id: "5", key: "PLT", name: "Platform engineering", siteURL: site),
        JiraProjectRef(id: "6", key: "SEC", name: "Security", siteURL: site),
    ]
    private static let ready = ItermEnvironment(installed: true, pythonAPIEnabled: true)

    /// The delivery check passed Claude Code 2.1 and iTerm2; Codex updated itself past the 0.150 it passed,
    /// so its card says so and offers Run check.
    static let messaging: DeliveryCheckFile = {
        let json = #"""
        {"claude": {"version": "2.1.301", "pasteSafe": true, "submitSafe": true, "scenarios": {}},
         "codex": {"version": "0.150.0", "pasteSafe": true, "submitSafe": true, "scenarios": {}},
         "iterm": {"version": "3.7.2", "keystrokesPassThrough": true, "backgroundWindow": true, "scenarios": {}}}
        """#
        return DeliveryCheckFile(data: Data(json.utf8))
    }()

    /// This build checked with Claude Code 2.1 and Codex 0.150: Claude's card says it is verified, Codex's
    /// and PI's that their installed lines are not yet.
    static let verified = CompatVerified(lines: [.claude: "2.1", .codex: "0.150"])

    /// Settings on `tab`, its Agents tab on the fixture harnesses.
    private static func settings(jira: JiraConfig?, iterm: ItermConnection, environment: ItermEnvironment,
                                 tab: SettingsTab, prepared: IntegrationSettingsState = .empty,
                                 operatorSettings: OperatorSettingsModel? = nil) -> SettingsView {
        SettingsView(jiraConfig: jira, gitLabConfig: nil, preparedIntegrations: prepared, harnessModel: .preview(),
                     agents: .inert(configPaths: [.claude: "/Users/you/.config/claude"]),
                     messaging: .preview(file: messaging, versions: [.claude: "2.1.305", .codex: "0.161.0", .pi: "1.4.0"]),
                     verified: verified,
                     itermConnection: { iterm }, checkIterm: { environment },
                     preferences: Fixture.preferences, setMatchItermBackground: { _ in }, setInterfaceSize: { _ in },
                     initialTab: tab, operatorSettings: operatorSettings)
    }
}
#endif
