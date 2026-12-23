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
        ] + SettingsTab.allCases.map { tab in
            // A Jira site and email typed in, no token yet.
            Snapshot("settings-\(tab.rawValue.lowercased()).png", hostedOnly: true) {
                let jira = JiraConfig(siteURL: URL(string: "https://example.atlassian.net")!, email: "you@example.com", token: "")
                return pane(settings(jira: jira, tab: tab))
            }
        } + [
            // The Interface tab runs on past the window into the keyboard section: the whole of it.
            Snapshot("settings-interface-full.png", hostedOnly: true) {
                SettingsView(model: settings(tab: .interface)).frame(width: 1080, height: 2900)
            },
            // An agent's default picked: the picker over the cards, from its field.
            Snapshot("settings-agents-picker.png", hostedOnly: true) {
                let model = settings(tab: .agents)
                model.openPicker = .agent(.codex)
                return pane(model)
            },
            Snapshot("settings-operator-picker.png", hostedOnly: true) {
                let model = settings(tab: .operator)
                model.openPicker = .operatorAgent
                return pane(model)
            },
            Snapshot("settings-operator-codex.png", hostedOnly: true) {
                pane(settings(tab: .operator, operatorSettings: SignalSettingsSnapshots.model(agent: .codex, off: false)))
            },
            // The iTerm card's other shape: a broken link, and the numbered steps that mend it.
            Snapshot("settings-iterm-off.png", hostedOnly: true) {
                pane(settings(iterm: .waitingForIterm, environment: ItermEnvironment(installed: true, pythonAPIEnabled: false), tab: .integrations))
            },
            Snapshot("settings-credential-mismatch.png", hostedOnly: true) {
                let prepared = IntegrationSettingsState(
                    jira: .init(address: "https://jira-b.invalid", email: "person@example.invalid", hasSavedSetup: true,
                                state: .mismatched(CredentialOrigin(URL(string: "https://jira-a.invalid")!)!)),
                    gitLab: .init(address: "https://gitlab-b.invalid", hasSavedSetup: true,
                                  state: .mismatched(CredentialOrigin(URL(string: "https://gitlab-a.invalid")!)!)))
                return pane(settings(tab: .integrations, prepared: prepared))
            },
            // Keys saved before origins were bound: Use Saved Key… beside each token's field.
            Snapshot("settings-credential-legacy.png", hostedOnly: true) {
                pane(settings(tab: .integrations, prepared: legacyKeys))
            },
        ]
    }

    private static func pane(_ model: SettingsModel) -> some View { SettingsView(model: model).frame(width: 1080, height: 860) }

    static let legacyKeys = IntegrationSettingsState(
        jira: .init(address: "https://jira-a.invalid", email: "person@example.invalid", hasSavedSetup: true,
                    state: .legacy(SavedKeyFingerprint("synthetic-legacy-jira"))),
        gitLab: .init(address: "https://gitlab-a.invalid", hasSavedSetup: true,
                      state: .legacy(SavedKeyFingerprint("synthetic-legacy-gitlab"))))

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
    static let ready = ItermEnvironment(installed: true, pythonAPIEnabled: true)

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
    static func settings(jira: JiraConfig? = nil, iterm: ItermConnection = .connected(version: "3.7.2"), environment: ItermEnvironment = ready,
                         tab: SettingsTab, prepared: IntegrationSettingsState = .empty,
                         operatorSettings: OperatorSettingsModel = SignalSettingsSnapshots.model(off: false)) -> SettingsModel {
        SettingsModel(jiraConfig: jira, gitLabConfig: nil, preparedIntegrations: prepared, harnessModel: .preview(),
                      agents: .inert(configPaths: [.claude: "/Users/you/.config/claude"]),
                      messaging: .preview(file: messaging, versions: [.claude: "2.1.305", .codex: "0.161.0", .pi: "1.4.0"]),
                      verified: verified,
                      itermConnection: { iterm }, checkIterm: { environment },
                      preferences: Fixture.preferences, setMatchItermBackground: { _ in }, setInterfaceSize: { _ in },
                      tab: tab, operatorSettings: operatorSettings)
    }
}
#endif
