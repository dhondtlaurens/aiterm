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
        let all = events + [job("m", 21, .monitor), job("other", 22, .task)]
        #expect(TaskTimeline(all).lanes.lanes.map(\.label) ==
                ["Your input", "Waiting for you", "Agents", "Helper tabs", "Commands", "Monitors", "Other tools", "Servers"])
        #expect(spans(events, .agents) == [[1, 15], [2, 10], [12, 14], [18, 19]], "it does not work while it waits for you")
        #expect(spans(events, .commands) == [[3, 6]] && spans(events, .servers) == [[4, nil]], "a port found later makes it a server, once")
        #expect(spans(events, .helpers) == [[5, 20]] && spans(events, .waiting) == [[15, 18]] && spans(events, .input) == [[1, 1]])
        #expect(TaskTimeline([TaskEvent(.recordingBegan, at: 1)]).lanes.lanes.isEmpty)
    }

    @Test func aWholeNightWithOnlyAServerOrAWaitUsesTheFullAxis() {
        for events in [[job("server", 0, port: 3000)], [event(.inputAsked, 0, "q")],
                       [event(.inputAsked, 0, "q"), event(.waitOver, 3600, "q"), event(.inputAsked, 3600, "r")]] {
            let lanes = TaskTimeline(events).lanes
            for now in [1800.0, 1801, 7200] where now >= events.last!.at {
                let axis = lanes.axis(now: now)
                let projection = TaskLanes.Projection(axis, width: 200, squeezed: 12)
                #expect(axis == [.init(from: 0, to: now, quiet: false)])
                #expect(projection.position(now) == 200)
                let bars = lanes.bars(lanes.lanes[0], on: projection, now: now, minimum: 2)
                #expect(bars.last?.width == 200)
            }
        }
    }

    @Test func openingATabOrReceivingQuestionTextDoesNotCountAsWork() throws {
        let startup = [event(.taskOpened, 0), event(.tabOpened, 2)]
        let question = [event(.recordingBegan, 0), event(.inputAsked, 0, "q"), event(.inputAsked, 2, "q", "Allow?")]
        for events in [startup + [job("server", 5, port: 3000)], startup + [event(.inputAsked, 5, "q")], question] {
            let lanes = TaskTimeline(events).lanes
            let axis = lanes.axis(now: 7200)
            #expect(axis == [.init(from: 0, to: 7200, quiet: false)])
            let projection = TaskLanes.Projection(axis, width: 200, squeezed: 12)
            let lane = try #require(lanes.lanes.first)
            let bar = try #require(lanes.bars(lane, on: projection, now: 7200, minimum: 2).first)
            #expect(bar.width > 199)
        }
        let resumed = TaskTimeline(question + [event(.waitOver, 7200, "q"), job("build", 7200)]).lanes
        #expect(resumed.axis(now: 7260).filter(\.quiet) == [.init(from: 2, to: 7200, quiet: true)])
    }

    @Test func onlyGapsLongerThanHalfAnHourAreShortened() {
        let lanes = TaskTimeline([prompt("1", 0), event(.inputAsked, 60, "q")]).lanes
        #expect(lanes.axis(now: 1860).allSatisfy { !$0.quiet })
        #expect(lanes.axis(now: 1861).filter(\.quiet) == [.init(from: 60, to: 1861, quiet: true)])
    }

    @Test func shorteningNeverMakesASmallGapWiderThanItsShareOfTheChart() throws {
        let work = 10 * 3600.0, end = work + 31 * 60, width = 170.0
        let lanes = TaskTimeline([prompt("1", 0), event(.inputAsked, work, "q")]).lanes
        let axis = lanes.axis(now: end)
        let projection = TaskLanes.Projection(axis, width: width, squeezed: 12)
        let gap = try #require(axis.filter(\.quiet).first)
        let drawn = projection.position(gap.to) - projection.position(gap.from)
        #expect(drawn > 0 && drawn < width * (end - work) / end)
        #expect(abs(projection.position(end) - width) < 0.001)
        let bar = try #require(lanes.bars(.waiting, on: projection, now: end, minimum: 2).first)
        #expect(bar.x == projection.position(work) && abs(bar.x + bar.width - width) < 0.001)
    }

    @Test func joinedBarsCountIntervalsEvenWhenNamesRepeat() {
        let lanes = TaskTimeline([job("a", 0), job("a", 0), job("b", 1), change("a", 2, .done), change("b", 3, .done)]
            .map { event in var copy = event; copy.label = "Build"; return copy }).lanes
        let bars = lanes.bars(.commands, on: .init(lanes.axis(now: 4), width: 200, squeezed: 12), now: 4, minimum: 2)
        #expect(bars.count == 1)
        #expect(bars.first?.spans.map(\.text) == ["Build", "Build"])
        #expect(bars.first?.spans.map(\.at) == [0, 1])
        #expect(bars.first?.spans.map(\.endedAt) == [2, 3])
    }

    /// A turn named later is the same stretch of work, and the Operator's own prompts are not yours.
    @Test func aTurnIsDrawnOnceAndOnlyYourPromptsAreYours() {
        let named = [event(.turnBegan, 1, "state-1"), event(.turnBegan, 2, "9", "Go") { $0.by = .prompt; $0.replaces = "state-1" }, event(.turnEnded, 5, "9"),
                     event(.turnResumed, 7, "9"), event(.turnEnded, 8, "9")]
        #expect(spans(named, .agents) == [[1, 5], [7, 8]])
        let driven = [event(.stageBegan, 1, "1", "Plan", tab: nil), prompt("1", 2, "Read the ticket"), event(.decisionAsked, 3, "d", "Merge?", tab: nil),
                      event(.decided, 5, "d", tab: nil) { $0.outcome = .approved }]
        #expect(spans(driven, .waiting) == [[3, 5]] && spans(driven, .input) == [[5, 5]])
        let withdrawn = [event(.decisionAsked, 3, "d", "Merge?", tab: nil),
                         event(.decided, 5, "d", tab: nil) { $0.outcome = .withdrawn }]
        #expect(spans(withdrawn, .waiting) == [[3, 5]] && spans(withdrawn, .input).isEmpty)
    }

    /// Neither a server nor an unanswered question keeps a night from being squeezed.
    @Test func quietStretchesAreSqueezed() {
        let hour = 3600.0
        let lanes = TaskTimeline([prompt("1", 0), event(.turnEnded, hour, "1"), job("w", hour, port: 3000), event(.inputAsked, hour, "q"),
                                  prompt("2", 13 * hour), event(.turnEnded, 14 * hour, "2")]).lanes
        let axis = lanes.axis(now: 14 * hour)
        #expect(axis == [.init(from: 0, to: hour, quiet: false), .init(from: hour, to: 13 * hour, quiet: true), .init(from: 13 * hour, to: 14 * hour, quiet: false)])
        let projection = TaskLanes.Projection(axis, width: 110, squeezed: 10)
        func x(_ hours: Double) -> Double { projection.position(hours * hour) }
        #expect([x(0), x(0.5), x(1), x(7), x(13), x(14)] == [0, 25, 50, 55, 60, 110])
        let server = lanes.bars(.servers, on: projection, now: 14 * hour, minimum: 2)
        #expect(server.map(\.x) == [50] && server.map(\.width) == [60])
    }

    /// Scrubbing reads the scale backwards: a point in a worked stretch is a moment, one in a squeezed band the night.
    @Test func aPointOnThePlotReadsBackItsMoment() {
        let hour = 3600.0
        let axis: [TaskLanes.Stretch] = [.init(from: 0, to: hour, quiet: false), .init(from: hour, to: 13 * hour, quiet: true),
                                         .init(from: 13 * hour, to: 14 * hour, quiet: false)]
        let projection = TaskLanes.Projection(axis, width: 110, squeezed: 10)
        for at in [0, 0.25 * hour, hour, 13 * hour, 13.5 * hour, 14 * hour] {
            #expect(projection.reading(at: projection.position(at)) == .time(at))
        }
        #expect(projection.reading(at: 55) == .quiet(axis[1]) && projection.reading(at: 59.9) == .quiet(axis[1]))
        #expect(projection.reading(at: -5) == .time(0) && projection.reading(at: 500) == .time(14 * hour))
        // A night that trails to now, an evening that leads from a moment, and an axis that is one instant.
        let trailing: [TaskLanes.Stretch] = [.init(from: 0, to: hour, quiet: false), .init(from: hour, to: 3 * hour, quiet: true),
                                             .init(from: 3 * hour, to: 3 * hour, quiet: false)]
        let end = TaskLanes.Projection(trailing, width: 100, squeezed: 12)
        #expect(end.reading(at: 100) == .time(3 * hour) && end.reading(at: 95) == .quiet(trailing[1]))
        let leading: [TaskLanes.Stretch] = [.init(from: 0, to: 0, quiet: false), .init(from: 0, to: 2 * hour, quiet: true),
                                            .init(from: 2 * hour, to: 3 * hour, quiet: false)]
        #expect(TaskLanes.Projection(leading, width: 100, squeezed: 12).reading(at: 0) == .time(0))
        let instant = TaskLanes.Projection([.init(from: 5, to: 5, quiet: false)], width: 100, squeezed: 12)
        #expect([0.0, 50, 100].map { instant.reading(at: $0) } == [.time(5), .time(5), .time(5)])
        #expect(TaskLanes.Projection([], width: 100, squeezed: 12).reading(at: 50) == nil)
        // An entirely quiet interval is drawn to scale, one worked stretch across the plot.
        let linear = TaskLanes.Projection([.init(from: 0, to: 10 * hour, quiet: false)], width: 100, squeezed: 12)
        #expect([0.0, 25, 100].map { linear.reading(at: $0) } == [.time(0), .time(2.5 * hour), .time(10 * hour)])
        // Spans that sum past the width by a rounding error still leave its end to the end, not the night before it.
        let rounded: [TaskLanes.Stretch] = [.init(from: 0, to: 1, quiet: false), .init(from: 1, to: 3601, quiet: true),
                                            .init(from: 3601, to: 3602, quiet: false), .init(from: 3602, to: 7202, quiet: true),
                                            .init(from: 7202, to: 7203, quiet: false), .init(from: 7203, to: 10803, quiet: true),
                                            .init(from: 10803, to: 10803, quiet: false)]
        let overshoot = TaskLanes.Projection(rounded, width: 101, squeezed: 10)
        #expect(overshoot.reading(at: 101) == .time(10803) && overshoot.reading(at: 500) == .time(10803))
        #expect(overshoot.reading(at: 100) == .quiet(rounded[5]))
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
        #expect(lanes.spans.filter { $0.lane != .input }.map(\.text) == ["Fix it", "Asked you: Go on?", "Codex helper"])
    }

    @Test func aMessageOfTheOperatorIsNotOnYourLane() {
        let timeline = TaskTimeline([event(.stageBegan, 1, "1", "Plan", tab: nil), prompt("1", 2, "Read the ticket"), prompt("2", 5, "Run the tests too"),
                                     event(.turnBegan, 9, "3", "Rebase first") { $0.by = .prompt; $0.driven = true }])
        #expect(timeline.lanes.spans.filter { $0.lane == .input }.map(\.text) == ["Run the tests too"])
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
        #expect(abs(TaskLanes.Projection(axis, width: 200, squeezed: 12).position(.infinity) - 200) < 0.001)
        let bars = TaskTimeline([prompt("1", 0, "One"), event(.turnEnded, 10, "1"), prompt("2", 11, "Two"), event(.turnEnded, 1000, "2")]).lanes
        let drawn = bars.bars(.agents, on: .init(bars.axis(now: 0), width: 100, squeezed: 10), now: 0, minimum: 2)
        #expect(drawn.first?.spans.map(\.text) == ["One", "Two"] && drawn.map(\.width) == [100])
        let end = bars.bars(.input, on: .init([.init(from: 0, to: 11, quiet: false)], width: 100, squeezed: 10), now: 0, minimum: 2)
        #expect(end.last?.x == 98, "a moment at the end stays inside")
    }
}
