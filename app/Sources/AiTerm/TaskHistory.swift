import Foundation
import AiTermCore

/// Each open task's history: what its tabs show compared with what is already written (`TaskHistoryRecorder`), kept in
/// one file per task and written off the main actor. Nothing waits for it and nothing rests on it: no file and no
/// failed write changes what a task, the Operator or a teardown does.
@MainActor
final class TaskHistory {
    /// Where the files are; nil keeps the histories in memory only, as tests and snapshots do.
    private let folder: URL?
    private let workspace: WorkspaceStore
    private let live: LiveSessions
    private let now: () -> Date
    /// How long after a tab went its absence is read again (`TaskHistoryRecorder.closeAfter`).
    private let settle: Duration
    private let launched: Double
    private let queue = DispatchQueue(label: "aiterm.task-history", qos: .utility)

    /// One task's events, observed by what shows them: the open card, and the row's spoken history.
    @MainActor @Observable final class Cell {
        fileprivate(set) var events: [TaskEvent] { didSet { built = nil } }
        @ObservationIgnored private var built: TaskTimeline?
        var timeline: TaskTimeline {
            let events = events
            if let built { return built }
            let timeline = TaskTimeline(events)
            built = timeline
            return timeline
        }
        fileprivate init() { events = [] }
    }

    private struct Entry { var recorder: TaskHistoryRecorder, cell: Cell }
    /// A cell outlives the reading of its file, so one read before then hears of it.
    private var cells: [UUID: Cell] = [:]
    private var entries: [UUID: Entry] = [:]
    private var loading: [UUID: Task<Void, Never>] = [:]
    private var started = false
    /// The Operator's side of a task it drives or drove; nil for one it never had. Set once the operators are built.
    var driven: (TaskItem) -> DrivenFacts? = { _ in nil }
    private var settling: Task<Void, Never>?

    init(folder: URL?, workspace: WorkspaceStore, live: LiveSessions, now: @escaping () -> Date = Date.init,
         settle: Duration = .seconds(TaskHistoryRecorder.closeAfter + 0.1)) {
        self.folder = folder; self.workspace = workspace; self.live = live; self.now = now; self.settle = settle
        launched = now().timeIntervalSince1970
        live.onReading { [weak self] _ in self?.observe() }
        workspace.onChange { [weak self] in self?.workspaceChanged() }
    }

    /// The task's events, oldest first; empty until its file is read.
    func events(_ task: UUID) -> [TaskEvent] { cell(task).events }
    func timeline(_ task: UUID) -> TaskTimeline { cell(task).timeline }

    private func cell(_ task: UUID) -> Cell {
        if let cell = cells[task] { return cell }
        let cell = Cell()
        cells[task] = cell
        return cell
    }

    /// Launch: deletes the files of tasks the workspace no longer has, open or archived, then reads the others'. Never
    /// for a workspace that did not load, which names no task.
    func start() {
        guard workspace.loaded, !started else { return }
        started = true
        if let folder {
            let state = workspace.state
            let known = Set(state.tasks.map(\.id)).union(state.archive.map(\.id))
            queue.async { TaskHistoryFile.sweep(keeping: known, folder: folder) }
        }
        workspaceChanged()
    }

    /// Quitting: what is recorded is written before the app ends.
    func stop() {
        settling?.cancel(); settling = nil
        for id in Array(entries.keys) { record(id) { $0.pause(at: now().timeIntervalSince1970) } }
        queue.sync {}
    }

    /// Every file read that was asked for has been taken in.
    func settled() async { for task in loading.values { await task.value } }

    private func workspaceChanged() {
        guard started else { return }
        let tasks = workspace.state.tasks, open = Set(tasks.map(\.id))
        for id in entries.keys where !open.contains(id) {
            // Archived or removed, its window with it.
            record(id) { $0.close(at: now().timeIntervalSince1970) }
            entries[id] = nil
            cells.removeValue(forKey: id)?.events = []
        }
        for task in tasks where entries[task.id] == nil && loading[task.id] == nil { load(task.id) }
        observeDriven()
    }

    /// Something on the Operator's side may have moved: a stage, a worker's reply, a decision.
    func observeDriven() {
        guard started, live.tabsAreRead else { return }
        for task in workspace.state.tasks { observeDriven(task) }
    }

    private func observeDriven(_ task: TaskItem) {
        guard entries[task.id] != nil, let facts = driven(task) else { return }
        record(task.id) { $0.observe(facts, launched: launched, at: now().timeIntervalSince1970) }
    }

    /// A reply reached the worker in the tab `session`; `person` approved it.
    func answered(_ question: String, task: UUID, session: String, text: String, person: Bool) {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        record(task) { $0.answered(question, tab: session, text: String(line.prefix(200)), person: person, at: now().timeIntervalSince1970) }
    }

    private func load(_ id: UUID) {
        let folder = folder, queue = queue
        loading[id] = Task { [weak self] in
            let events = if let folder { await BackgroundWork.run(on: queue) { TaskHistoryFile.read(id, folder: folder) } } else { [TaskEvent]() }
            self?.loaded(id, events)
        }
    }

    private func loaded(_ id: UUID, _ events: [TaskEvent]) {
        loading[id] = nil
        guard let task = workspace.state.task(id: id) else { return }
        let cell = cell(id)
        cell.events = events
        entries[id] = Entry(recorder: TaskHistoryRecorder(events: events), cell: cell)
        record(id) { $0.begin(task, startedBy: task.signalOrigin?.name ?? task.signalTask?.current.configuration.name, at: now().timeIntervalSince1970) }
        if live.tabsAreRead { observe(id, live.sessions.filter { $0.taskUUID == id }) }
    }

    /// The app attached to the helper, which may have started anew.
    func helperAttached() { for id in Array(entries.keys) { entries[id]?.recorder.helperAttached() } }

    private func observe() {
        guard started, live.tabsAreRead else { return }
        let tabs = Dictionary(grouping: live.sessions, by: \.taskUUID)
        for id in Array(entries.keys) { observe(id, tabs[id] ?? []) }
    }

    private func observe(_ id: UUID, _ sessions: [SessionInfo]) {
        let at = now().timeIntervalSince1970, launched = launched
        let facts = workspace.state.task(id: id).flatMap(driven)
        // The stage goes before the tabs, so a turn it began is its own; what the turns asked goes after them.
        record(id) { recorder in
            recorder.resume(launched: launched, with: sessions, at: at) + (facts.map { recorder.observeStage($0, at: at) } ?? [])
                + recorder.observe(sessions, at: at)
        }
        if let facts { record(id) { $0.observe(facts, launched: launched, at: at) } }
        if entries[id]?.recorder.isWaiting == true, settling == nil {
            settling = Task { [weak self, settle] in
                try? await Task.sleep(for: settle)
                guard let self, !Task.isCancelled else { return }
                self.settling = nil
                self.observe()
            }
        }
    }

    private func record(_ id: UUID, _ change: (inout TaskHistoryRecorder) -> [TaskEvent]) {
        guard var entry = entries[id] else { return }
        let events = change(&entry.recorder)
        entries[id] = entry
        guard !events.isEmpty else { return }
        let all = entry.cell.events + events, trimmed = TaskHistoryFile.trimmed(all)
        entry.cell.events = trimmed ?? all
        guard let folder else { return }
        queue.async {
            if let trimmed { try? TaskHistoryFile.replace(trimmed, task: id, folder: folder) }
            else { try? TaskHistoryFile.append(events, task: id, folder: folder) }
        }
    }
}
