import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

struct TaskHistoryFileTests {
    private func event(_ kind: TaskEvent.Kind, _ at: Double, id: String? = nil, tab: String? = "s") -> TaskEvent {
        TaskEvent(kind, at: at, tab: tab, id: id)
    }

    @Test func aDamagedOrUnknownLineCostsOnlyItself() throws {
        let folder = try ScratchFolder.make("history-"), task = UUID()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(TaskHistoryFile.read(task, folder: folder).isEmpty)
        let written = [TaskEvent(.recordingBegan, at: 1), event(.tabOpened, 2)]
        try TaskHistoryFile.append(written, task: task, folder: folder)
        let url = TaskHistoryFile.url(task, in: folder)
        var bytes = try Data(contentsOf: url)
        bytes.append(Data("not json\n{\"kind\":\"fromALaterVersion\",\"at\":3}\n\n{\"kind\":\"tabClo".utf8))
        try bytes.write(to: url)
        #expect(TaskHistoryFile.read(task, folder: folder) == written)
        try TaskHistoryFile.append([event(.tabClosed, 4)], task: task, folder: folder)
        #expect(TaskHistoryFile.read(task, folder: folder) == written + [event(.tabClosed, 4)], "the torn line is repaired")
    }

    @Test func theSweepDeletesOnlyFilesOfTasksThatWent() throws {
        let folder = try ScratchFolder.make("history-"), kept = UUID(), gone = UUID()
        defer { try? FileManager.default.removeItem(at: folder) }
        for task in [kept, gone] { try TaskHistoryFile.append([event(.tabOpened, 1)], task: task, folder: folder) }
        try Data().write(to: folder.appendingPathComponent("notes.txt"))
        TaskHistoryFile.sweep(keeping: [kept], folder: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == [kept.uuidString + ".jsonl", "notes.txt"].sorted())
    }

    @Test func trimmingKeepsAWatchersEndBesideItsLiveShell() throws {
        var prompt = event(.turnBegan, 1, id: "p"); prompt.by = .prompt
        var agent = event(.jobStarted, 2, id: "agent"); agent.job = .subagent
        var done = event(.jobChanged, 3, id: "agent"); done.state = .ended
        var next = event(.turnBegan, 5, id: "q"); next.by = .prompt; next.text = "Other"
        var shell = event(.jobStarted, 6, id: "shell"); shell.owner = "agent"
        let events = [event(.tabOpened, 0), prompt, agent, done, event(.turnEnded, 4, id: "p"), next, shell]
        let kept = try #require(TaskHistoryFile.trimmed(events, limit: 6, kept: 2))
        let stops = TaskTimeline(kept).stops
        #expect(stops.map(\.text) == ["Earlier history is no longer kept", "Already running", "Other"])
        #expect(stops.map(\.runningCount) == [0, 1, 0])
        #expect(stops[1].items.map(\.mark) == [.ended, .running])
    }

    /// Whole stops go, and what still runs keeps its start: the recorder made from the rest starts nothing again.
    @Test func aTrimDropsWholeStopsAndKeepsWhatIsStillOpen() throws {
        var events = [TaskEvent(.recordingBegan, at: 0), event(.tabOpened, 1), event(.tabOpened, 1, tab: "gone"), event(.tabClosed, 2, tab: "gone")]
        var server = event(.jobStarted, 3, id: "server"); server.text = "npm run dev"
        events.append(server)
        for turn in 0..<6 {
            let at = Double(10 * (turn + 1))
            var began = event(.turnBegan, at, id: "t\(turn)"); began.by = .prompt
            var done = event(.jobChanged, at + 2, id: "job\(turn)"); done.state = .done
            events += [began, event(.jobStarted, at + 1, id: "job\(turn)"), done, event(.turnEnded, at + 3, id: "t\(turn)")]
        }
        #expect(TaskHistoryFile.trimmed(events, limit: events.count, kept: 1) == nil)
        let trimmed = try #require(TaskHistoryFile.trimmed(events, limit: 20, kept: 10))
        #expect(trimmed.first == TaskEvent(.earlierDropped, at: 50))
        #expect(trimmed.dropFirst().prefix(2).map(\.kind) == [.tabOpened, .jobStarted] && trimmed[2].id == "server")
        #expect(trimmed[3].id == "t4" && trimmed.count == 3 + 8)
        let after = TaskHistoryRecorder(events: trimmed), before = TaskHistoryRecorder(events: events)
        #expect(after.since == 50 && Array(after.tabs.keys) == ["s"])
        let shown = TaskTimeline(trimmed)
        #expect(shown.stops.map(\.text).prefix(2) == ["Earlier history is no longer kept", "Already running"] && shown.startedAt == 50, "nothing stands before the cut")
        #expect(shown.lanes.axis(now: 70).first?.from == 50)
        #expect(after.tabs["s"]?.runs["server"] == before.tabs["s"]?.runs["server"] && after.tabs["s"]?.turn == before.tabs["s"]?.turn)
    }

    /// A turn or a stage that was over before the cut goes with it, and a teammate that went idle then keeps how long it took.
    @Test func aTrimBringsNothingFinishedBack() throws {
        var begun = event(.turnBegan, 5, id: "old", tab: "b"); begun.by = .prompt; begun.text = "Old prompt"
        var stage = TaskEvent(.stageBegan, at: 2, id: "1", text: "Plan"), over = TaskEvent(.stageEnded, at: 4, id: "1")
        stage.tab = nil; over.tab = nil
        var mate = event(.jobStarted, 6, id: "m", tab: "b"); mate.job = .subagent; mate.startedAt = 6; mate.text = "Map"
        var idle = event(.jobChanged, 9, id: "m", tab: "b"); idle.state = .idle
        var events = [TaskEvent(.recordingBegan, at: 0), stage, event(.tabOpened, 3, tab: "b"), over, begun, mate, idle, event(.turnEnded, 10, id: "old", tab: "b")]
        for turn in 0..<6 {
            var next = event(.turnBegan, Double(100 + 10 * turn), id: "t\(turn)"); next.by = .prompt; next.text = "Prompt \(turn)"
            events += [next, event(.turnEnded, Double(105 + 10 * turn), id: "t\(turn)")]
        }
        let trimmed = try #require(TaskHistoryFile.trimmed(events, limit: 15, kept: 4)), timeline = TaskTimeline(trimmed)
        #expect(timeline.stops.map(\.text) == ["Earlier history is no longer kept", "Already running", "Prompt 4", "Prompt 5"])
        #expect(timeline.stops[1].items.map { ($0.endedAt ?? 0) - $0.at } == [3])
        #expect(timeline.lanes.axis(now: 200).first?.from == 140)
        #expect(timeline.lanes.spans.filter { $0.lane == .agents }.map(\.at) == [140, 150], "it worked before the cut alone")
        var woke = idle; woke.at = 20; woke.state = .running
        let again = TaskTimeline(try #require(TaskHistoryFile.trimmed(Array(events[..<8]) + [woke] + events[8...], limit: 15, kept: 4)))
        #expect(again.lanes.axis(now: 200).first?.from == 140 && again.lanes.spans.contains { $0.at == 140 && $0.endedAt == nil })
        #expect(timeline.lanes.spans.filter { $0.lane == .input }.map(\.text) == ["Prompt 4", "Prompt 5"])
    }
}
