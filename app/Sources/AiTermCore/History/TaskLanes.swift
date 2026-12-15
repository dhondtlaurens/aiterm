import Foundation

/// A task's events side by side over time: what ran, in a lane per kind of work, and where it waited on you.
public struct TaskLanes: Equatable, Sendable {
    public enum Lane: CaseIterable, Sendable {
        case agents, jobs, reviews, servers, you
        public var label: String {
            switch self {
            case .agents: "Agents"
            case .jobs: "Jobs"
            case .reviews: "Reviews"
            case .servers: "Servers"
            case .you: "You"
            }
        }
    }
    public struct Span: Equatable, Sendable {
        public enum Look: Equatable, Sendable { case work, waiting, yours }
        public var lane: Lane, at: Double
        /// Nil while it goes on; its start for something you did.
        public var endedAt: Double?
        public var look: Look = .work, text: String
    }
    /// A stretch of the axis; `quiet` is one in which nothing worked and nothing happened, drawn at a fixed width.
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
        func begin(_ key: String, _ lane: Lane, _ event: TaskEvent, look: Span.Look = .work, _ text: String) {
            let at = event.startedAt ?? event.at
            guard open[key] == nil, begun.insert("\(key)@\(at)").inserted else { return }
            open[key] = spans.count
            spans.append(Span(lane: lane, at: at, look: look, text: text))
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
            let lane: Lane = event.job?.isAgent == true ? .agents : event.port != nil || jobs[key]?.lane == .servers ? .servers : .jobs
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
                begin(tab, .reviews, event, (helpers[event.tab ?? ""] ?? "Terminal") + " helper")
            case .tabClosed: end(tab, event.at)
            case .inputAsked:
                begin("wait:" + job, .you, event, look: .waiting, waits[job].map { "Asked you: " + $0 } ?? "Asked for input")
                if let turn = turnOf[tab], open[turn] != nil { end(turn, event.at); held[tab] = turn }
            case .waitOver:
                end("wait:" + job, event.at)
                if let turn = held.removeValue(forKey: tab) { begin(turn, .agents, event, words(String(turn.dropFirst("turn:".count)))) }
            case .decisionAsked: begin("decision:" + job, .you, event, look: .waiting, "Asked you: " + (event.text ?? ""))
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
        self.spans = spans + yours.map { Span(lane: .you, at: $0.at, endedAt: $0.at, look: .yours, text: $0.text) }
    }

    /// The time from the first event to the last, or to `now` while anything goes on. A server and a wait can stand for
    /// days, so they alone do not fill a stretch.
    public func axis(now: Double) -> [Stretch] {
        guard let first = (moments + spans.map(\.at)).min() else { return [] }
        let last = spans.contains { $0.endedAt == nil } ? now : (moments + spans.compactMap(\.endedAt)).max() ?? now
        let busy = spans.filter { $0.lane != .servers && $0.look != .waiting }.map { ($0.at, $0.endedAt ?? now) }
            + moments.map { ($0, $0) } + [(last, last)]
        var stretches: [Stretch] = [], from = first, reached = first
        for (start, end) in busy.sorted(by: { $0.0 < $1.0 }) {
            if start - reached > Self.quietAfter {
                stretches += [Stretch(from: from, to: reached, quiet: false), Stretch(from: reached, to: start, quiet: true)]
                from = start
            }
            reached = max(reached, end)
        }
        return stretches + [Stretch(from: from, to: max(reached, from), quiet: false)]
    }

    /// Where `at` is on an axis `width` wide whose quiet stretches take `squeezed` each, and half of it at most.
    public static func position(_ at: Double, on axis: [Stretch], width: Double, squeezed: Double) -> Double {
        let quiet = axis.filter(\.quiet).count, worked = axis.filter { !$0.quiet }.reduce(0) { $0 + $1.to - $1.from }
        let gap = quiet == 0 ? 0 : min(squeezed, width / 2 / Double(quiet)), room = width - gap * Double(quiet)
        var x = 0.0
        for stretch in axis {
            let length = stretch.to - stretch.from
            let wide = stretch.quiet ? gap : worked == 0 ? 0 : room * length / worked
            guard at > stretch.to else { return x + (length == 0 ? 0 : wide * min(1, max(0, (at - stretch.from) / length))) }
            x += wide
        }
        return x
    }

    /// What one lane draws on that axis: spans that touch are one bar, at least `minimum` wide.
    public struct Bar: Equatable, Sendable {
        public var x: Double, width: Double, look: Span.Look, texts: [String]
    }
    public func bars(_ lane: Lane, on axis: [Stretch], now: Double, width: Double, squeezed: Double, minimum: Double) -> [Bar] {
        var bars: [Bar] = []
        for look in [Span.Look.work, .waiting, .yours] {
            var row: [Bar] = []
            for span in spans.filter({ $0.lane == lane && $0.look == look }).sorted(by: { $0.at < $1.at }) {
                let start = Self.position(span.at, on: axis, width: width, squeezed: squeezed)
                let end = Self.position(span.endedAt ?? now, on: axis, width: width, squeezed: squeezed)
                let wide = max(minimum, end - start), x = min(start, width - wide)
                if let last = row.last, x <= last.x + last.width {
                    row[row.count - 1].width = max(last.width, x + wide - last.x)
                    if !last.texts.contains(span.text) { row[row.count - 1].texts.append(span.text) }
                } else { row.append(Bar(x: x, width: wide, look: look, texts: [span.text])) }
            }
            bars += row
        }
        return bars
    }
}

private extension [TaskEvent] {
    func contains(_ kind: TaskEvent.Kind, at: Double) -> Bool { contains { $0.kind == kind && $0.at == at } }
}
