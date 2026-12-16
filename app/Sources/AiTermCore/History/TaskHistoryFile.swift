import Foundation

/// A task's history on disk: `<task>.jsonl` in one folder, a `TaskEvent` per line, oldest first. It is a convenience,
/// never a source a decision rests on, so a line it cannot read is skipped where `JSONLines.read` would refuse the file.
public enum TaskHistoryFile {
    /// The most events a file keeps before its oldest stops are dropped, and how many it keeps then.
    public static let limit = 3000, kept = 2000

    static func url(_ task: UUID, in folder: URL) -> URL { folder.appendingPathComponent(task.uuidString + ".jsonl") }

    public static func append(_ events: [TaskEvent], task: UUID, folder: URL) throws {
        try prepare(folder)
        for event in events { try JSONLines.append(event, to: url(task, in: folder)) }
    }

    /// What can be read of it; nothing for a task without a file. A last line still being written is left for next time.
    public static func read(_ task: UUID, folder: URL) -> [TaskEvent] {
        guard let bytes = try? Data(contentsOf: url(task, in: folder)), let end = bytes.lastIndex(of: 10) else { return [] }
        let decoder = JSONDecoder()
        return bytes[...end].split(separator: 10).compactMap { try? decoder.decode(TaskEvent.self, from: Data($0)) }
    }

    /// Writes the whole history in one step: after a trim.
    public static func replace(_ events: [TaskEvent], task: UUID, folder: URL) throws {
        try prepare(folder)
        let encoder = JSONEncoder()
        var bytes = Data()
        for event in events { bytes.append(try encoder.encode(event)); bytes.append(10) }
        try bytes.write(to: url(task, in: folder), options: .atomic)
    }

    /// Deletes the files of tasks not in `tasks`. Only files named as this writes them.
    public static func sweep(keeping tasks: Set<UUID>, folder: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "jsonl" {
            guard let task = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !tasks.contains(task) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// `events` without its oldest whole stops once there are more than `limit`; nil while there are not. What is still
    /// open at the end, and what a kept event is about, keeps its earlier events too: the recorder carries on from these.
    public static func trimmed(_ events: [TaskEvent], limit: Int = limit, kept: Int = kept) -> [TaskEvent]? {
        guard events.count > limit else { return nil }
        let start = events.count - kept
        var seen = Set(events[..<start].filter { $0.kind == .turnBegan }.compactMap(\.id))
        let cut = events.indices[start...].first { index in
            let event = events[index]
            return event.kind == .stageBegan || event.kind == .turnBegan && event.by != .continued && seen.insert(event.id ?? "").inserted
        } ?? start
        var subjects = Set(events[cut...].flatMap(\.subjects))
        let end = TaskHistoryRecorder(events: events)
        if let stage = end.stage, stage.open { subjects.insert(TaskEventSubject(tab: "", part: stage.id)) }
        for (id, outcome) in end.decisions where outcome == nil { subjects.insert(TaskEventSubject(tab: "", part: id)) }
        for (id, tab) in end.tabs {
            subjects.insert(TaskEventSubject(tab: id, part: nil))
            if let turn = tab.turn, turn.open { subjects.insert(TaskEventSubject(tab: id, part: turn.id)) }
            if let wait = tab.wait { subjects.insert(TaskEventSubject(tab: id, part: wait.id)) }
            for (run, state) in tab.runs where state.live { subjects.insert(TaskEventSubject(tab: id, part: run)) }
        }
        // Preserve the original agent alongside any retained command or wake. Its
        // terminal state must survive too, or replay would count it as still running.
        for event in events where event.kind == .jobStarted {
            if let tab = event.tab, let owner = event.owner, subjects.contains(TaskEventSubject(tab: tab, part: event.id)) {
                subjects.insert(TaskEventSubject(tab: tab, part: owner))
            }
        }
        let from = events[cut].at
        let earlier = events[..<cut].filter { event in event.subjects.last.map(subjects.contains) == true }.map { event in
            // What still stands is told from where the history now begins. A job keeps its own start and changes beside that.
            var event = event
            if event.kind != .jobChanged { event.at = max(event.at, from) }
            if event.kind == .tabOpened { event.found = true }
            return event
        }
        return [TaskEvent(.earlierDropped, at: from)] + earlier + events[cut...]
    }

    private static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

private struct TaskEventSubject: Hashable { var tab: String, part: String? }

private extension TaskEvent {
    /// What it is about: its tab, then the turn, wait or run in it.
    var subjects: [TaskEventSubject] {
        guard let tab else { return id.map { [TaskEventSubject(tab: "", part: $0)] } ?? [] }
        return [TaskEventSubject(tab: tab, part: nil)] + (id.map { [TaskEventSubject(tab: tab, part: $0)] } ?? [])
    }
}
