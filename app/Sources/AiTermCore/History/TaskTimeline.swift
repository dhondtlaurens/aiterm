import Foundation

/// A task's events as the card tells them: a stop for each prompt and each moment of the task's own, oldest first, with
/// what it set going under it.
public struct TaskTimeline: Equatable, Sendable {
    public enum Mark: Equatable, Sendable {
        /// Something that happened at one moment.
        case event
        /// A turn that ended, and one that is waiting for input.
        case done, waiting
        /// Still going: a turn or a job.
        case running
        /// How a job ended; `ended` where nothing says how.
        case succeeded, failed, stopped, ended
    }

    /// One thing under a stop: a job, agents started together, a question.
    public struct Item: Equatable, Sendable, Identifiable {
        public var id: String, mark: Mark, text: String
        /// The whole of it: a command, or each of the agents on one line.
        public var help: String
        public var at: Double, endedAt: Double? = nil
        /// It is told by when it was, not by how long it took.
        public var isMoment = false
        var joins: Joins? = nil

        enum Joins: Equatable, Sendable { case agents(tab: String), helpers }
        var names: [String] = []
    }

    public struct Stop: Equatable, Sendable, Identifiable {
        public var id: String, mark: Mark, text: String
        public var at: Double, endedAt: Double? = nil
        public var items: [Item] = []
        /// Individual jobs still running, including those sharing a line.
        public fileprivate(set) var runningCount = 0
        /// A prompt's, rather than a moment of the task's own.
        public var isTurn = false
    }

    public private(set) var stops: [Stop] = []
    /// The same events side by side over time.
    public private(set) var lanes: TaskLanes
    /// When the history begins.
    public var startedAt: Double? { stops.first?.at }
    public var isEmpty: Bool { stops.isEmpty }

    /// The stop drawn with what is under it unless a click says otherwise: the latest that set something going.
    public var openStop: String? { (stops.last { $0.isTurn } ?? stops.last { !$0.items.isEmpty })?.id }

    /// How close together agents start to share a line.
    static let startedTogether: Double = 60

    public init(_ events: [TaskEvent]) {
        var builder = Builder(events)
        for event in events { builder.add(event) }
        stops = builder.finish()
        lanes = TaskLanes(events, yours: builder.yours)
    }
}

/// Builds the stops. What began each turn is settled first: a later event can name a turn, or say that it was none.
private struct Builder {
    private var stops: [TaskTimeline.Stop] = []
    private var facts: [String: (by: TurnInfo.Origin?, text: String?, driven: Bool)] = [:]
    private var aliases: [String: String] = [:]
    /// Each turn's stop, the stop each tab's work goes under, and the latest of them all, which a helper's goes under.
    private var stopOfTurn: [String: Int] = [:], stopOfTab: [String: Int] = [:], latest: Int?
    private var state: [Int: (open: Bool, waits: Set<String>, error: String?)] = [:]
    /// An agent can first reach the app after the next prompt.
    private var turnTabs: [Int: String] = [:]
    private var owners: [String: String] = [:]
    /// Where each job, question and helper tab is.
    private var places: [String: (stop: Int, item: Int)] = [:]
    /// What you did: the prompts and the decisions.
    private(set) var yours: [(at: Double, text: String)] = []
    private var agents: [String: SessionAgent] = [:], helpers = Set<String>()
    /// The stop of each tab's opening, which a later event names by the agent that started in it.
    private var openings: [String: Int] = [:]
    /// The stage under way, which the work of every tab goes under, each stage's stop, and whether its own prompt came.
    private var stage: Int?, stopOfStage: [String: Int] = [:], prompted = false
    /// The turns a reply to a worker became, which are not told twice.
    private var answers = Set<String>()

    init(_ events: [TaskEvent]) {
        var typed: [(id: String, tab: String?, at: Double)] = []
        for event in events where event.kind == .turnBegan {
            guard let id = event.id else { continue }
            let driven = event.driven == true || facts[id]?.driven == true
            facts[id] = (event.by, event.text, driven)
            if let old = event.replaces { aliases[old] = id }
            if driven, event.text?.hasPrefix(TaskHistoryRecorder.ownPrefix) != true, !typed.contains(where: { $0.id == id }) { typed.append((id, event.tab, event.at)) }
        }
        // Each is the message AiTerm typed into that tab nearest to it. Never by its words, since a long reply is typed as
        // the file it is in.
        for event in events where event.kind == .answered {
            let near = typed.filter { $0.tab == event.tab && abs($0.at - event.at) <= Self.answerReachedWithin && !answers.contains($0.id) }
            if let turn = near.min(by: { abs($0.at - event.at) < abs($1.at - event.at) }) { answers.insert(turn.id) }
        }
    }

    mutating func add(_ event: TaskEvent) {
        let tab = event.tab ?? ""
        switch event.kind {
        case .recordingBegan: moment(event, "History starts here")
        case .recordingPaused: return
        case .recordingResumed: moment(event, "AiTerm was started again")
        case .earlierDropped: moment(event, "Earlier history is no longer kept")
        case .taskOpened: moment(event, event.text ?? "Task opened")
        case .tabOpened: opened(event, tab)
        case .tabClosed: closed(event, tab)
        case .turnBegan: began(event, tab)
        case .turnEnded, .turnResumed:
            guard let turn = event.id.map(canonical), let stop = stopOfTurn[turn], !isStage(stop) else { return }
            let resumes = event.kind == .turnResumed
            state[stop]?.open = resumes
            state[stop]?.error = event.error
            stops[stop].endedAt = resumes ? nil : event.at
        case .inputAsked:
            guard let id = event.id else { return }
            let text = event.text.map { "Asked you: " + $0 } ?? "Asked for input"
            let under = current(tab, event)
            let place = place("wait:\(tab):\(id)", event, under: under, mark: .waiting, text: text)
            stops[place.stop].items[place.item].isMoment = true
            state[place.stop]?.waits.insert(id)
        case .waitOver:
            guard let id = event.id, let place = places["wait:\(tab):\(id)"] else { return }
            over(place, event.at)
            state[place.stop]?.waits.remove(id)
        case .jobStarted:
            guard let id = event.id else { return }
            if let owner = event.owner { owners["job:\(tab):\(id)"] = "job:\(tab):\(owner)" }
            let text = event.label ?? event.text ?? "Background task"
            var under = current(tab, event)
            if event.job?.isAgent == true, let start = event.startedAt, stops[under].at > start,
               let prior = stops.indices.last(where: { stops[$0].at <= start && (turnTabs[$0] == tab || isStage($0)) }) {
                under = prior
            }
            let place = place("job:\(tab):\(id)", event, under: under, mark: .running, text: text)
            stops[place.stop].items[place.item].help = event.text ?? text
            stops[place.stop].items[place.item].at = event.startedAt ?? event.at
            if event.job?.isAgent == true { stops[place.stop].items[place.item].joins = .agents(tab: tab) }
        case .jobChanged:
            guard let id = event.id, let place = places["job:\(tab):\(id)"], let state = event.state else { return }
            stops[place.stop].items[place.item].mark = Self.mark(state)
            stops[place.stop].items[place.item].endedAt = state == .running ? nil : event.at
        case .stageBegan: stageBegan(event)
        case .stageEnded: endStage(event.at)
        case .takenOver:
            endStage(event.at)
            stage = nil; stopOfTab = [:]
            moment(event, "You took over")
        case .questionAsked: ask(event, "question:\(tab)", "Worker asked: " + (event.text ?? ""))
        case .answered:
            tell(event, (event.person == true ? "Reply sent: " : "Operator answered: ") + (event.text ?? ""), .succeeded, closes: "question:\(tab)")
        case .decisionAsked: ask(event, "decision:\(event.id ?? "")", "Asked you: " + (event.text ?? ""))
        case .decided:
            let (text, mark): (String, TaskTimeline.Mark) = switch event.outcome {
            case .approved: ("You approved", .succeeded)
            case .answered: ("You answered", .succeeded)
            case .declined: ("You declined", .stopped)
            case .withdrawn, nil: ("No longer asked", .stopped)
            }
            if event.outcome != nil, event.outcome != .withdrawn { yours.append((event.at, text)) }
            tell(event, text, mark, closes: "decision:\(event.id ?? "")")
        }
    }

    private func isStage(_ stop: Int) -> Bool { stopOfStage.values.contains(stop) }

    private mutating func stageBegan(_ event: TaskEvent) {
        let id = event.id ?? ""
        if let stop = stopOfStage[id] {
            stage = stop; latest = stop; stopOfTab = [:]
            stops[stop].endedAt = nil
            state[stop] = (true, [], nil)
            return
        }
        stopOfTab = [:]
        turnStop(id: "stage-" + id, text: event.text ?? "Stage", at: event.at, tab: "")
        stopOfStage[id] = stops.count - 1
        stage = stops.count - 1
        state[stops.count - 1] = (true, [], nil)
        // One under way when recording began had its prompt before that.
        prompted = event.found == true
    }

    /// The stage is over, with whatever it still asked.
    private mutating func endStage(_ at: Double) {
        guard let stage, state[stage]?.open == true else { return }
        state[stage] = (false, [], nil)
        stops[stage].endedAt = at
        for item in stops[stage].items.indices { over((stage, item), at) }
    }

    /// Nothing waits on the question at `place` any more; what was said to it is a line of its own.
    private mutating func over(_ place: (stop: Int, item: Int), _ at: Double) {
        guard stops[place.stop].items[place.item].mark == .waiting else { return }
        stops[place.stop].items[place.item].mark = .ended
        stops[place.stop].items[place.item].endedAt = at
    }

    /// A question to the Operator or to you: the stop waits until `key` is closed.
    private mutating func ask(_ event: TaskEvent, _ key: String, _ text: String) {
        let under = current(event.tab ?? "", event)
        let place = place(key + ":\(event.at)", event, under: under, mark: .waiting, text: text)
        stops[place.stop].items[place.item].isMoment = true
        state[place.stop, default: (false, [], nil)].waits.insert(key)
    }

    private mutating func tell(_ event: TaskEvent, _ text: String, _ mark: TaskTimeline.Mark, closes key: String) {
        let under = current(event.tab ?? "", event)
        let place = place("told:\(stops[under].items.count):\(event.at)", event, under: under, mark: mark, text: text)
        stops[place.stop].items[place.item].isMoment = true
        close(key, event.at)
    }

    private mutating func close(_ key: String, _ at: Double) {
        for stop in state.keys { state[stop]?.waits.remove(key) }
        for place in places.filter({ $0.key.hasPrefix(key + ":") }).values { over(place, at) }
    }

    private static let answerReachedWithin: Double = 120

    private static func mark(_ state: JobRun.State) -> TaskTimeline.Mark {
        switch state {
        case .running: .running
        case .idle, .done: .succeeded
        case .failed: .failed
        case .stopped: .stopped
        case .ended: .ended
        }
    }

    func finish() -> [TaskTimeline.Stop] {
        var stops = stops
        for (index, state) in state {
            stops[index].mark = !state.waits.isEmpty ? .waiting : state.open ? .running : state.error != nil ? .failed : .done
        }
        // A shell's owner can arrive after the shell, even in a later reading. Move
        // the final items once, before grouping, without changing the current turn.
        if !owners.isEmpty {
            let missing = stops.firstIndex { $0.id.hasPrefix("before-") }
            var unplaced: [TaskTimeline.Item] = []
            let original = stops
            for index in stops.indices { stops[index].items.removeAll() }
            for (index, stop) in original.enumerated() {
                for item in stop.items {
                    guard let owner = owners[item.id] else {
                        stops[index].items.append(item)
                        continue
                    }
                    if let origin = places[owner] {
                        stops[origin.stop].items.append(item)
                    } else if let missing {
                        stops[missing].items.append(item)
                    } else {
                        unplaced.append(item)
                    }
                }
            }
            if let first = unplaced.first {
                // Keep recording and trim markers first, even when they share the first turn's time.
                let index = stops.firstIndex(where: \.isTurn) ?? stops.endIndex
                stops.insert(.init(id: "before-owners", mark: .event, text: "Already running",
                                   at: stops.first?.at ?? first.at, items: unplaced, isTurn: true), at: index)
            }
        }
        for index in stops.indices {
            stops[index].runningCount = stops[index].items.count { $0.mark == .running }
            stops[index].items = Self.joined(stops[index].items)
        }
        return stops.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    /// Agents started together, and helpers opened together, share one line.
    private static func joined(_ items: [TaskTimeline.Item]) -> [TaskTimeline.Item] {
        var lines: [[TaskTimeline.Item]] = []
        for item in items.enumerated().sorted(by: { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }).map(\.element) {
            let with = lines.lastIndex { line in
                item.joins != nil && line[0].joins == item.joins && item.at - line[line.count - 1].at < TaskTimeline.startedTogether
            }
            if let with { lines[with].append(item) } else { lines.append([item]) }
        }
        return lines.map { line in
            guard line.count > 1 else { return line[0] }
            var one = line[0]
            let marks = line.map(\.mark), names = line.flatMap { $0.names.isEmpty ? [$0.text] : $0.names }
            one.mark = [.running, .failed, .stopped, .ended].first(where: marks.contains) ?? .succeeded
            one.endedAt = line.allSatisfy { $0.endedAt != nil } ? line.compactMap(\.endedAt).max() : nil
            one.text = one.joins == .helpers ? helperText(names) : "\(line.count) agents · " + names.joined(separator: ", ")
            one.help = names.joined(separator: "\n")
            return one
        }
    }

    private static func helperText(_ names: [String]) -> String {
        names.count == 1 ? names[0] + " helper" : names.sentenceList + " helpers"
    }

    private func canonical(_ turn: String) -> String { aliases[turn].map(canonical) ?? turn }

    @discardableResult private mutating func moment(_ event: TaskEvent, _ text: String) -> Int {
        stops.append(.init(id: "\(event.kind.rawValue)-\(stops.count)", mark: .event, text: text, at: event.at))
        return stops.count - 1
    }

    private mutating func opened(_ event: TaskEvent, _ tab: String) {
        agents[tab] = event.agent
        guard event.helper != true else {
            helpers.insert(tab)
            let name = event.agent?.agentKind?.displayName ?? "Terminal"
            let under = places["helper:\(tab)"]?.stop ?? latest ?? current(tab, event)
            let place = place("helper:\(tab)", event, under: under, mark: .running, text: Self.helperText([name]))
            stops[place.stop].items[place.item].joins = .helpers
            stops[place.stop].items[place.item].names = [name]
            return
        }
        // One that was there when recording began opened before this history does.
        guard event.found != true else { return }
        let text = name(tab) + " tab opened"
        if let stop = openings[tab] { stops[stop].text = text } else { openings[tab] = moment(event, text) }
    }

    private mutating func closed(_ event: TaskEvent, _ tab: String) {
        if helpers.remove(tab) != nil {
            guard let place = places["helper:\(tab)"] else { return }
            stops[place.stop].items[place.item].mark = .ended
            stops[place.stop].items[place.item].endedAt = event.at
        } else {
            moment(event, name(tab) + " tab closed")
        }
        stopOfTab[tab] = nil; openings[tab] = nil
    }

    private func name(_ tab: String) -> String { agents[tab]?.agentKind?.displayName ?? "Terminal" }

    private mutating func began(_ event: TaskEvent, _ tab: String) {
        guard let id = event.id.map(canonical) else { return }
        guard stopOfTurn[id] == nil else { return }
        if event.agent != nil { agents[tab] = event.agent }
        let fact = facts[id] ?? (event.by, event.text, event.driven == true)
        close("question:\(tab)", event.at)
        if let stage, state[stage]?.open == true {
            // A stage is the stop; only a prompt that is neither its own nor a reply is said under it.
            stopOfTurn[id] = stage
            guard fact.by == .prompt else { return }
            defer { prompted = true }
            guard prompted, !answers.contains(id), let said = fact.text else { return }
            let text = said.hasPrefix(TaskHistoryRecorder.ownPrefix) ? String(said.dropFirst(TaskHistoryRecorder.ownPrefix.count)) : said
            if !fact.driven { yours.append((event.at, text)) }
            let place = place("prompt:\(id)", event, under: stage, mark: .event, text: fact.driven ? "Operator wrote: " + text : text)
            stops[place.stop].items[place.item].isMoment = true
            return
        }
        if fact.by == .continued, let stop = stopOfTab[tab] {
            // The harness went on by itself: the same stop, open again.
            stopOfTurn[id] = stop
            state[stop]?.open = true; state[stop]?.error = nil
            stops[stop].endedAt = nil
            return
        }
        let text = fact.by == .continued ? "Work went on" : fact.text ?? "New turn"
        if fact.by == .prompt, !fact.driven { yours.append((event.at, text)) }
        turnStop(id: "turn-" + id, text: text, at: event.at, tab: tab)
        stopOfTurn[id] = stops.count - 1
        state[stops.count - 1] = (true, [], nil)
    }

    private mutating func turnStop(id: String, text: String, at: Double, tab: String) {
        stops.append(.init(id: id, mark: .event, text: text, at: at, isTurn: true))
        stopOfTab[tab] = stops.count - 1
        turnTabs[stops.count - 1] = tab
        latest = stops.count - 1
    }

    /// The stop `tab`'s work goes under, made for work that was under way before any turn of it was seen.
    private mutating func current(_ tab: String, _ event: TaskEvent) -> Int {
        if let stage, state[stage]?.open == true || stopOfTab[tab] == nil { return stage }
        if let stop = stopOfTab[tab] { return stop }
        turnStop(id: "before-\(tab)-\(stops.count)", text: "Already running", at: event.at, tab: tab)
        return stops.count - 1
    }

    /// The line `key` has, made under `stop` the first time; a later event gives it its text again.
    private mutating func place(_ key: String, _ event: TaskEvent, under stop: Int, mark: TaskTimeline.Mark,
                                text: String) -> (stop: Int, item: Int) {
        if let place = places[key] {
            stops[place.stop].items[place.item].text = text
            stops[place.stop].items[place.item].help = text
            return place
        }
        stops[stop].items.append(.init(id: key, mark: mark, text: text, help: text, at: event.at))
        places[key] = (stop, stops[stop].items.count - 1)
        return (stop, stops[stop].items.count - 1)
    }
}
