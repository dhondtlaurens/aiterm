import Foundation

/// A task's events side by side over time: what ran, in a lane per kind of work, and where it waited on you.
public struct TaskLanes: Equatable, Sendable {
    public enum Lane: CaseIterable, Sendable {
        case input, waiting, agents, helpers, commands, monitors, other, servers

        public var label: String {
            switch self {
            case .input: "Your input"
            case .waiting: "Waiting for you"
            case .agents: "Agents"
            case .helpers: "Helper tabs"
            case .commands: "Commands"
            case .monitors: "Monitors"
            case .other: "Other tools"
            case .servers: "Servers"
            }
        }

        fileprivate static func work(_ event: TaskEvent, previous: Lane?) -> Lane {
            if event.job?.isAgent == true { return .agents }
            if event.port != nil || previous == .servers { return .servers }
            switch event.job {
            case .shell: return .commands
            case .monitor: return .monitors
            case nil: return previous ?? .other
            default: return .other
            }
        }
    }

    public struct Span: Equatable, Sendable {
        public var lane: Lane, at: Double
        /// Nil while it goes on; its start for something you did.
        public var endedAt: Double?
        public var text: String
    }

    /// A stretch of the axis; `quiet` is one in which nothing worked and nothing happened, drawn at a reduced width.
    public struct Stretch: Equatable, Sendable {
        public var from: Double, to: Double, quiet: Bool
    }

    /// How long nothing must have worked for the axis to squeeze it.
    public static let quietAfter: Double = 1800

    public private(set) var spans: [Span] = []
    /// When things happened that took no time.
    private var moments: [Double] = []
    public var lanes: [Lane] { Lane.allCases.filter { lane in spans.contains { $0.lane == lane } } }

    /// `yours`: the prompts and the decisions of yours, which the stops tell apart from an agent's.
    init(_ events: [TaskEvent], yours: [(at: Double, text: String)]) {
        var open: [String: Int] = [:], aliases: [String: String] = [:], spans: [Span] = []
        func turn(_ id: String?) -> String { var id = id ?? ""; while let next = aliases[id] { id = next }; return "turn:" + id }
        // An event that only amends an earlier one has its time, and began nothing.
        var begun = Set<String>()
        func begin(_ key: String, _ lane: Lane, _ event: TaskEvent, _ text: String) {
            let at = event.startedAt ?? event.at
            guard open[key] == nil, begun.insert("\(key)@\(at)").inserted else { return }
            open[key] = spans.count
            spans.append(Span(lane: lane, at: at, text: text))
        }
        func end(_ key: String, _ at: Double) {
            guard let index = open.removeValue(forKey: key) else { return }
            spans[index].endedAt = max(at, spans[index].at)
        }
        // What a later event says of an earlier one holds from its start.
        var jobs: [String: (lane: Lane, text: String)] = [:], turns: [String: String] = [:], waits: [String: String] = [:], helpers: [String: String] = [:]
        for event in events where [.jobStarted, .turnBegan, .inputAsked, .tabOpened].contains(event.kind) {
            let key = "job:\(event.tab ?? ""):\(event.id ?? "")"
            switch event.kind {
            case .turnBegan:
                if let text = event.text { turns[event.id ?? ""] = text; if let old = event.replaces { turns[old] = text } }
                continue
            case .inputAsked: if let text = event.text { waits[key] = text }; continue
            case .tabOpened: helpers[event.tab ?? ""] = event.agent?.agentKind?.displayName; continue
            default: break
            }
            let lane: Lane = Lane.work(event, previous: jobs[key]?.lane)
            jobs[key] = (lane, event.label ?? event.text ?? "Background task")
        }
        func words(_ turn: String?) -> String { turns[turn ?? ""] ?? "Work went on" }
        // The turn that waits for your input in each tab: it does not work until you have answered.
        var turnOf: [String: String] = [:], held: [String: String] = [:]
        // A job can have begun, and changed, before the history does.
        let start = events.first?.at ?? 0
        for event in events {
            let job = "job:\(event.tab ?? ""):\(event.id ?? "")", tab = "tab:\(event.tab ?? "")"
            moments.append(max(event.at, start))
            switch event.kind {
            case .turnBegan:
                if let old = event.replaces, old != event.id {
                    if let index = open.removeValue(forKey: turn(old)) {
                        open["turn:" + (event.id ?? "")] = index
                    }
                    aliases[old] = event.id
                }
                turnOf[tab] = turn(event.id)
                if held[tab] != turn(event.id) { held[tab] = nil; begin(turn(event.id), .agents, event, words(event.id)) }
            case .turnResumed:
                turnOf[tab] = turn(event.id)
                begin(turn(event.id), .agents, event, words(event.id))
            case .turnEnded:
                if held[tab] == turn(event.id) { held[tab] = nil }
                end(turn(event.id), event.at)
            case .jobStarted:
                guard let known = jobs[job] else { break }
                begin(job, known.lane, event, known.text)
            case .jobChanged:
                guard let known = jobs[job] else { break }
                if event.state == .running { begin(job, known.lane, event, known.text) } else { end(job, event.at) }
            case .tabOpened where event.helper == true:
                begin(tab, .helpers, event, (helpers[event.tab ?? ""] ?? "Terminal") + " helper")
            case .tabClosed: end(tab, event.at)
            case .inputAsked:
                begin("wait:" + job, .waiting, event, waits[job].map { "Asked you: " + $0 } ?? "Asked for input")
                if let turn = turnOf[tab], open[turn] != nil { end(turn, event.at); held[tab] = turn }
            case .waitOver:
                end("wait:" + job, event.at)
                if let turn = held.removeValue(forKey: tab) { begin(turn, .agents, event, words(String(turn.dropFirst("turn:".count)))) }
            case .decisionAsked: begin("decision:" + job, .waiting, event, "Asked you: " + (event.text ?? ""))
            case .decided: end("decision:" + job, event.at)
            case .takenOver:
                for key in open.keys where key.hasPrefix("decision:") { end(key, event.at) }
            default: break
            }
        }
        // Between two questions asked at once nothing worked.
        spans.removeAll { $0.lane == .agents && $0.endedAt == $0.at && events.contains(.waitOver, at: $0.at) }
        spans.removeAll { $0.at < start && ($0.endedAt ?? .infinity) <= start }
        for index in spans.indices { spans[index].at = max(spans[index].at, start) }
        self.spans = spans + yours.map { Span(lane: .input, at: $0.at, endedAt: $0.at, text: $0.text) }
    }

    /// The time from the first event to the last, or to `now` while anything goes on. A server and a wait can stand for
    /// days, so they alone do not fill a stretch.
    public func axis(now: Double) -> [Stretch] {
        guard let first = (moments + spans.map(\.at)).min() else { return [] }
        let last = spans.contains { $0.endedAt == nil } ? now : (moments + spans.compactMap(\.endedAt)).max() ?? now
        let work = spans.filter { $0.lane != .servers && $0.lane != .waiting }.map { ($0.at, $0.endedAt ?? now) }
        let busy = work + moments.map { ($0, $0) } + [(last, last)]
        var stretches: [Stretch] = [], from = first, reached = first
        for (start, end) in busy.sorted(by: { $0.0 < $1.0 }) {
            if start - reached > Self.quietAfter {
                stretches += [Stretch(from: from, to: reached, quiet: false), Stretch(from: reached, to: start, quiet: true)]
                from = start
            }
            reached = max(reached, end)
        }
        stretches.append(Stretch(from: from, to: max(reached, from), quiet: false))
        // Nearby moments like opening a tab and receiving a question can form a stretch
        // even when there was no work to give the saved width to.
        if !work.contains(where: { $0.1 > $0.0 }) {
            return [Stretch(from: first, to: reached, quiet: false)]
        }
        return stretches
    }

    /// One horizontal scale shared by the bars and the gap targets. A fixed allowance alone
    /// could make a short gap wider than it was on a long timeline. Give each gap at most
    /// half its linear width, so all of them together still use at most half the plot.
    public struct Projection: Sendable {
        let width: Double
        private let axis: [Stretch]
        private let edges: [Double]

        public init(_ axis: [Stretch], width: Double, squeezed: Double) {
            self.axis = axis
            self.width = width
            let total = axis.reduce(0.0) { $0 + ($1.to - $1.from) }
            func gap(_ stretch: Stretch) -> Double {
                total > 0 ? min(squeezed, width * (stretch.to - stretch.from) / total / 2) : 0
            }
            let worked = axis.filter { !$0.quiet }.reduce(0.0) { $0 + ($1.to - $1.from) }
            let room = width - axis.filter(\.quiet).reduce(0.0) { $0 + gap($1) }
            var edges = [0.0]
            for stretch in axis {
                let length = stretch.to - stretch.from
                let span = stretch.quiet ? gap(stretch) : worked == 0 ? 0 : room * length / worked
                edges.append(edges[edges.count - 1] + span)
            }
            self.edges = edges
        }

        public func position(_ at: Double) -> Double {
            var low = 0, high = axis.count
            while low < high {
                let mid = (low + high) / 2
                if axis[mid].to < at { low = mid + 1 } else { high = mid }
            }
            guard low < axis.count else { return edges[low] }
            let stretch = axis[low], duration = stretch.to - stretch.from
            guard duration > 0 else { return edges[low] }
            let fraction = max(0, (at - stretch.from) / duration)
            return edges[low] + (edges[low + 1] - edges[low]) * fraction
        }

        /// What a point on the plot stands for, read back through `position`.
        public enum Reading: Equatable, Sendable {
            case time(Double)
            /// Somewhere in a squeezed stretch, which has no one time.
            case quiet(Stretch)
        }

        /// The moment under `x`, clamped to the axis; nil without one. A point where a worked stretch meets a quiet one
        /// is the worked stretch's, so the moments on either side of a night stay reachable.
        public func reading(at x: Double) -> Reading? {
            guard let last = axis.last else { return nil }
            let x = min(max(x, 0), width)
            for (index, stretch) in axis.enumerated() {
                // Summed spans can pass the width by a rounding error; the end stays reachable.
                let start = min(edges[index], width), end = min(edges[index + 1], width)
                if stretch.quiet {
                    if x < end { return .quiet(stretch) }
                } else if x <= end {
                    guard end > start else { return .time(stretch.from) }
                    return .time(stretch.from + (stretch.to - stretch.from) * (x - start) / (end - start))
                }
            }
            return .time(last.to)
        }
    }

    /// What one lane draws on that axis: spans that touch are one bar, at least `minimum` wide.
    public struct Bar: Equatable, Sendable {
        public var x: Double, width: Double
        /// In start order, including separate runs with the same name. Display pixels lose this information.
        public var spans: [Span]
    }

    public func bars(_ lane: Lane, on projection: Projection, now: Double, minimum: Double) -> [Bar] {
        let width = projection.width
        var bars: [Bar] = []
        for span in spans.filter({ $0.lane == lane }).sorted(by: { $0.at < $1.at }) {
            let start = projection.position(span.at)
            let end = projection.position(span.endedAt ?? now)
            let wide = min(width, max(minimum, end - start)), x = min(start, width - wide)
            if let i = bars.indices.last, x <= bars[i].x + bars[i].width {
                bars[i].width = max(bars[i].width, x + wide - bars[i].x)
                bars[i].spans.append(span)
            } else {
                bars.append(Bar(x: x, width: wide, spans: [span]))
            }
        }
        return bars
    }
}

private extension [TaskEvent] {
    func contains(_ kind: TaskEvent.Kind, at: Double) -> Bool { contains { $0.kind == kind && $0.at == at } }
}
