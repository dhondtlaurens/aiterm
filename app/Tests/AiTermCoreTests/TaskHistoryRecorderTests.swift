import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

/// The events between two readings of a task's tabs, and that a relaunch carries on from the ones already written.
struct TaskHistoryRecorderTests {
    private let task = TaskItem.make(project: UUID(), title: "Work", createdAt: Date(timeIntervalSince1970: 0))

    private func tab(_ id: String = "s", _ state: SessionState = .idle, turn: TurnInfo? = nil, jobs: [JobRun]? = nil,
                     agent: SessionAgent = .claude, detail: String? = nil, key: String? = nil) -> SessionInfo {
        var tab = SessionInfo.make(id, task: task.id, agent: agent, state: state)
        tab.turn = turn; tab.jobs = jobs; tab.statusDetail = detail; tab.tabKey = key
        return tab
    }

    private func turn(_ id: String, _ at: Double, _ by: TurnInfo.Origin? = .prompt, _ text: String? = "Fix it") -> TurnInfo {
        TurnInfo(id: id, at: at, by: by, text: by == .prompt ? text : nil)
    }

    private func run(_ id: String = "b", at: Double, _ changes: (JobRun.State, Double)..., port: Int? = nil) -> JobRun {
        JobRun(id: id, kind: .shell, text: "make \(id)", startedAt: at, port: port, changes: changes.map { .init(state: $0.0, at: $0.1) })
    }

    /// A recorder on a task that existed at 100, its idle tab read.
    private func begun(_ tabs: [SessionInfo]? = nil) -> TaskHistoryRecorder {
        var recorder = TaskHistoryRecorder(events: [])
        _ = recorder.begin(task, at: 100)
        _ = recorder.observe(tabs ?? [tab()], at: 100)
        return recorder
    }

    private func kinds(_ events: [TaskEvent]) -> [TaskEvent.Kind] { events.map(\.kind) }

    @Test func anExistingTaskBeginsWhereRecordingDoesAndANewOneWithItsOpening() {
        var old = TaskHistoryRecorder(events: [])
        #expect(old.begin(task, at: 100) == [TaskEvent(.recordingBegan, at: 100)])
        #expect(old.begin(task, at: 101).isEmpty, "once")
        #expect(old.observe([tab()], at: 101).map(\.found) == [true], "its tabs were there")
        #expect(old.observe([tab(), tab("t")], at: 102).map(\.found) == [nil], "the next one opened")
        var new = TaskHistoryRecorder(events: [])
        let made = TaskItem.make(project: UUID(), title: "New", createdAt: Date(timeIntervalSince1970: 90))
        #expect(new.begin(made, startedBy: "Reviews", at: 100) == [TaskEvent(.taskOpened, at: 90, text: "Started by “Reviews”")])
        #expect(new.observe([tab()], at: 101).map(\.found) == [nil])
    }

    /// Work that ended before recording began is no history; work under way then is.
    @Test func whatEndedBeforeRecordingIsLeftOut() {
        var recorder = TaskHistoryRecorder(events: [])
        _ = recorder.begin(task, at: 100)
        let first = recorder.observe([tab(turn: turn("old", 50), jobs: [run("gone", at: 10, (.done, 20)), run("live", at: 30), run("late", at: 40, (.failed, 100))])], at: 101)
        #expect(kinds(first) == [.tabOpened, .jobStarted, .jobStarted, .jobChanged])
        #expect(first[1].id == "live@30000" && first[1].at == 100 && first[1].startedAt == 30)
        #expect(first[2].id == "late@40000" && first[3].state == .failed)
        let working = recorder.observe([tab("s", .working, turn: turn("old", 50))], at: 102)
        #expect(kinds(working) == [.turnBegan] && working[0].at == 100, "the turn went on after all")
    }

    @Test func aWatcherKeepsItsCommandAndResumeAcrossPromptsAndReplay() throws {
        var recorder = begun()
        let agent = JobRun(id: "a", kind: .subagent, text: "Watch", startedAt: 111, changes: [.init(state: .ended, at: 115)])
        var events = recorder.observe([tab("s", .done, turn: turn("1", 110), jobs: [agent])], at: 116)
        let json = """
        [{"id":"wait","kind":"shell","text":"sleep 60","ownerLabel":"Watch","startedAt":112,
          "owner":{"id":"a","startedAt":111},"changes":[]}]
        """
        var jobs = [agent] + (try JSONDecoder().decode([JobRun].self, from: Data(json.utf8)))
        func next() -> [SessionInfo] { [tab("s", .working, turn: turn("2", 120), jobs: jobs)] }
        events += recorder.observe(next(), at: 121)
        let waiting = TaskTimeline(events)
        #expect(waiting.stops.map(\.runningCount) == [1, 0])
        #expect(waiting.stops[0].items.last?.text == "Watch · Shell")
        #expect(waiting.stops[0].items.last?.help == "sleep 60")
        jobs[1].changes = [.init(state: .done, at: 180)]
        jobs.append(JobRun(id: "a", kind: .subagent, text: "Subagent", startedAt: 181))
        events += recorder.observe(next(), at: 182)
        jobs[2].owner = jobs[1].owner
        jobs[2].displayLabel = "Watch"
        events += recorder.observe(next(), at: 183)
        let replay = try JSONDecoder().decode([TaskEvent].self, from: JSONEncoder().encode(events))
        #expect(TaskTimeline(replay).stops.map(\.runningCount) == [1, 0])
        #expect(recorder.observe(next(), at: 184).isEmpty)
    }

    @Test func aTurnBeginsEndsAndIsAmendedInPlace() {
        var recorder = begun()
        let began = recorder.observe([tab("s", .working, turn: turn("1", 110, nil))], at: 110)
        #expect(kinds(began) == [.turnBegan] && began[0].by == nil)
        #expect(recorder.observe([tab("s", .working, turn: turn("1", 110, nil))], at: 111).isEmpty, "the same reading adds nothing")
        #expect(kinds(recorder.observe([tab("s", .done, turn: turn("1", 110, nil))], at: 120)) == [.turnEnded])
        let amended = recorder.observe([tab("s", .done, turn: turn("1", 110))], at: 121)
        #expect(kinds(amended) == [.turnBegan] && amended[0].id == "1" && amended[0].at == 110 && amended[0].text == "Fix it")
        #expect(recorder.observe([tab("s", .idle, turn: turn("1", 110))], at: 122).isEmpty, "seen is no second end")
        #expect(kinds(recorder.observe([tab("s", .working, turn: turn("1", 110))], at: 130)) == [.turnResumed])
        var limited = tab("s", .done, turn: turn("1", 110)); limited.stoppedOn = StoppedOn(error: "rate_limit")
        #expect(recorder.observe([limited], at: 131).map(\.error) == ["rate_limit"])
    }

    /// An agent whose posts are missing still has turns, from its state; its own post names the one just opened.
    @Test func aTurnNoPostNamedIsOpenedOnTheTabsState() {
        var recorder = begun()
        let unnamed = recorder.observe([tab("s", .working)], at: 110)
        #expect(kinds(unnamed) == [.turnBegan] && unnamed[0].by == nil)
        let named = recorder.observe([tab("s", .working, turn: turn("1", 111))], at: 111)
        #expect(named.map(\.replaces) == [unnamed[0].id])
        _ = recorder.observe([tab()], at: 120)
        #expect(kinds(recorder.observe([tab("s", .working)], at: 130)) == [.turnBegan])
        let late = recorder.observe([tab("s", .working, turn: turn("2", 150))], at: 150)
        #expect(kinds(late) == [.turnEnded, .turnBegan] && late[1].replaces == nil, "too late to be the same one")
    }

    @Test func aWaitTakesItsTextLateAndEndsWithoutAnAnswer() {
        var recorder = begun()
        let working = turn("1", 110)
        _ = recorder.observe([tab("s", .working, turn: working)], at: 110)
        let asked = recorder.observe([tab("s", .needsInput, turn: working)], at: 111)
        #expect(kinds(asked) == [.inputAsked] && asked[0].text == nil)
        let late = recorder.observe([tab("s", .needsInput, turn: working, detail: "Write the plan?")], at: 112)
        #expect(late.map(\.id) == [asked[0].id] && late[0].text == "Write the plan?")
        #expect(recorder.observe([tab("s", .needsInput, turn: working)], at: 113).isEmpty, "a text that goes says nothing")
        #expect(kinds(recorder.observe([tab("s", .needsInput, turn: working, detail: "Another?")], at: 114)) == [.waitOver, .inputAsked])
        #expect(kinds(recorder.observe([tab("s", .working, turn: working)], at: 115)) == [.waitOver])
    }

    /// Each change of a run once, however the readings fall; a run no longer named ended, and nothing says how.
    @Test func aJobEndsOnEvidenceAlone() {
        var recorder = begun()
        #expect(kinds(recorder.observe([tab(jobs: [run(at: 110)])], at: 110)) == [.jobStarted])
        #expect(recorder.observe([tab(jobs: nil)], at: 111).isEmpty, "a reader that has not read says nothing")
        let port = recorder.observe([tab(jobs: [run(at: 110, port: 3000)])], at: 112)
        #expect(kinds(port) == [.jobStarted] && port[0].port == 3000 && port[0].at == 110)
        let both = recorder.observe([tab(jobs: [run(at: 110, (.idle, 113), (.running, 114), (.idle, 115), port: 3000)])], at: 116)
        #expect(both.map(\.state) == [.idle, .running, .idle] && both.map(\.at) == [113, 114, 115])
        #expect(kinds(recorder.observe([tab(jobs: [run(at: 110, (.idle, 113), (.running, 114), (.idle, 115), port: 3000), run(at: 120)])], at: 120))
                == [.jobStarted], "a reused id is another run")
        let gone = recorder.observe([tab(jobs: [run(at: 120, (.done, 125))])], at: 126)
        #expect(gone.map(\.state) == [.done, .ended])
        #expect(recorder.observe([tab(jobs: [run(at: 120, (.done, 125)), run(at: 110)])], at: 127).isEmpty, "closed stays closed")
    }

    @Test func aTabThatMovesWindowsHasNotClosed() {
        let job = run(at: 105)
        var recorder = begun([tab("s", .working, turn: turn("1", 104), jobs: [job])])
        #expect(recorder.observe([], at: 110).isEmpty && recorder.isWaiting)
        #expect(recorder.observe([tab("s", .working, turn: turn("1", 104), jobs: [job])], at: 111).isEmpty && !recorder.isWaiting)
        _ = recorder.observe([], at: 120)
        #expect(recorder.observe([], at: 124).isEmpty)
        let closed = recorder.observe([], at: 126)
        #expect(kinds(closed) == [.jobChanged, .turnEnded, .tabClosed] && closed.allSatisfy { $0.at == 120 })
        #expect(recorder.observe([], at: 140).isEmpty && !recorder.isWaiting)
    }

    @Test func anAgentThatExitsEndsItsTurnAndItsJobs() {
        var recorder = begun([tab("s", .needsInput, turn: turn("1", 104), jobs: [run(at: 105)])])
        #expect(kinds(recorder.observe([tab(jobs: [], agent: .shell)], at: 110)) == [.waitOver, .turnEnded, .jobChanged])
        #expect(recorder.observe([tab(jobs: [], agent: .shell)], at: 111).isEmpty)
    }

    /// A reviewer's tab opens and closes; its turns are the review's own.
    @Test func aHelperTabHasNoTurns() {
        var recorder = begun()
        let opened = recorder.observe([tab(), tab("h", .working, turn: turn("r", 110), agent: .codex, key: "psg-review-1")], at: 110)
        #expect(kinds(opened) == [.tabOpened] && opened[0].helper == true && opened[0].agent == .codex)
        #expect(recorder.observe([tab(), tab("h", .working, jobs: [run(at: 111)], agent: .codex, key: "psg-review-1")], at: 111).isEmpty, "nor jobs")
    }

    /// A tab is read as a shell before its agent starts in it; a terminal you use for something else later stays one.
    @Test func aTabIsNamedByTheAgentThatStartsInIt() {
        var recorder = begun()
        let shell = [tab(), tab("h", agent: .shell, key: "psg-review-1"), tab("t", agent: .shell)]
        #expect(recorder.observe(shell, at: 110).map(\.agent) == [.shell, .shell])
        let started = recorder.observe([tab(), tab("h", agent: .agy, key: "psg-review-1"), shell[2]], at: 200)
        #expect(kinds(started) == [.tabOpened] && started[0].tab == "h" && started[0].agent == .agy && started[0].at == 110 && started[0].helper == true)
        #expect(recorder.observe([tab(), shell[1], shell[2]], at: 201).isEmpty, "its agent exiting changes nothing")
        #expect(recorder.observe([tab(), shell[1], tab("t", agent: .claude)], at: 202).isEmpty)
    }

    /// The turn before holds the tab while its child runs; a prompt sent then is the only one that ends.
    @Test func aPromptOverAnOpenTurnEndsThatOne() {
        var recorder = begun()
        _ = recorder.observe([tab("s", .working, turn: turn("1", 110))], at: 110)
        let next = recorder.observe([tab("s", .working, turn: turn("2", 120))], at: 121)
        #expect(kinds(next) == [.turnEnded, .turnBegan] && next.map(\.id) == ["1", "2"] && next[0].at == 120)
        #expect(recorder.observe([tab("s", .done, turn: turn("2", 120))], at: 130).map(\.id) == ["2"])
    }

    private func agent(_ id: String, at: Double, _ changes: (JobRun.State, Double)...) -> JobRun {
        JobRun(id: id, kind: .subagent, text: "Map", startedAt: at, changes: changes.map { .init(state: $0.0, at: $0.1) })
    }

    @Test func aTeammatesShellUsesTheRecordedKeyWhenTheTranscriptReplacesTheHook() {
        var recorder = begun()
        let hook = recorder.observe([tab(turn: turn("first", 105), jobs: [agent("a", at: 111.5)])], at: 112)
        var shell = run("shell", at: 113)
        shell.owner = .init(id: "a", startedAt: 110)
        let next = recorder.observe([tab(turn: turn("next", 115), jobs: [agent("a", at: 110, (.idle, 114)), shell])], at: 116)
        #expect(next.first { $0.job == .shell }?.owner == "a@111500")
        #expect(TaskTimeline(hook + next).stops.map(\.runningCount) == [1, 0])
    }

    /// Its hook reports a teammate a moment before its transcript does, with a later start.
    @Test func aTeammateItsHookAndItsTranscriptReportIsOneRun() {
        var recorder = begun()
        let hook = recorder.observe([tab(jobs: [agent("a", at: 111.5)])], at: 112)
        #expect(kinds(hook) == [.jobStarted])
        #expect(recorder.observe([tab(jobs: [agent("a", at: 110)])], at: 114).isEmpty)
        let idle = recorder.observe([tab(jobs: [agent("a", at: 110, (.idle, 150))])], at: 151)
        #expect(idle.map(\.id) == [hook[0].id] && idle[0].state == .idle)
        #expect(recorder.observe([tab(jobs: [agent("a", at: 110, (.idle, 150))])], at: 152).isEmpty)
        let resumed = recorder.observe([tab(jobs: [agent("b", at: 160, (.ended, 170)), agent("b", at: 180)])], at: 181)
        #expect(resumed.filter { $0.id?.hasPrefix("b@") == true }.map(\.kind) == [.jobStarted, .jobChanged, .jobStarted], "two runs are still two")
    }

    /// The end of a large record is read after a restart: what started before it is not over for being absent.
    @Test func aRunFromBeforeThePartThatWasReadHasNotEnded() {
        var recorder = begun([tab(jobs: [run(at: 105), run("c", at: 150)])])
        var clipped = tab(jobs: []); clipped.jobsFrom = 140
        #expect(recorder.observe([clipped], at: 200).map(\.id) == ["c@150000"])
        func found(_ changes: (JobRun.State, Double)...) -> JobRun {
            JobRun(id: "b", kind: .shell, text: "Background terminal", startedAt: 190, changes: changes.map { .init(state: $0.0, at: $0.1) })
        }
        clipped.jobs = [found()]
        #expect(recorder.observe([clipped], at: 201).isEmpty, "a poll shows it again, with a later start and without its command")
        clipped.jobs = [found((.done, 205))]
        let done = recorder.observe([clipped], at: 206)
        #expect(done.map(\.id) == ["b@105000"] && done[0].state == .done && recorder.observe([clipped], at: 207).isEmpty)
        clipped.jobs = [found((.done, 205)), run(at: 300)]
        #expect(recorder.observe([clipped], at: 301).map(\.id) == ["b@300000"], "its id used again is another run")
        var exited = begun([tab(jobs: [run(at: 105)])])
        #expect(kinds(exited.observe([tab(jobs: [], agent: .shell)], at: 210)) == [.jobChanged])
    }

    /// Every event goes through its file's form, and a recorder made from them knows what the first one did.
    @Test func aRelaunchStartsNothingTwiceAndInventsNoEnd() throws {
        let working = tab("s", .needsInput, turn: turn("1", 110), jobs: [run(at: 111, (.idle, 112)), run("c", at: 112)], detail: "Go on?")
        var first = TaskHistoryRecorder(events: []), events = first.begin(task, at: 100)
        events += first.observe([tab()], at: 100) + first.observe([working], at: 113)
        let read = try JSONDecoder().decode([TaskEvent].self, from: JSONEncoder().encode(events))
        #expect(read == events)
        var second = TaskHistoryRecorder(events: read)
        #expect(second.tabs == first.tabs && second.since == first.since)
        #expect(second.begin(task, at: 200).isEmpty && kinds(second.resume(launched: 190, with: [working], at: 200)) == [.recordingResumed])
        #expect(second.observe([working], at: 200).isEmpty)
        let later = second.observe([tab("s", .done, turn: turn("1", 110), jobs: [run(at: 111, (.idle, 112), (.stopped, 150))])], at: 201)
        #expect(kinds(later) == [.turnEnded, .waitOver, .jobChanged, .jobChanged] && later[2].at == 150)
        #expect(second.observe([tab("s", .done, turn: turn("1", 110)), tab("new")], at: 202).map(\.found) == [nil])
    }

    /// What was found over after the time away ended when recording last knew it, not when AiTerm came back.
    @Test func whatEndedWhileAiTermWasClosedIsNotWorkUntilItsReturn() {
        let job = run(at: 105), working = tab("s", .working, turn: turn("1", 104), jobs: [job])
        var first = TaskHistoryRecorder(events: []), events = first.begin(task, at: 100)
        events += first.observe([working], at: 110)
        let paused = first.pause(at: 500)
        #expect(paused == [TaskEvent(.recordingPaused, at: 500)])
        var second = TaskHistoryRecorder(events: events + paused)
        _ = second.resume(launched: 9000, with: [tab()], at: 9001)
        let found = second.observe([tab("s", .done, turn: turn("1", 104), jobs: [run("n", at: 800, (.done, 900))])], at: 9001)
        #expect(kinds(found) == [.turnEnded, .jobStarted, .jobChanged, .jobChanged] && found.map(\.at) == [500, 800, 900, 500])
        var third = TaskHistoryRecorder(events: events + paused)
        _ = third.resume(launched: 9000, with: [working], at: 9001)
        #expect(third.observe([working], at: 9001).isEmpty)
        #expect(third.observe([tab("s", .done, turn: turn("1", 104), jobs: [job])], at: 9100).map(\.at) == [9100], "seen ending, it is told as seen")
        var idle = begun()
        #expect(idle.pause(at: 500).isEmpty)
        var catching = TaskHistoryRecorder(events: events + paused)
        _ = catching.resume(launched: 9000, with: [working], at: 9001)
        #expect(catching.observe([tab("s", .done, turn: turn("1", 104))], at: 9001).map(\.at) == [500], "its jobs are not read yet")
        #expect(catching.observe([tab("s", .done, turn: turn("1", 104), jobs: [])], at: 9010).map(\.at) == [500], "read later, they still ended then")
        var prompted = TaskHistoryRecorder(events: events + paused)
        _ = prompted.resume(launched: 9000, with: [working], at: 9001)
        #expect(prompted.observe([tab("s", .working, turn: turn("2", 8000), jobs: [job])], at: 9001).map(\.at) == [500, 8000])
        var moving = TaskHistoryRecorder(events: events + paused)
        _ = moving.resume(launched: 9000, with: [], at: 9001)
        #expect(moving.observe([], at: 9001).isEmpty && moving.observe([working], at: 9003).isEmpty, "a tab still gets its moment to return")
    }

    /// Only hooks count an agent's children, so a relaunch finds none of those still at work.
    @Test func aChildFromBeforeARelaunchEndsWithItsTurn() {
        let working = tab("s", .working, turn: turn("1", 104), jobs: [agent("a", at: 105)])
        var first = TaskHistoryRecorder(events: []), events = first.begin(task, at: 100)
        events += first.observe([working], at: 110) + first.pause(at: 120)
        var second = TaskHistoryRecorder(events: events)
        _ = second.resume(launched: 130, with: [working], at: 131)
        #expect(second.observe([tab("s", .working, turn: turn("1", 104), jobs: [])], at: 131).isEmpty)
        let over = second.observe([tab("s", .done, turn: turn("1", 104), jobs: [])], at: 200)
        #expect(kinds(over) == [.turnEnded, .jobChanged] && over[1].at == 200)
        var attached = begun([working])
        attached.helperAttached()
        var clipped = tab("s", .working, turn: turn("1", 104), jobs: []); clipped.jobsFrom = 150
        #expect(attached.observe([clipped], at: 160).isEmpty, "nor does a helper that restarts alone")
        clipped.state = .done
        #expect(kinds(attached.observe([clipped], at: 170)) == [.turnEnded, .jobChanged], "a record read from its end lacks terminals, not children")
    }

    /// What a run did before recording began keeps its own times, so nothing is said to have taken longer.
    @Test func aTeammateFromBeforeRecordingKeepsItsTimes() {
        func told(_ changes: (JobRun.State, Double)...) -> TaskTimeline {
            var mate = agent("a", at: 80); mate.changes = changes.map { .init(state: $0.0, at: $0.1) }
            var recorder = TaskHistoryRecorder(events: [])
            return TaskTimeline(recorder.begin(task, at: 100) + recorder.observe([tab(jobs: [mate])], at: 100))
        }
        let idle = told((.idle, 85))
        #expect(idle.stops.last?.items.map { ($0.endedAt ?? 0) - $0.at } == [5] && idle.lanes.spans.isEmpty)
        let awake = told((.idle, 85), (.running, 90))
        #expect(awake.lanes.spans.map(\.at) == [100] && awake.lanes.spans[0].endedAt == nil && awake.lanes.axis(now: 200).first?.from == 100)
    }

    /// Two tabs found at work in one reading, neither named by a post, are two turns.
    @Test func unnamedTurnsOfTwoTabsAreTheirOwn() {
        var recorder = begun([tab(), tab("t")])
        let both = recorder.observe([tab("s", .working), tab("t", .working)], at: 110)
        #expect(Set(both.map(\.id)).count == 2)
        let timeline = TaskTimeline(both + recorder.observe([tab("s", .done), tab("t", .working)], at: 120))
        #expect(timeline.stops.map(\.mark) == [.done, .running])
    }

    // MARK: The Operator's side

    private func facts(_ stage: DrivenFacts.Stage? = .init(id: "1", name: "Plan"), takenOver: Bool = false, pending: SignalWorkerReply? = nil,
                       reply: String? = nil, asks: String? = nil, conversation: String = "c", decisions: [DrivenFacts.Decision] = []) -> DrivenFacts {
        DrivenFacts(stage: stage, takenOver: takenOver, workers: [
            .init(tab: "main", session: "s", conversation: conversation, pending: pending, reply: reply,
                  question: asks.map { .init(id: reply ?? "", text: $0) })
        ], decisions: decisions)
    }

    @Test func aStageBeginsOnceAndEndsWhenTheNextOneBegins() {
        var recorder = TaskHistoryRecorder(events: [])
        _ = recorder.begin(task, at: 100)
        let first = recorder.observeStage(facts(.init(id: "1", name: "Plan", startedAt: 50)), at: 100)
        #expect(kinds(first) == [.stageBegan] && first[0].found == true && first[0].text == "Plan")
        #expect(recorder.observe([tab()], at: 100).map(\.found) == [true], "its tabs were still there before recording")
        #expect(recorder.observe(facts(), launched: 90, at: 101).isEmpty)
        let next = recorder.observe(facts(.init(id: "2", name: "Implement", startedAt: 102)), launched: 90, at: 102)
        #expect(kinds(next) == [.stageEnded, .stageBegan] && next[0].id == "1" && next[1].found == nil)
        #expect(kinds(recorder.observe(facts(.init(id: "2", name: "Implement", ended: true)), launched: 90, at: 103)) == [.stageEnded])
        #expect(kinds(recorder.observe(facts(.init(id: "2", name: "Implement")), launched: 90, at: 104)) == [.stageBegan], "it goes on")
        #expect(kinds(recorder.observe(facts(nil, takenOver: true), launched: 90, at: 105)) == [.takenOver])
        #expect(recorder.observe(facts(nil, takenOver: true), launched: 90, at: 106).isEmpty)
    }

    /// A reply carries no time, so the first one read in a launch is never news, however late it is read.
    @Test func aQuestionFromBeforeTheLaunchIsNeverANewOne() {
        var recorder = begun()
        _ = recorder.observe(facts(), launched: 90, at: 101)
        #expect(recorder.observe(facts(reply: "old", asks: "Which key?"), launched: 90, at: 150).isEmpty)
        #expect(recorder.observe(facts(reply: "old", asks: "Which key?"), launched: 90, at: 151).isEmpty)
        let asked = recorder.observe(facts(reply: "new", asks: "Which cap?"), launched: 90, at: 152)
        #expect(kinds(asked) == [.questionAsked] && asked[0].tab == "s" && asked[0].text == "Which cap?")
        #expect(recorder.observe(facts(reply: "new", asks: "Which cap?"), launched: 90, at: 153).isEmpty)
        #expect(recorder.observe(facts(reply: "other", asks: "Which day?", conversation: "d"), launched: 90, at: 154).isEmpty,
                "nor is the first one of another conversation")
    }

    /// A prompt AiTerm typed into a worker is the Operator's; the next one there is yours.
    @Test func aMessageTheOperatorSentIsNotYourPrompt() {
        var recorder = begun()
        _ = recorder.observe([tab("s", .done, turn: turn("1", 110))], at: 110)
        let sent = facts(pending: .init(at: Date(timeIntervalSince1970: 120), fingerprint: nil))
        func next(_ id: String, _ at: Double, _ facts: DrivenFacts) -> Bool? {
            _ = recorder.observeStage(facts, at: at)
            return recorder.observe([tab("s", .working, turn: turn(id, at))], at: at).last { $0.kind == .turnBegan }?.driven
        }
        #expect(next("2", 121, sent) == true)
        #expect(next("3", 300, sent) == nil, "one message begins one turn")
        _ = recorder.observeStage(facts(pending: .init(at: Date(timeIntervalSince1970: 400), fingerprint: nil)), at: 400)
        #expect(next("4", 420, facts()) == nil, "a refused message is no longer pending")
        let note = recorder.observe([tab("s", .working, turn: turn("5", 430, .prompt, "[AiTerm] The person paused the Operator."))], at: 430)
        #expect(note.last?.driven == true, "nothing is pending for the note a pause sends")
        let late = recorder.observe([tab("s", .working, turn: turn("6", 440, nil))], at: 440)
            + recorder.observe([tab("s", .working, turn: turn("6", 440, .prompt, "[AiTerm] The person paused the Operator."))], at: 441)
        #expect(late.last?.driven == true && TaskTimeline(late).lanes.spans.allSatisfy { $0.lane != .input }, "nor when its words come late")
    }

    @Test func whatAnswersAMessageOfThisLaunchCounts() {
        var recorder = begun()
        func sent(_ at: Double) -> SignalWorkerReply { .init(at: Date(timeIntervalSince1970: at), fingerprint: nil) }
        #expect(kinds(recorder.observe(facts(pending: sent(120)), launched: 90, at: 120)) == [.stageBegan])
        #expect(kinds(recorder.observe(facts(reply: "r", asks: "Which key?"), launched: 90, at: 130)) == [.questionAsked])
        var earlier = begun()
        _ = earlier.observe(facts(pending: sent(80)), launched: 90, at: 120)
        #expect(earlier.observe(facts(reply: "r", asks: "Which key?"), launched: 90, at: 130).isEmpty, "that message was sent before this launch")
    }

    /// The worker's report and the transcript's copy of it ask the same under two ids, until its next turn.
    @Test func oneQuestionReadTwoWaysIsToldOnce() {
        var recorder = begun()
        _ = recorder.observe(facts(reply: "start"), launched: 90, at: 101)
        #expect(recorder.observe(facts(reply: "report", asks: "Which key?"), launched: 90, at: 102).count == 1)
        #expect(recorder.observe(facts(reply: "transcript", asks: "Which key?"), launched: 90, at: 103).isEmpty)
        _ = recorder.observe([tab("s", .working, turn: turn("9", 104))], at: 104)
        #expect(recorder.observe(facts(reply: "again", asks: "Which key?"), launched: 90, at: 105).count == 1)
    }

    @Test func decisionsAndAnswersAreToldOnceAndOldOnesNever() {
        var recorder = begun()
        func decision(_ id: String, _ at: Double, _ outcome: DrivenFacts.Decision.Outcome? = nil) -> DrivenFacts {
            facts(decisions: [.init(id: id, text: "Merge !42?", askedAt: at, outcome: outcome)])
        }
        _ = recorder.observe(facts(), launched: 90, at: 101)
        #expect(recorder.observe(decision("old", 50), launched: 90, at: 102).isEmpty)
        #expect(recorder.observe(decision("old", 50, .approved), launched: 90, at: 103).isEmpty)
        let asked = recorder.observe(decision("a", 110), launched: 90, at: 111)
        #expect(kinds(asked) == [.decisionAsked] && asked[0].at == 110)
        #expect(recorder.observe(decision("a", 110, .approved), launched: 90, at: 112).map(\.outcome) == [.approved])
        #expect(recorder.observe(decision("a", 110, .approved), launched: 90, at: 113).isEmpty)
        #expect(kinds(recorder.observe(decision("b", 120, .withdrawn), launched: 90, at: 121)) == [.decisionAsked, .decided])
        #expect(recorder.answered("q", tab: "s", text: "Use A.", person: false, at: 122).count == 1)
        #expect(recorder.answered("q", tab: "s", text: "Use A.", person: false, at: 123).isEmpty)
    }

    @Test func aRelaunchCarriesOnTheOperatorsSide() {
        var first = TaskHistoryRecorder(events: [])
        var events = first.begin(task, at: 100)
        events += first.observe(facts(reply: "start"), launched: 90, at: 101)
        let open = facts(reply: "q", asks: "Which key?", decisions: [.init(id: "a", text: "Merge?", askedAt: 110, outcome: nil)])
        events += first.observe(open, launched: 90, at: 111)
        #expect(kinds(events) == [.recordingBegan, .stageBegan, .questionAsked, .decisionAsked])
        var second = TaskHistoryRecorder(events: events)
        #expect(second.observe(open, launched: 200, at: 201).isEmpty)
    }
}
