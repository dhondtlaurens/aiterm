import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The histories' owner: when it compares, what it keeps on disk, and what it leaves alone.
@MainActor struct TaskHistoryTests {
    private final class Clock { var at = 1000.0 }

    /// One launch over `folder` and a saved workspace.
    private struct Launch {
        let workspace: WorkspaceStore, live: LiveSessions, history: TaskHistory

        @MainActor init(_ store: StateStore, folder: URL, clock: Clock, loads: Bool = true, settle: Duration = .seconds(60)) throws {
            workspace = WorkspaceStore(file: store)
            if loads { try workspace.load() }
            live = LiveSessions(workspace: workspace)
            history = TaskHistory(folder: folder, workspace: workspace, live: live, now: { Date(timeIntervalSince1970: clock.at) }, settle: settle)
        }
        @MainActor func start() async { history.start(); await history.settled() }
        @MainActor func read(_ sessions: [SessionInfo], connected: Bool = true, tabsRead: Bool? = true) {
            var snapshot = DaemonSnapshot(protocolVersion: 1, connected: connected, sessions: sessions, usage: .empty)
            snapshot.tabsRead = tabsRead
            live.handle(.snapshot(snapshot))
        }
        @MainActor func kinds(_ task: TaskItem) -> [TaskEvent.Kind] { history.events(task.id).map(\.kind) }
    }

    private let clock = Clock(), project = Project.make()

    private func saved(_ tasks: [TaskItem], archive: [TaskItem] = []) throws -> (store: StateStore, folder: URL, root: URL) {
        let root = try ScratchFolder.make("history-")
        let store = StateStore(url: root.appendingPathComponent("state.json"))
        var state = AppState.empty
        state.items = [.project(project)]; state.tasks = tasks
        state.archive = archive.map { ArchivedTask(task: $0, archivedAt: Build.epoch) }
        try store.save(state)
        return (store, root.appendingPathComponent("history"), root)
    }

    private func tab(_ task: TaskItem, _ state: SessionState = .idle, id: String = "s", turn: String? = nil) -> SessionInfo {
        var tab = SessionInfo.make(id, task: task.id, state: state)
        tab.turn = turn.map { TurnInfo(id: $0, at: 1001, by: .prompt, text: "Go") }
        return tab
    }

    @Test func nothingIsComparedUntilTheTabsAreRead() async throws {
        let task = TaskItem.make(project: project.id), files = try saved([task])
        defer { try? FileManager.default.removeItem(at: files.root) }
        let app = try Launch(files.store, folder: files.folder, clock: clock)
        await app.start()
        #expect(app.kinds(task) == [.recordingBegan])
        app.read([], connected: false, tabsRead: false)
        app.read([], tabsRead: false)
        app.live.handle(.sessionOpened(tab(task)))
        #expect(app.kinds(task) == [.recordingBegan], "a first read that failed says nothing")
        app.read([tab(task, .working, turn: "1")])
        #expect(app.kinds(task) == [.recordingBegan, .tabOpened, .turnBegan])
        app.live.handle(.itermDisconnected)
        clock.at += 100
        app.read([], connected: false, tabsRead: false)
        app.live.handle(.itermConnected("3.7"))
        app.read([], tabsRead: false)
        app.read([tab(task, .working, turn: "1")])
        #expect(app.kinds(task).count == 3, "a reconnect invents neither an end nor a start")
    }

    @Test func aRelaunchCarriesOnFromTheFile() async throws {
        let task = TaskItem.make(project: project.id), files = try saved([task])
        defer { try? FileManager.default.removeItem(at: files.root) }
        let first = try Launch(files.store, folder: files.folder, clock: clock)
        await first.start()
        first.read([tab(task, .working, turn: "1")])
        first.history.stop()
        let written = TaskHistoryFile.read(task.id, folder: files.folder)
        #expect(written == first.history.events(task.id) && written.map(\.kind).last == .recordingPaused)
        clock.at = 2000
        let second = try Launch(files.store, folder: files.folder, clock: clock)
        second.read([tab(task, .done, turn: "1")])
        await second.start()
        #expect(second.kinds(task) == [.recordingBegan, .tabOpened, .turnBegan, .recordingPaused, .recordingResumed, .turnEnded],
                "the tabs read before its file was are compared once it is")
    }

    @Test func aTabThatWentIsReadAgainAfterAWhile() async throws {
        let task = TaskItem.make(project: project.id), files = try saved([task])
        defer { try? FileManager.default.removeItem(at: files.root) }
        let app = try Launch(files.store, folder: files.folder, clock: clock, settle: .milliseconds(20))
        await app.start()
        app.read([tab(task)])
        app.live.handle(.sessionClosed("s"))
        #expect(app.kinds(task) == [.recordingBegan, .tabOpened])
        clock.at += 6
        await eventually { app.kinds(task).last == .tabClosed }
        #expect(app.history.events(task.id).last?.at == 1000)
    }

    /// An archived task's file stays and goes on when it is restored; a removed one's goes at the next launch.
    @Test func theLaunchSweepFollowsTheSavedWorkspace() async throws {
        let task = TaskItem.make(project: project.id), removed = TaskItem.make(project: project.id), archived = TaskItem.make(project: project.id)
        let files = try saved([task, removed], archive: [archived])
        defer { try? FileManager.default.removeItem(at: files.root) }
        try TaskHistoryFile.append([TaskEvent(.recordingBegan, at: 1)], task: archived.id, folder: files.folder)
        let first = try Launch(files.store, folder: files.folder, clock: clock)
        await first.start()
        first.read([tab(task), tab(removed, id: "r")])
        first.workspace.mutate { _ = $0.moveToArchive(taskId: task.id, branch: "b", at: Build.epoch); $0.tasks.removeAll { $0.id == removed.id } }
        #expect(first.history.events(task.id).isEmpty)
        first.read([])
        first.workspace.mutate { _ = $0.moveFromArchive(id: task.id) }
        await first.history.settled()
        #expect(first.kinds(task) == [.recordingBegan, .tabOpened, .tabClosed], "closed with its window, and no gap in one launch")
        first.history.stop()
        #expect(TaskHistoryFile.read(removed.id, folder: files.folder).last?.kind == .tabClosed, "nothing is deleted while it runs")
        #expect(first.workspace.flush())

        let unloaded = try Launch(StateStore(url: files.root.appendingPathComponent("missing/state.json")), folder: files.folder, clock: clock, loads: false)
        await unloaded.start(); unloaded.history.stop()
        #expect(!TaskHistoryFile.read(removed.id, folder: files.folder).isEmpty, "a workspace that did not load sweeps nothing")

        let second = try Launch(files.store, folder: files.folder, clock: clock)
        await second.start(); second.history.stop()
        #expect(TaskHistoryFile.read(removed.id, folder: files.folder).isEmpty)
        #expect(!TaskHistoryFile.read(archived.id, folder: files.folder).isEmpty && !TaskHistoryFile.read(task.id, folder: files.folder).isEmpty)
    }

    /// A waiting text reaches the history though it reaches no effect owner.
    @Test func aWaitingTextReachesTheHistoryAlone() async throws {
        let task = TaskItem.make(project: project.id), files = try saved([task])
        defer { try? FileManager.default.removeItem(at: files.root) }
        let app = try Launch(files.store, folder: files.folder, clock: clock)
        await app.start()
        app.read([tab(task, .needsInput, turn: "1")])
        var effects = 0
        app.live.onSessionsChanged { _ in effects += 1 }
        var waiting = tab(task, .needsInput, turn: "1"); waiting.statusDetail = "Write the plan?"
        app.live.handle(.sessionChanged(waiting))
        #expect(effects == 0 && app.history.events(task.id).last?.text == "Write the plan?")
    }
}
