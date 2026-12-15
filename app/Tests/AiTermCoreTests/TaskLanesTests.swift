import Foundation
import Testing
@testable import AiTermCore

/// A task's events as lanes over a squeezed axis.
struct TaskLanesTests {
    private func event(_ kind: TaskEvent.Kind, _ at: Double, _ id: String? = nil, _ text: String? = nil, tab: String? = "s",
                       _ change: (inout TaskEvent) -> Void = { _ in }) -> TaskEvent {
        var event = TaskEvent(kind, at: at, tab: tab, id: id, text: text)
        change(&event)
        return event
    }
    private func prompt(_ id: String, _ at: Double, _ text: String = "Fix it") -> TaskEvent { event(.turnBegan, at, id, text) { $0.by = .prompt } }
    private func job(_ id: String, _ at: Double, _ kind: BackgroundJob.Kind = .shell, port: Int? = nil) -> TaskEvent {
        event(.jobStarted, at, id, "run " + id) { $0.job = kind; $0.port = port }
    }
    private func change(_ id: String, _ at: Double, _ state: JobRun.State) -> TaskEvent { event(.jobChanged, at, id) { $0.state = state } }
    private func spans(_ events: [TaskEvent], _ lane: TaskLanes.Lane) -> [[Double?]] {
        TaskTimeline(events).lanes.spans.filter { $0.lane == lane }.map { [$0.at, $0.endedAt] }
    }

    @Test func eachKindOfWorkHasItsLane() {
        let events = [prompt("1", 1), job("a", 2, .subagent), job("t", 3), job("w", 4), job("w", 4, port: 3000), event(.tabOpened, 5, tab: "r") { $0.helper = true },
                      change("a", 10, .idle), change("a", 12, .running), change("a", 14, .done), change("t", 6, .failed), event(.tabClosed, 20, tab: "r"),
                      event(.inputAsked, 15, "q", "Go on?"), event(.waitOver, 18, "q"), event(.turnEnded, 19, "1")]
        #expect(TaskTimeline(events).lanes.lanes == [.agents, .jobs, .reviews, .servers, .you])
        #expect(spans(events, .agents) == [[1, 15], [2, 10], [12, 14], [18, 19]], "it does not work while it waits for you")
        #expect(spans(events, .jobs) == [[3, 6]] && spans(events, .servers) == [[4, nil]], "a port found later makes it a server, once")
        #expect(spans(events, .reviews) == [[5, 20]] && spans(events, .you) == [[15, 18], [1, 1]])
        #expect(TaskTimeline([TaskEvent(.recordingBegan, at: 1)]).lanes.lanes.isEmpty)
    }

    /// A turn named later is the same stretch of work, and the Operator's own prompts are not yours.
    @Test func aTurnIsDrawnOnceAndOnlyYourPromptsAreYours() {
        let named = [event(.turnBegan, 1, "state-1"), event(.turnBegan, 2, "9", "Go") { $0.by = .prompt; $0.replaces = "state-1" }, event(.turnEnded, 5, "9"),
                     event(.turnResumed, 7, "9"), event(.turnEnded, 8, "9")]
        #expect(spans(named, .agents) == [[1, 5], [7, 8]])
        let driven = [event(.stageBegan, 1, "1", "Plan", tab: nil), prompt("1", 2, "Read the ticket"), event(.decisionAsked, 3, "d", "Merge?", tab: nil),
                      event(.decided, 5, "d", tab: nil) { $0.outcome = .approved }]
        #expect(spans(driven, .you) == [[3, 5], [5, 5]])
    }

    /// Neither a server nor an unanswered question keeps a night from being squeezed.
    @Test func quietStretchesAreSqueezed() {
        let hour = 3600.0
        let lanes = TaskTimeline([prompt("1", 0), event(.turnEnded, hour, "1"), job("w", hour, port: 3000), event(.inputAsked, hour, "q"),
                                  prompt("2", 13 * hour), event(.turnEnded, 14 * hour, "2")]).lanes
        let axis = lanes.axis(now: 14 * hour)
        #expect(axis == [.init(from: 0, to: hour, quiet: false), .init(from: hour, to: 13 * hour, quiet: true), .init(from: 13 * hour, to: 14 * hour, quiet: false)])
        func x(_ hours: Double) -> Double { TaskLanes.position(hours * hour, on: axis, width: 110, squeezed: 10) }
        #expect([x(0), x(0.5), x(1), x(7), x(13), x(14)] == [0, 25, 50, 55, 60, 110])
        let server = lanes.bars(.servers, on: axis, now: 14 * hour, width: 110, squeezed: 10, minimum: 2)
        #expect(server.map(\.x) == [50] && server.map(\.width) == [60])
    }

    /// A turn that waits for your input overnight stays open, and the night is still no work.
    @Test func aNightSpentWaitingForYouIsQuiet() {
        let hour = 3600.0
        let lanes = TaskTimeline([prompt("1", 0), event(.inputAsked, hour, "q"), event(.waitOver, 13 * hour, "q"), event(.inputAsked, 13 * hour, "r"),
                                  event(.waitOver, 13.1 * hour, "r"), event(.turnEnded, 14 * hour, "1")]).lanes
        #expect(lanes.spans.filter { $0.lane == .agents }.map(\.at) == [0, 13.1 * hour])
        #expect(lanes.axis(now: 14 * hour).map(\.quiet) == [false, true, false])
    }

    @Test func aTextThatArrivesLateNamesItsSpan() {
        let lanes = TaskTimeline([event(.turnBegan, 1, "1"), event(.inputAsked, 2, "q"), event(.inputAsked, 2, "q", "Go on?"), prompt("1", 1, "Fix it"),
                                  event(.tabOpened, 3, tab: "r") { $0.helper = true; $0.agent = .shell },
                                  event(.tabOpened, 3, tab: "r") { $0.helper = true; $0.agent = .codex }]).lanes
        #expect(lanes.spans.filter { $0.look != .yours }.map(\.text) == ["Fix it", "Asked you: Go on?", "Codex helper"])
    }

    @Test func aMessageOfTheOperatorIsNotOnYourLane() {
        let timeline = TaskTimeline([event(.stageBegan, 1, "1", "Plan", tab: nil), prompt("1", 2, "Read the ticket"), prompt("2", 5, "Run the tests too"),
                                     event(.turnBegan, 9, "3", "Rebase first") { $0.by = .prompt; $0.driven = true }])
        #expect(timeline.lanes.spans.filter { $0.lane == .you }.map(\.text) == ["Run the tests too"])
        #expect(timeline.stops[0].items.map(\.text) == ["Run the tests too", "Operator wrote: Rebase first"])
    }

    @Test func theAxisEndsWithTheLastEventUnlessSomethingGoesOn() {
        let over = TaskTimeline([prompt("1", 0), event(.turnEnded, 100, "1")]).lanes
        #expect(over.axis(now: 90_000).last?.to == 100)
        #expect(TaskTimeline([prompt("1", 0)]).lanes.axis(now: 90_000) == [.init(from: 0, to: 90_000, quiet: false)])
        #expect(TaskTimeline([TaskEvent(.recordingBegan, at: 5)]).lanes.axis(now: 9) == [.init(from: 5, to: 5, quiet: false)])
    }

    /// However many nights there are, they take half the width at most, and what touches is one bar.
    @Test func manyQuietStretchesAndCloseSpansStayReadable() {
        let events = (0..<40).flatMap { [prompt("\($0)", Double($0) * 10_000, "Step \($0)"), event(.turnEnded, Double($0) * 10_000 + 100, "\($0)")] }
        let lanes = TaskTimeline(events).lanes, axis = lanes.axis(now: 0)
        #expect(axis.filter(\.quiet).count == 39)
        #expect(abs(TaskLanes.position(.infinity, on: axis, width: 200, squeezed: 12) - 200) < 0.001)
        let bars = TaskTimeline([prompt("1", 0, "One"), event(.turnEnded, 10, "1"), prompt("2", 11, "Two"), event(.turnEnded, 1000, "2")]).lanes
        let drawn = bars.bars(.agents, on: bars.axis(now: 0), now: 0, width: 100, squeezed: 10, minimum: 2)
        #expect(drawn.map(\.texts) == [["One", "Two"]] && drawn.map(\.width) == [100])
        let end = bars.bars(.you, on: [.init(from: 0, to: 11, quiet: false)], now: 0, width: 100, squeezed: 10, minimum: 2)
        #expect(end.last?.x == 98, "a moment at the end stays inside")
    }
}
