#if DEBUG
import SwiftUI
import AiTermCore
import AiTermUI

/// The forms with the content of the drawings they were picked from
/// (`docs/plans/2026-12-22-design-choices/picked/forms.html`), at the drawings' widths, so
/// `scripts/compare-drawing.py` can lay a capture over a drawing.
@MainActor enum DrawnForms {
    static var all: [Snapshot] {
        [1080, 608].flatMap { width in
            [drawn("task", width) { NewTaskSheet(model: task()).seeded(step: 1) },
             drawn("prompt", width) { NewTaskSheet(model: task()).seeded(step: TaskCreation.promptStep) },
             drawn("sig-1", width) { SignalSheet(model: signal()).seeded(step: SignalModel.nameStep) },
             drawn("sig-2", width) { SignalSheet(model: signal()).seeded(step: SignalModel.startStep) },
             drawn("sig-5", width) { SignalSheet(model: signal()).seeded(step: SignalModel.doneStep) },
             drawn("project-edit", width) { ProjectSheet(model: editedProject()) },
             drawn("signals", width) { SignalsSheet(model: signals()) },
             drawn("archive", width) { ArchiveSheet(model: archive()) },
             drawn("archive-none", width) { ArchiveSheet(model: archive(query: "payments")) },
             drawn("archive-empty", width) { ArchiveSheet(model: ArchiveSnapshots.model(entries: [], query: "")) },
             drawn("agent", width) { NewTaskSheet(model: task()).seeded(step: TaskCreation.agentStep) },
             drawn("task-unborn", width) { Refused(model: task(refusal: UnbornBranchError(branch: "main"))) },
             askedIdentity(width),
             drawn("settings-operator", width) { SettingsView(model: settings(.operator)) },
             drawn("settings-agents", width) { SettingsView(model: settings(.agents)) },
             drawn("settings-integrations", width) { SettingsView(model: settings(.integrations)) },
             drawn("settings-interface", width) { SettingsView(model: settings(.interface)) },
             drawn("settings-saved-key", width) { SettingsView(model: settings(.integrations, savedKeys: true)) },
             drawn("settings-iterm-off", width) {
                 SettingsView(model: settings(.integrations, iterm: .waitingForIterm, mac: BackpackSetup(sleepRule: false, location: false, network: nil)))
             }] + SheetSnapshots.backpackStates.map { state in drawn("backpack\(state.name)", width) { BackpackSheet(model: state.model()) } }
                + [("decision", "shell"), ("decision-worker", "worker-long"), ("decision-done", "completion"), ("decision-approved", "approved"),
                   ("decision-stale", "declined-stale"), ("decision-none", "none")].map { name, pose in
                    drawn(name, width) { OperatorDecisionSnapshots.make(pose) }
                }
                + names.map { name in drawn(name.name, width) { NamePane(model: name.model()) } }
        }
    }

    /// New Task's footer asking who a repository's first commit is by: what that leaves the prompt.
    private static func askedIdentity(_ width: Int) -> Snapshot {
        let needed = GitIdentityNeeded(branch: "main", question: GitIdentityQuestion(here: GitIdentityReading(name: "Robin Example")))
        return drawn("task-identity", width) { Refused(model: task(refusal: needed)) }
    }

    /// The forms of one field.
    private static var names: [(name: String, model: @MainActor @Sendable () -> NameModel)] {
        let terminal = TerminalItem(id: UUID(), projectId: UUID(), name: "Dev server", windowId: nil, createdAt: Snapshots.clock.now)
        var task = Fixture().working
        task.title = "Add Apple Pay to the checkout flow"
        let renamed = task
        let divider = SidebarDivider(id: UUID(), name: "Work")
        return [("terminal-new", { NameModel(.newTerminal(atlas, branch: "main"), name: "Dev server") { true } }),
                ("terminal-rename", { NameModel(.rename(.terminal(terminal)), name: terminal.name) { true } }),
                ("task-rename", { NameModel(.rename(.task(renamed)), name: renamed.title) { true } }),
                ("divider-new", { NameModel(.newDivider) { true } }),
                ("divider-rename", { NameModel(.rename(.divider(divider)), name: divider.name) { true } })]
    }

    private static func drawn(_ name: String, _ width: Int, @ViewBuilder form: @escaping @MainActor @Sendable () -> some View) -> Snapshot {
        Snapshot("drawn-\(name)-\(width).png", hostedOnly: true) {
            form().interfaceScale(.standard).surface(.sheet).frame(width: CGFloat(width), height: 860)
        }
    }

    /// New Task after its create was refused.
    private struct Refused: View {
        let model: TaskCreationModel
        var body: some View {
            NewTaskSheet(model: model).seeded(step: TaskCreation.promptStep)
                .task { await model.loadAgentCatalogue(); _ = await model.create() }
        }
    }

    private static let site = URL(string: "https://example.atlassian.net")!
    private static var atlas: Project {
        Project(id: UUID(), name: "atlas", path: NSHomeDirectory() + "/code/atlas", provider: .gitlab, remoteUrl: "https://gitlab.example.com/example/atlas",
                addedAt: Snapshots.clock.now, collapsed: false,
                jiraProjects: [JiraProjectRef(id: "1", key: "ATL", name: "Atlas", siteURL: site), JiraProjectRef(id: "2", key: "PAY", name: "Payments", siteURL: site)])
    }
    private static let models: @Sendable (AgentKind) -> [AgentModel] = { _ in
        [AgentModel(id: "opus", label: "Opus 5.6", detail: "For complex work and everyday tasks", efforts: ["low", "medium", "high", "xhigh", "max"], defaultEffort: "high"),
         AgentModel(id: "fable", label: "Fable 5.2", detail: "For your toughest challenges", efforts: ["low", "medium", "high"], defaultEffort: "high"),
         AgentModel(id: "sonnet", label: "Sonnet 5.6", detail: "Most efficient for simpler tasks", efforts: ["low", "medium", "high"], defaultEffort: "high"),
         AgentModel(id: "haiku", label: "Haiku 5.5", detail: "Fastest for quick answers", efforts: [], defaultEffort: nil)]
        + ["Opus 5.5", "Sonnet 5.5", "Fable 5.1", "Haiku 4.5", "Sonnet 5", "Opus 5", "Fable 5", "Opus 4.8", "Opus 4.7", "Opus 4.6", "Sonnet 4.6"].map {
            AgentModel(id: $0, label: $0, detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "high", isOlder: true)
        }
    }

    private static func task(refusal: (any Error)? = nil) -> TaskCreationModel {
        let title = "Keep the scroll position when a project folds"
        let ticket = JiraTicket(key: "ATL-214", summary: title, description: "The list jumps.", issueType: "Bug", status: "To Do", url: "u")
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "opus", reasoning: "high")
        draft.apply(ticket: ticket)
        draft.setFullBranch("feat/atl-214-keep-scroll-position")
        draft.promptText = """
            Folding a project above the one you are reading makes the list jump to the top.

            Keep the row under the pointer where it is while the rows above it close. Start in SidebarView.swift and add a test for a fold above and below the viewport.
            """
        let model = TaskCreationModel(project: atlas, draft: draft,
                                      context: CreationContext(home: Fixture.home, catalogue: models, defaults: Fixture.defaults, git: Fixture.git),
                                      searchIssues: { _ in [ticket] }, createTask: { _ in if let refusal { throw refusal } })
        model.worktreeIncludes = [".env"]
        return model
    }

    private static func signal() -> SignalModel {
        let model = SignalSnapshots.model(.gitLab)
        model.name = "Reviews"
        model.start = SignalTrigger(source: .gitLab, description: "Merge requests where I’m a reviewer that I haven’t reviewed, no drafts",
                                    query: "reviewer:@me review-state:unreviewed draft:no")
        model.done = SignalTrigger(source: .gitLab, description: "Merge requests I approved", query: "reviewer:@me review-state:approved")
        model.prompt = "/review"; model.then = .archive
        model.seed(writing: QueryWriting(written: true), start: true); model.seed(writing: QueryWriting(written: true), start: false)
        return model
    }

    private static func editedProject() -> ProjectSheetModel {
        var project = atlas
        project.sshConnections = [SSHConnection(id: UUID(), name: "dev", host: "atlas-dev", auth: .config),
                                  SSHConnection(id: UUID(), name: "prd", host: "atlas-prd", auth: .password)]
        let preparation = ProjectPreparation(project: project, worktrees: [], defaultBranch: "main")
        let model = ProjectSheetModel(preparation: preparation, editing: true, git: Fixture.git, canChange: { true }, inspect: { _ in preparation },
                                     chooseFolder: { nil }, loadProjects: { project.jiraProjects }, commit: { _, _ in })
        model.seedProjects(project.jiraProjects)
        model.seedHosts(["atlas-dev", "atlas-prd"])
        return model
    }

    private static func signals() -> SignalsSheetModel {
        func row(_ mark: SignalTrigger.Source, _ name: String, _ detail: String, mono: Bool = false, state: SignalsSheetModel.State? = nil, off: Bool = false) -> SignalsSheetModel.Row {
            .init(id: UUID(), mark: ProviderIcon.source(of: mark), name: name, detail: detail, detailIsQuery: mono, state: state, switchedOff: off,
                  canMoveUp: true, canMoveDown: true)
        }
        let rows = [row(.jira, "Plan labelled tickets", "My tickets labelled operator that nobody started yet"),
                    row(.gitLab, "Review requests", "Merge requests where I’m a reviewer, open, with a thread waiting on me and nobody’s approval yet"),
                    row(.schedule, "Weekly dependency bumps", "Every Monday at 9am", state: .schedule("Next run: 28 Dec 2026 09:00")),
                    row(.gitHub, "Stale pull requests", "is:pr is:open updated:<2026-02-01", mono: true, state: .switchedOff, off: true)]
        return SignalsSheetModel(section: .operator, rows: { rows })
    }

    private static func settings(_ tab: SettingsTab, savedKeys: Bool = false, iterm: ItermConnection = .connected(version: "3.7.2"),
                                 mac: BackpackSetup = BackpackSetup(sleepRule: true, location: true, network: nil)) -> SettingsModel {
        func ready(_ agent: AgentKind, _ model: String, _ effort: String) -> HarnessSnapshot {
            .reduce(agent: agent, cliAvailable: true, integrationState: .current,
                    models: [AgentModel(id: model, label: model, detail: nil, efforts: ["low", "medium", "high"], defaultEffort: effort)],
                    checks: [HarnessCheck(.cli, passed: true, explanation: nil), HarnessCheck(.integration, passed: true, explanation: nil)])
        }
        let checked = ["claude": "2.1.301", "codex": "0.161.0", "agy": "1.4.0", "pi": "1.4.0"].map { agent, version in
            #""\#(agent)": {"version": "\#(version)", "pasteSafe": true, "submitSafe": true, "scenarios": {}}"#
        }.joined(separator: ", ")
        let profile = OperatorSettingsModel.Loaded(
            profile: OperatorProfile(agent: .claude, model: "opus", reasoning: "high",
                                     oracle: OracleSetting(isOn: true, agent: .codex, model: "gpt-6-astra", reasoning: "high"),
                                     instructions: "Keep merge requests small."),
            models: [.claude: models(.claude), .codex: [AgentModel(id: "gpt-6-astra", label: "gpt-6-astra", detail: nil, efforts: ["low", "medium", "high"], defaultEffort: "high")]],
            agentDefaults: [:], skills: [])
        let chat = OperatorSettingsModel(installed: { [.claude, .codex] }, load: { profile }, save: { _ in })
        chat.received(profile)
        let backpack = BackpackController.inert()
        backpack.preview(state: .off, setup: mac)
        let legacy = savedKeys ? SettingsSnapshots.legacyKeys : .empty
        return SettingsModel(
            jiraConfig: nil, gitLabConfig: nil,
            harnessModel: .preview(snapshots: [.claude: ready(.claude, "Opus 5.6", "high"), .codex: ready(.codex, "gpt-6-astra", "medium"),
                                               .agy: ready(.agy, "Gemini 4 Neon", "medium"), .pi: ready(.pi, "openai-codex / gpt-5.6", "medium")]),
            agents: .inert(configPaths: [.claude: "~/.config/claude"]),
            messaging: .preview(file: DeliveryCheckFile(data: Data(#"{\#(checked), "iterm": {"version": "3.7.2", "keystrokesPassThrough": true, "backgroundWindow": true, "scenarios": {}}}"#.utf8)),
                                versions: [.claude: "2.1.301", .codex: "0.161.0", .agy: "1.4.0", .pi: "1.4.0"]),
            verified: CompatVerified(lines: [.claude: "2.1", .codex: "0.161"]),
            itermConnection: { iterm }, checkIterm: { ItermEnvironment(installed: true, pythonAPIEnabled: iterm == .connected(version: "3.7.2")) },
            preferences: Fixture.preferences, setMatchItermBackground: { _ in }, setInterfaceSize: { _ in }, tab: tab, backpack: backpack,
            operatorSettings: chat,
            integrations: IntegrationSettingsModel(
                jira: savedKeys ? nil : JiraConfig(siteURL: site, email: "you@example.com", token: "0123456789abcdef"),
                gitLab: savedKeys ? nil : GitLabConfig(hostURL: URL(string: "https://gitlab.com")!, token: "0123456789abcdef"),
                defaults: Fixture.defaults, prepared: legacy,
                testJira: { _ in "Sam" }, testGitLab: { _ in "sam" }))
    }

    private static func archive(query: String = "") -> ArchiveSheetModel {
        let now = ArchiveSnapshots.now, day: TimeInterval = 86_400
        func row(_ title: String, _ agent: AgentKind, _ key: String, _ request: Int, _ branch: String, _ project: String, ago: TimeInterval) -> ArchiveSearch.Entry {
            let task = TaskItem(id: UUID(), projectId: UUID(), title: title, branch: branch, worktreePath: "/w", baseBranch: "main",
                                jira: JiraRef(key: key, summary: title, url: ""), kind: .task,
                                mr: MergeRequestRef(iid: request, title: title, url: "https://gitlab.example.com/a/b/-/merge_requests/\(request)"), agent: agent, model: "m",
                                reasoning: nil, firstPrompt: nil, appendTicket: false, createdAt: now, windowId: nil)
            return .init(archived: ArchivedTask(task: task, archivedAt: now.addingTimeInterval(-ago)), projectName: project, provider: .gitlab)
        }
        return ArchiveSnapshots.model(entries: [
            row("Show a paused review on its row", .claude, "ATL-209", 418, "feat/atl-209-paused-review", "atlas", ago: 60),
            row("Cut long branch names in the middle", .codex, "ATL-207", 415, "fix/atl-207-branch-names", "atlas", ago: 120),
            row("Retry the search after a timeout", .claude, "BCN-88", 92, "fix/bcn-88-search-retry", "beacon", ago: day),
            row("Name the reviewer in the review tab", .claude, "ATL-201", 409, "feat/atl-201-reviewer-name", "atlas", ago: day + 60),
            row("Read the config once per launch", .pi, "BCN-85", 90, "chore/bcn-85-read-config-once", "beacon", ago: day + 120),
            row("Group archived tasks by date", .codex, "ATL-196", 402, "feat/atl-196-archive-groups", "atlas", ago: 7 * day),
            row("Drop the unused export route", .claude, "BCN-79", 87, "chore/bcn-79-drop-export", "beacon", ago: 7 * day + 60),
            row("Say which tab a reviewer is in", .claude, "ATL-190", 396, "feat/atl-190-reviewer-tab", "atlas", ago: 7 * day + 120),
        ], query: query)
    }
}
#endif
