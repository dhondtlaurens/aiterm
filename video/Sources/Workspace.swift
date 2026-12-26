import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

enum Work: String {
    case start, writing, building, asking, drawing, finished

    /// One clock for the changing diff and the transition between rows.
    @MainActor static let edits: [(at: Double, work: Work)] = [
        (0, .start), (15.25, .writing), (Edit.browse, .building),
        (Edit.ask, .asking), (Edit.send, .drawing), (42.8, .finished)
    ]

    @MainActor static func at(_ t: Double) -> Work {
        edits.last { t >= $0.at }?.work ?? .start
    }

    @MainActor func transition(at t: Double) -> (from: Work, amount: Double)? {
        guard let i = Self.edits.firstIndex(where: { $0.work == self }), i > 0 else { return nil }
        let start = Self.edits[i].at
        let amount = ease(t, start, start + (self == .asking ? 0.13 : 0.24))
        return amount < 1 ? (Self.edits[i - 1].work, amount) : nil
    }

    var status: String {
        switch self {
        case .start, .writing, .building, .drawing: "working"
        case .asking: "needsInput"
        case .finished: "idle"
        }
    }

    var changes: DiffStat {
        switch self {
        case .start: DiffStat(added: 0, removed: 0)
        case .writing: DiffStat(added: 32, removed: 0)
        case .building: DiffStat(added: 36, removed: 1)
        case .asking, .drawing: DiffStat(added: 68, removed: 5)
        case .finished: DiffStat(added: 86, removed: 5)
        }
    }
}

/// Two worktrees, with two iTerm tabs in the first. Hover and selection
/// are separate because inspecting a status mark doesn't choose its window.
enum Visit: String {
    case moon, overPlanets, planets, chart, overMoon

    var away: Bool { self == .planets || self == .chart || self == .overMoon }
    var secondTab: Bool { self == .chart || self == .overMoon }
}

extension Orbit {
    static let question = "Which phase should I preview?"
    static let answer = "Waxing gibbous"
    static let atlas = Project(id: UUID(), name: "atlas", path: "~/code/atlas",
        provider: .gitlab, remoteUrl: nil, addedAt: Snapshots.clock.now, collapsed: false)
    static let lookup = newTask(project, "Plot the planets", "feat/planets", .codex)
    static let moon = newTask(project, launch.title, launch.workingBranch, launch.agent, prompt: launch.promptText)
    static let eclipse = newTask(atlas, "Find the next eclipse", "feat/eclipse", .agy, review: 24)
    static let names = newTask(atlas, "Label constellations", "fix/star-labels", .pi)

    static func newTask(_ project: Project, _ label: String, _ branch: String, _ agent: AgentKind,
                        review: Int? = nil, prompt: String? = nil) -> TaskItem {
        let models: [AgentKind: String] = [.claude: "opus", .codex: "gpt-5.6", .pi: "openai-codex/gpt-5.6-sol"]
        let slug = review == nil ? BranchNaming.worktreeSlug(branch: branch) : BranchNaming.reviewSlug(branch: branch)
        let prefix = project.id == Orbit.project.id ? Orbit.remote + "/pull/" : "https://example.org/atlas/-/merge_requests/"
        let ref = review.map { MergeRequestRef(iid: $0, title: label, url: prefix + String($0)) }
        return TaskItem(id: UUID(), projectId: project.id, title: label, branch: branch,
                        worktreePath: project.path + "/" + Worktree.directoryName + "/" + slug, baseBranch: "main", jira: nil,
                        kind: review == nil ? .task : .review, mr: ref, agent: agent, model: models[agent] ?? "",
                        reasoning: "high", firstPrompt: prompt, appendTicket: false, createdAt: Snapshots.clock.now,
                        windowId: slug)
    }

    /// Build the same model the app projects onto the sidebar. No live sessions,
    /// event history, file scans, account readings or network ports are used.
    static func desk(_ work: Work, tab: BackgroundCard.Tab? = nil, exchange: Exchange? = nil, visit: Visit = .moon) -> AppController {
        var tasks = [lookup, moon, eclipse, names]
        if let exchange { tasks.append(exchange.worker) }
        let changes = [lookup.id: DiffStat(added: 45, removed: 12), moon.id: work.changes,
                       names.id: DiffStat(added: 16, removed: 3)]
        let scan = WorkspaceScan(branchByCwd: Dictionary(uniqueKeysWithValues: tasks.map { ($0.worktreePath, $0.branch) }),
            projectBranch: [project.id: "main", atlas.id: "main"], missingCheckouts: [], removedTasks: [],
            remotes: [:], diffByTask: changes)
        let controller = Fixture.emptyController(scan: scan)
        var state = AppState.empty
        state.append(project: project)
        state.append(project: atlas)
        state.tasks = tasks
        state.operatorOpen = exchange != nil
        if let exchange {
            state.signals = [Review.rule]
            state.operatorSession = Review.session
            if exchange == .waiting {
                state.operatorSession?.userDecisions = Review.decision(approved: false).decisions
            }
        }
        // Section controls are enabled only in a loaded workspace. The fixture
        // supplies a new, private path for each controller.
        let file = controller.workspace.file
        precondition(file.url.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL)
        try! file.encoded(state).write(to: file.url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file.url) }
        try! controller.workspace.load()
        let now = Snapshots.clock.now.timeIntervalSince1970
        func session(_ task: TaskItem, _ agent: String, _ status: String, percent: Int = 24) -> SessionInfo {
            let key = task.windowId!
            return Fixture.session(key, key, task.id, agent, status, 0,
                                   cwd: task.worktreePath, active: true, context: percent)!
        }
        var focus = session(moon, "claude", work.status, percent: work == .start ? 3 : 18)
        if work == .asking {
            focus.statusDetail = question
            focus.work = [
                WorkItem(kind: .shell, text: "swift test", holdsTurn: false, displayLabel: "Test all eight phases",
                         id: "suite", startedAt: now - 60),
                WorkItem(kind: .subagent, text: "Check the shadow at quarter moon", holdsTurn: true,
                         id: "shadow", startedAt: now - 90),
            ]
        }
        let first = Fixture.session("chart-code", lookup.windowId!, lookup.id, "codex", "idle", 0,
                                    cwd: lookup.worktreePath, active: !visit.secondTab, context: 27)!
        let second = Fixture.session("chart-view", lookup.windowId!, lookup.id, "claude", "idle", 1,
                                     cwd: lookup.worktreePath, active: visit.secondTab, context: 12)!
        controller.live.sessions = [first, second, focus, session(eclipse, "agy", "working"), session(names, "pi", "idle")]
        controller.live.usage = Fixture.usage("""
            {"readings":[
              {"vendor":"claude","usage":{"fiveHour":{"usedPercent":35,"resetsAt":\(Fixture.soon)},"sevenDay":{"usedPercent":47,"resetsAt":\(Fixture.later)},"spend":null,"updatedAt":\(Fixture.fresh)}},
              {"vendor":"codex","usage":{"fiveHour":{"usedPercent":16,"resetsAt":\(Fixture.soon)},"sevenDay":{"usedPercent":38,"resetsAt":\(Fixture.later)},"spend":null,"updatedAt":\(Fixture.fresh)}},
              {"vendor":"agy","usage":{"fiveHour":{"usedPercent":12,"resetsAt":\(Fixture.soon)},"sevenDay":{"usedPercent":27,"resetsAt":\(Fixture.later)},"spend":null,"updatedAt":\(Fixture.fresh)}}
            ]}
            """)
        controller.machine.seedSnapshotLines(SidebarSnapshots.machine(.desk))
        controller.checkouts.seedSnapshotFixture(scan)
        controller.checkouts.refreshTask?.cancel()
        controller.helper.itermConnection = .connected(version: "3.7.2")
        if let exchange {
            let item = exchange.worker
            let status = exchange == .testing ? "working" : "idle"
            controller.live.sessions.append(session(item, "codex", status, percent: 9))
            if let act = exchange.act {
                _ = controller.signalController.activity.begin(task: item.id, act: act)
            }
            controller.focus.browse(.task(item.id))
        } else {
            controller.focus.browse(.task(visit.away ? lookup.id : moon.id))
        }
        if let tab {
            controller.activity.drawnTimeline = TaskTimeline(history)
            controller.activity.show(.task(moon.id), on: tab)
        }
        controller.refreshRows()
        return controller
    }

    private static var history: [TaskEvent] {
        let now = Snapshots.clock.now.timeIntervalSince1970
        func event(_ kind: TaskEvent.Kind, _ ago: Double, _ id: String? = nil, _ text: String? = nil) -> TaskEvent {
            TaskEvent(kind, at: now - ago, tab: "a", id: id, text: text)
        }
        func job(_ id: String, _ ago: Double, _ name: String, agent: Bool = false) -> TaskEvent {
            var e = event(.jobStarted, ago, id, name)
            e.job = agent ? .subagent : .shell
            e.startedAt = e.at
            return e
        }
        func done(_ id: String, _ ago: Double) -> TaskEvent {
            var e = event(.jobChanged, ago, id)
            e.state = .done
            return e
        }
        var agent = event(.tabOpened, 298)
        agent.agent = .claude
        var ask = event(.turnBegan, 290, "draw", prompt)
        ask.by = .prompt
        ask.agent = .claude
        return [
            TaskEvent(.taskOpened, at: now - 300), agent, ask,
            job("test", 215, "Run the rendering tests"), done("test", 176),
            job("shadow", 90, "Check the shadow at quarter moon", agent: true),
            job("suite", 60, "Test all eight phases"), event(.inputAsked, 35, "phase", question)
        ]
    }
}
