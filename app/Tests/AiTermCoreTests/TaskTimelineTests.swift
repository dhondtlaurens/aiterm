import Foundation
import Testing
@testable import AiTermCore

/// A task's events as stops.
struct TaskTimelineTests {
    private func event(_ kind: TaskEvent.Kind, _ at: Double, tab: String? = "s", id: String? = nil, _ text: String? = nil,
                       _ change: (inout TaskEvent) -> Void = { _ in }) -> TaskEvent {
        var event = TaskEvent(kind, at: at, tab: tab, id: id, text: text)
        change(&event)
        return event
    }
    private func prompt(_ id: String, _ at: Double, _ text: String? = "Fix it", by: TurnInfo.Origin? = .prompt, replaces: String? = nil) -> TaskEvent {
        event(.turnBegan, at, id: id, text) { $0.by = by; $0.agent = .claude; $0.replaces = replaces }
    }
    private func sent(_ id: String, _ at: Double, _ text: String) -> TaskEvent {
        var event = prompt(id, at, text)
        event.driven = true
        return event
    }
    private func job(_ id: String, _ at: Double, _ label: String?, kind: BackgroundJob.Kind = .shell) -> TaskEvent {
        event(.jobStarted, at, id: id, "run \(id)") { $0.label = label; $0.job = kind; $0.startedAt = at }
    }
    private func change(_ id: String, _ at: Double, _ state: JobRun.State) -> TaskEvent { event(.jobChanged, at, id: id) { $0.state = state } }

    @Test func everyPromptIsAStopWithItsWorkUnderIt() throws {
        let timeline = TaskTimeline([
            TaskEvent(.taskOpened, at: 1, text: "Task opened"), event(.tabOpened, 2) { $0.agent = .claude },
            prompt("1", 3, "Plan it"), job("a", 4, "Map the code"), change("a", 9, .done),
            event(.inputAsked, 10, id: "w", "Write the plan?"), event(.waitOver, 12, id: "w"), event(.turnEnded, 13, id: "1"),
            prompt("2", 20, "Build it"), job("b", 21, nil), job("c", 22, "Serve"), change("c", 25, .failed)])
        #expect(timeline.stops.map(\.text) == ["Task opened", "Claude Code tab opened", "Plan it", "Build it"])
        #expect(timeline.stops.map(\.mark) == [.event, .event, .done, .running])
        #expect(timeline.stops[2].items.map(\.text) == ["Map the code", "Asked you: Write the plan?"])
        #expect(timeline.stops[2].items.map(\.mark) == [.succeeded, .ended] && timeline.stops[2].items[0].endedAt == 9)
        let late = TaskTimeline([prompt("1", 3), event(.inputAsked, 10, id: "w"), event(.inputAsked, 10, id: "w", "Write the plan?")])
        #expect(late.stops[0].items.map(\.help) == ["Asked you: Write the plan?"] && late.stops[0].items[0].mark == .waiting)
        #expect(timeline.stops[3].items.map(\.text) == ["run b", "Serve"] && timeline.stops[3].items.map(\.mark) == [.running, .failed])
        #expect(timeline.openStop == timeline.stops[3].id && timeline.startedAt == 1)
    }

    /// A finished job's notice wakes the agent: no prompt of yours, so no stop, and the turn it belongs to is open again.
    @Test func aContinuationGoesUnderThePromptItFollows() {
        let events = [prompt("1", 1), event(.turnEnded, 2, id: "1"), prompt("2", 5, nil, by: .continued), job("a", 6, "Look again")]
        let open = TaskTimeline(events)
        #expect(open.stops.map(\.text) == ["Fix it"] && open.stops[0].mark == .running && open.stops[0].items.count == 1)
        #expect(TaskTimeline(events + [event(.turnEnded, 8, id: "2")]).stops[0].mark == .done)
        #expect(TaskTimeline([prompt("2", 5, nil, by: .continued)]).stops.map(\.text) == ["Work went on"])
    }

    @Test func aLaterReadingNamesTheSameStop() {
        let unknown = [prompt("1", 1, nil, by: nil), event(.turnEnded, 2, id: "1")]
        #expect(TaskTimeline(unknown).stops.map(\.text) == ["New turn"])
        #expect(TaskTimeline(unknown + [prompt("1", 1, "The same words")]).stops.map(\.text) == ["The same words"])
        #expect(TaskTimeline([prompt("0", 0), prompt("1", 1, nil, by: nil), prompt("1", 1, nil, by: .continued)]).stops.map(\.text) == ["Fix it"])
        let named = TaskTimeline([prompt("state-1", 1, nil, by: nil), job("a", 1, "Early"), prompt("9", 2, "Go", replaces: "state-1"), event(.turnEnded, 3, id: "9")])
        #expect(named.stops.map(\.text) == ["Go"] && named.stops[0].mark == .done && named.stops[0].items.count == 1)
    }

    @Test func runningCountPrecedesGroupingAndIgnoresWaitsAndLabelAmendments() {
        let events = [prompt("1", 1), job("a", 2, "Watch", kind: .subagent), job("b", 3, "Check", kind: .subagent),
                      job("c", 4, "Build", kind: .subagent), change("b", 5, .idle), job("a", 2, "Watcher", kind: .subagent),
                      event(.jobStarted, 6, id: "server") { $0.port = 4000 }, event(.inputAsked, 7, id: "wait"),
                      prompt("2", 8), event(.tabOpened, 9, tab: "h") { $0.helper = true }]
        #expect(TaskTimeline(events).stops.map(\.runningCount) == [3, 1])
        let later = events + [change("b", 10, .running), change("a", 11, .ended), change("c", 12, .failed),
                              change("server", 13, .stopped), event(.tabClosed, 14, tab: "h")]
        #expect(TaskTimeline(later).stops.map(\.runningCount) == [1, 0])
        #expect(TaskTimeline(later + [change("b", 15, .done)]).stops[0].runningCount == 0)
    }

    @Test func aLateOwnerUsesTheOriginalStageAndAMissingOwnerDoesNotStealTheLatestPrompt() {
        var shell = job("s", 4, "Wait")
        shell.owner = "a"
        let events = [event(.stageBegan, 1, tab: nil, id: "1", "Plan"), job("a", 2, "Watch", kind: .subagent),
                      change("a", 3, .ended), event(.stageEnded, 4, tab: nil, id: "1"),
                      event(.stageBegan, 5, tab: nil, id: "2", "Build"), shell]
        #expect(TaskTimeline(events).stops.map(\.runningCount) == [1, 0])
        let delayed = TaskTimeline([prompt("first", 1), prompt("later", 3), shell, job("a", 2, "Watch", kind: .subagent)])
        #expect(delayed.stops.map(\.runningCount) == [2, 0])
        #expect(TaskTimeline([shell]).stops.count == 1)
        let missing = TaskTimeline([prompt("p", 3, "Other"), shell])
        #expect(missing.stops.map(\.text) == ["Already running", "Other"])
        #expect(missing.stops.first?.isTurn == true && missing.stops.first?.runningCount == 1)
        #expect(missing.openStop == "turn-p")
        let trimmed = TaskTimeline([TaskEvent(.earlierDropped, at: 3), prompt("p", 3, "Other"), shell])
        #expect(trimmed.stops.map(\.text) == ["Earlier history is no longer kept", "Already running", "Other"])
        #expect(missing.stops.first { $0.text == "Other" }?.items.isEmpty == true)
    }

    @Test func agentsStartedTogetherShareALine() throws {
        let timeline = TaskTimeline([prompt("1", 1), job("a", 2, "Read the app", kind: .subagent), job("b", 3, "Read the helper", kind: .subagent),
                                     job("s", 4, "Run tests"), change("a", 10, .done), change("b", 30, .idle), job("c", 500, "Check", kind: .subagent)])
        let items = timeline.stops[0].items
        #expect(items.map(\.text) == ["2 agents · Read the app, Read the helper", "Run tests", "Check"])
        #expect(items[0].mark == .succeeded && items[0].at == 2 && items[0].endedAt == 30 && items[0].help == "Read the app\nRead the helper")
        let failed = TaskTimeline([prompt("1", 1), job("a", 2, "A", kind: .subagent), job("b", 3, "B", kind: .subagent), change("a", 4, .failed), change("b", 5, .done)])
        #expect(failed.stops[0].items.map(\.mark) == [.failed])
    }

    /// Reviewers' tabs are the work of the turn that opened them; a tab of the task's own is a moment.
    @Test func helperTabsGoUnderTheTurnAndOthersAreStops() {
        func helper(_ tab: String, _ at: Double, _ agent: SessionAgent) -> TaskEvent { event(.tabOpened, at, tab: tab) { $0.agent = agent; $0.helper = true } }
        let timeline = TaskTimeline([event(.tabOpened, 0) { $0.agent = .claude; $0.found = true }, prompt("1", 1), helper("h", 2, .codex), helper("i", 3, .agy),
                                     event(.tabClosed, 60, tab: "h"), event(.tabClosed, 70, tab: "i"),
                                     event(.tabOpened, 80, tab: "t") { $0.agent = .shell }, event(.tabClosed, 90, tab: "t")])
        #expect(timeline.stops.map(\.text) == ["Fix it", "Terminal tab opened", "Terminal tab closed"])
        #expect(timeline.stops[0].items.map(\.text) == ["Codex and Antigravity helpers"])
        #expect(timeline.stops[0].items[0].mark == .ended && timeline.stops[0].items[0].endedAt == 70)
        let late = TaskTimeline([prompt("1", 1), helper("h", 2, .shell), event(.tabOpened, 3, tab: "t") { $0.agent = .shell }, prompt("2", 5), helper("h", 2, .codex),
                                 event(.tabOpened, 3, tab: "t") { $0.agent = .claude }])
        #expect(late.stops.map(\.text) == ["Fix it", "Claude Code tab opened", "Fix it"] && late.stops[0].items.map(\.text) == ["Codex helper"])
    }

    /// An agent's run whose outcome nobody said is over, not cancelled.
    @Test func anUnknownEndIsNotCalledStopped() {
        let timeline = TaskTimeline([prompt("1", 1), job("a", 2, "A", kind: .subagent), change("a", 9, .ended), job("b", 3, "B"), change("b", 4, .stopped)])
        #expect(timeline.stops[0].items.map(\.mark) == [.ended, .stopped])
    }

    @Test func workWithoutATurnIsNamedAsSuch() {
        let timeline = TaskTimeline([TaskEvent(.recordingBegan, at: 1), job("a", 2, "Serve")])
        #expect(timeline.stops.map(\.text) == ["History starts here", "Already running"] && timeline.stops[1].items.count == 1)
        #expect(TaskTimeline([]).isEmpty)
    }

    @Test func aTurnCutShortByAnErrorFailed() {
        let cut = event(.turnEnded, 2, id: "1") { $0.error = "rate_limit" }
        #expect(TaskTimeline([prompt("1", 1), cut]).stops[0].mark == .failed)
        #expect(TaskTimeline([prompt("1", 1), cut, event(.turnResumed, 3, id: "1")]).stops[0].mark == .running)
    }

    /// A task the Operator drives: its stages are the stops, and what was asked and answered is under them.
    @Test func aStageIsTheStopOfEverythingInIt() throws {
        let events = [
            TaskEvent(.taskOpened, at: 1, text: "Started by “Review requests”"), event(.stageBegan, 2, tab: nil, id: "1", "Plan"),
            event(.tabOpened, 3) { $0.agent = .claude }, prompt("1", 4, "Read .aiterm/signal.md"), job("a", 5, "Map the code"), change("a", 6, .done),
            event(.turnEnded, 7, id: "1"), event(.questionAsked, 8, id: "q", "Which retry key?")]
        let asking = TaskTimeline(events)
        #expect(asking.stops.map(\.text) == ["Started by “Review requests”", "Plan", "Claude Code tab opened"])
        #expect(asking.stops[1].mark == .waiting && asking.stops[1].items.map(\.text) == ["Map the code", "Worker asked: Which retry key?"])
        let answered = events + [sent("2", 9, "Read .aiterm/messages/1.md and act on it."), event(.answered, 9.5, id: "q", "The payment id."), event(.turnEnded, 12, id: "2"),
                                 prompt("3", 13, "The payment id. And add a test"), sent("4", 14, "[AiTerm] The Operator is resumed.")]
        let plan = TaskTimeline(answered).stops[1]
        #expect(plan.mark == .running && plan.items.map(\.text).suffix(2) == ["The payment id. And add a test", "Operator wrote: The Operator is resumed."]
                && plan.items.map(\.text).filter { $0.hasPrefix("Operator answered") }.count == 1,
                "the prompt an answer became is not told twice, however long it was; one of yours in its words is")
        let before = TaskTimeline(events.dropLast() + [sent("0", 7.5, "Rebase first"), event(.turnEnded, 7.8, id: "0"), events.last!] + answered.dropFirst(events.count))
        #expect(before.stops[1].items.map(\.text).contains("Operator wrote: Rebase first")
                && !before.stops[1].items.contains { $0.text.contains("messages/1.md") }, "a message just before the question is not its answer")
        #expect(plan.items.first { $0.text.hasPrefix("Worker asked") }?.mark == .ended, "answered, it waits no more")
        let next = TaskTimeline(answered + [event(.stageEnded, 20, tab: nil, id: "1"), event(.stageBegan, 20, tab: nil, id: "2", "Ship"),
                                            event(.decisionAsked, 21, tab: nil, id: "d", "Merge !42?")])
        #expect(next.stops.filter(\.isTurn).map(\.text) == ["Plan", "Ship"] && next.stops.filter(\.isTurn).map(\.mark) == [.done, .waiting])
        let ended = [event(.decided, 22, tab: nil, id: "d") { $0.outcome = .approved }, event(.stageEnded, 30, tab: nil, id: "2")]
        let after = TaskTimeline(answered + [event(.stageBegan, 20, tab: nil, id: "2", "Ship"), event(.decisionAsked, 21, tab: nil, id: "d", "Merge !42?")]
                                 + ended + [prompt("8", 40, "One more thing"), job("z", 41, "Run tests")])
        #expect(after.stops.filter(\.isTurn).map(\.text) == ["Plan", "Ship", "One more thing"])
        #expect(after.stops[after.stops.count - 2].items.map(\.text) == ["Asked you: Merge !42?", "You approved"])
        #expect(after.stops.last?.items.map(\.text) == ["Run tests"])
    }

    @Test func takingATaskOverEndsItsStage() {
        let timeline = TaskTimeline([event(.stageBegan, 1, tab: nil, id: "1", "Plan") { $0.found = true }, prompt("1", 2, "Mine"),
                                     event(.takenOver, 3, tab: nil, id: "1"), prompt("2", 4, "Go on")])
        #expect(timeline.stops.map(\.text) == ["Plan", "You took over", "Go on"] && timeline.stops.map(\.mark) == [.done, .event, .running])
        #expect(timeline.stops[0].items.map(\.text) == ["Mine"], "the stage's own prompt came before recording began")
    }
}
