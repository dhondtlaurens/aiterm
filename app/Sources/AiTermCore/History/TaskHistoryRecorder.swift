import Foundation

/// What a task's tabs show at one moment, compared with what its history already says: the events that happened in
/// between. Pure: all it knows is the events, so a relaunch carries on from the file, and the same reading twice adds
/// nothing. The caller compares only real readings of the tabs (`LiveSessions.history`).
public struct TaskHistoryRecorder: Sendable {
    /// How long a tab must be gone before it counts as closed: one moved to another window leaves and returns.
    public static let closeAfter: Double = 5
    /// How long after a tab was seen working its agent's own post may still name the turn.
    static let namedWithin: Double = 10
    /// How long after a tab opened the agent that starts in it is what it was opened for.
    static let startedWithin: Double = 60
    /// How far apart an agent's hook and its transcript can put one run's start.
    static let sameStart: Double = 60

    struct Turn: Equatable, Sendable { var id: String, at: Double, by: TurnInfo.Origin?, text: String?, open = true, unnamed = false, driven = false }
    struct Wait: Equatable, Sendable { var id: String, text: String? }
    struct Run: Equatable, Sendable { var text: String?, label: String?, owner: String?, port: Int?, startedAt: Double?, kind: BackgroundJob.Kind?, changes = 0, changedAt: Double?, live = true }
    struct Tab: Equatable, Sendable {
        var opened = TaskEvent(.tabOpened, at: 0)
        var helper: Bool { opened.helper == true }
        var turn: Turn?
        var wait: Wait?
        var runs: [String: Run] = [:]
    }

    private(set) var tabs: [String: Tab] = [:]
    /// The stage it runs or ran last, the questions and answers already told, and what came of each decision.
    private(set) var stage: (id: String, open: Bool)?
    private var questions = Set<String>(), answers = Set<String>()
    private(set) var decisions: [String: DrivenFacts.Decision.Outcome?] = [:]
    /// The text of the question a worker's turn ended on, until its next turn.
    private var standing: [String: String] = [:]
    /// Per worker tab, the reply its questions count from. Never saved: each launch starts from the first one it reads.
    private var baselines: [String: (conversation: String?, reply: String)] = [:]
    /// Per iTerm2 tab, when AiTerm typed a message whose turn has not been seen yet. Never saved.
    private var typed: [String: Double] = [:]
    /// Until the first reading after a relaunch: when recording last knew the task. What that reading finds over ended
    /// some time since, so its end is put there and the time away never counts as work.
    private var knownUntil: Double?
    /// The same for a tab whose jobs have not been read since.
    private var jobsKnownUntil: [String: Double] = [:]
    /// Live runs no record names, from before the helper that counts them started: their end is told with their turn's.
    private var uncounted = Set<String>()
    /// Nothing that ended before this is recorded.
    private(set) var since: Double
    /// Tabs gone for less than `closeAfter`: since which reading, and when they are said to have gone.
    private var missing: [String: (read: Double, gone: Double)] = [:]
    public private(set) var isEmpty = true
    /// Recording has just begun on a task that existed: the tabs of its first reading were there before.
    private var findsTabs = false
    /// When the newest event happened.
    private var latest = 0.0

    public init(events: [TaskEvent]) {
        since = events.first?.at ?? 0
        for event in events { apply(event) }
    }

    /// Whether a tab is gone that may still return: read the tabs again after `closeAfter`.
    public var isWaiting: Bool { !missing.isEmpty }

    /// The first events of `task`: its opening when it was just made, else that recording began.
    public mutating func begin(_ task: TaskItem, startedBy signal: String? = nil, at now: Double) -> [TaskEvent] {
        guard isEmpty else { return [] }
        let created = task.createdAt.timeIntervalSince1970
        let isNew = now - created < 60
        since = isNew ? created : now
        let words = signal.map { "Started by “\($0)”" } ?? "\(task.kindName) opened"
        return record([isNew ? TaskEvent(.taskOpened, at: created, text: words) : TaskEvent(.recordingBegan, at: now)])
    }

    /// What `facts` show of the Operator's side that the history does not say yet, in the launch that began at `launched`.
    ///
    /// A reply carries no time, and a relaunch confirms an old question again. So the first reply read in a conversation
    /// is the baseline and only a later, different one can ask: this can miss a question and never invents one. A
    /// message sent in this launch names the reply before it, so what answers it always counts.
    public mutating func observe(_ facts: DrivenFacts, launched: Double, at now: Double) -> [TaskEvent] {
        guard !isEmpty else { return [] }
        var events = observeStage(facts, at: now)
        for worker in facts.workers { events += questionEvents(worker, launched: launched, at: now) }
        for decision in facts.decisions {
            if decisions[decision.id] == nil {
                guard decision.askedAt >= since else { continue }
                events += record([TaskEvent(.decisionAsked, at: decision.askedAt, id: decision.id, text: decision.text)])
            }
            guard let outcome = decision.outcome, decisions[decision.id] != .some(outcome) else { continue }
            var event = TaskEvent(.decided, at: now, id: decision.id)
            event.outcome = outcome
            events += record([event])
        }
        return events
    }

    /// The reply to `question` reached its worker; said once however often it is told.
    public mutating func answered(_ question: String, tab: String, text: String, person: Bool, at now: Double) -> [TaskEvent] {
        guard !isEmpty, !answers.contains(question) else { return [] }
        var event = TaskEvent(.answered, at: now, tab: tab, id: question, text: text)
        if person { event.person = true }
        return record([event])
    }

    /// The stage alone, for before a reading of the tabs: the turns it shows belong to the stage that began them.
    public mutating func observeStage(_ facts: DrivenFacts, at now: Double) -> [TaskEvent] {
        guard !isEmpty else { return [] }
        noteTyped(facts)
        guard let current = facts.stage else {
            guard let stage else { return [] }
            return facts.takenOver ? record([TaskEvent(.takenOver, at: now, id: stage.id)])
                : stage.open ? record([TaskEvent(.stageEnded, at: now, id: stage.id)]) : []
        }
        var events: [TaskEvent] = []
        if let stage, stage.open, stage.id != current.id || current.ended { events += record([TaskEvent(.stageEnded, at: now, id: stage.id)]) }
        if !current.ended, stage?.id != current.id || stage?.open == false {
            var event = TaskEvent(.stageBegan, at: now, id: current.id, text: current.name)
            if current.startedAt < since { event.found = true }
            events += record([event])
        }
        return events
    }

    /// The messages AiTerm typed into a worker, each until the turn it began is known; one that was refused is not pending.
    private mutating func noteTyped(_ facts: DrivenFacts) {
        typed = [:]
        for worker in facts.workers {
            guard let tab = worker.session, let at = worker.pending?.at.timeIntervalSince1970 else { continue }
            if (tabs[tab]?.turn?.at ?? 0) < at { typed[tab] = at }
        }
    }

    private mutating func questionEvents(_ worker: DrivenFacts.Worker, launched: Double, at now: Double) -> [TaskEvent] {
        if let pending = worker.pending, pending.at.timeIntervalSince1970 >= launched {
            baselines[worker.tab] = (nil, pending.fingerprint ?? "")
            return []
        }
        guard let reply = worker.reply else { return [] }
        guard let known = baselines[worker.tab], known.conversation == nil || known.conversation == worker.conversation else {
            baselines[worker.tab] = (worker.conversation, reply)
            return []
        }
        baselines[worker.tab] = (worker.conversation, known.reply)
        // A report and the transcript's own copy of it ask the same thing under two ids.
        guard reply != known.reply, let question = worker.question, let session = worker.session,
              !questions.contains(question.id), standing[session] != question.text else { return [] }
        return record([TaskEvent(.questionAsked, at: now, tab: session, id: question.id, text: question.text)])
    }

    /// Recording goes on in the launch that began at `launched`, at the first reading with a tab of the task, or without
    /// one it still had.
    public mutating func resume(launched: Double, with sessions: [SessionInfo], at now: Double) -> [TaskEvent] {
        guard !isEmpty, latest < launched, !sessions.isEmpty || !tabs.isEmpty else { return [] }
        knownUntil = latest
        for id in tabs.keys { jobsKnownUntil[id] = latest }
        helperAttached()
        return record([TaskEvent(.recordingResumed, at: now)])
    }

    /// The helper may be another one, which counts no agent that started before it.
    public mutating func helperAttached() {
        for (id, tab) in tabs { uncounted.formUnion(tab.runs.filter { $0.value.live && $0.value.kind != .shell }.map { id + $0.key }) }
    }

    /// AiTerm quits: says so when something is going on, so a relaunch knows until when it was seen.
    public mutating func pause(at now: Double) -> [TaskEvent] {
        guard tabs.values.contains(where: { $0.turn?.open == true || $0.helper || $0.runs.values.contains(where: \.live) }) else { return [] }
        return record([TaskEvent(.recordingPaused, at: now)])
    }

    /// The task left the sidebar, its window with it.
    public mutating func close(at now: Double) -> [TaskEvent] {
        missing = [:]
        return tabs.keys.sorted().flatMap { record(close($0, at: now)) }
    }

    /// What `sessions`, the task's tabs as just read, show that the history does not say yet.
    public mutating func observe(_ sessions: [SessionInfo], at now: Double) -> [TaskEvent] {
        var events: [TaskEvent] = []
        let found = findsTabs, over = knownUntil ?? now
        findsTabs = false; knownUntil = nil
        for session in sessions {
            missing[session.sessionId] = nil
            if tabs[session.sessionId] == nil {
                var opened = TaskEvent(.tabOpened, at: now, tab: session.sessionId)
                opened.agent = session.agent
                if TaskItem.isHelper(session) { opened.helper = true }
                if found { opened.found = true }
                events += record([opened])
            } else if var opened = tabs[session.sessionId]?.opened, opened.agent == .shell, session.agent != .shell,
                      opened.helper == true || now - opened.at < Self.startedWithin {
                // A tab opens as a shell, and what it was opened for starts in it a moment later.
                opened.agent = session.agent
                events += record([opened])
            }
            events += observe(session, at: now, over: over)
        }
        let present = Set(sessions.map(\.sessionId))
        for id in tabs.keys.sorted() where !present.contains(id) {
            let since = missing[id] ?? (now, over)
            missing[id] = since
            guard now - since.read >= Self.closeAfter else { continue }
            missing[id] = nil
            events += record(close(id, at: since.gone))
        }
        return events
    }

    /// `over`: when what this reading finds ended with no time of its own is said to have.
    private mutating func observe(_ session: SessionInfo, at now: Double, over: Double) -> [TaskEvent] {
        let id = session.sessionId
        // A helper's line is the tab itself; what its agent does inside is the helper's own.
        guard !TaskItem.isHelper(session), tabs[id]?.helper != true else { return [] }
        var events: [TaskEvent] = []
        if session.agent != .shell {
            events += turnEvents(session, at: now, over: over)
            events += waitEvents(session, at: now, over: over)
        } else {
            // The agent exited: its turn and its wait ended with it.
            events += record(endOfWork(id, at: over, jobs: false))
        }
        if let jobs = session.jobs {
            let over = jobsKnownUntil.removeValue(forKey: id) ?? now
            events += jobEvents(jobs, of: session, over: over)
        }
        return events
    }

    private mutating func turnEvents(_ session: SessionInfo, at now: Double, over: Double) -> [TaskEvent] {
        let tab = session.sessionId, ended = session.state.turnEnded, known = tabs[tab]?.turn
        var events: [TaskEvent] = []
        func began(_ turn: TurnInfo, replaces: String? = nil) -> TaskEvent {
            var event = TaskEvent(.turnBegan, at: max(turn.at, since), tab: tab, id: turn.id, text: turn.text)
            event.by = turn.by; event.agent = session.agent; event.replaces = replaces
            if turn.text?.hasPrefix(Self.ownPrefix) == true { event.driven = true }
            return event
        }
        if let turn = session.turn, turn.id != known?.id {
            // One over before recording began is not the task's history; one under way then is.
            if !(ended && turn.at < since) {
                let unnamed = known.flatMap { $0.unnamed && $0.open && turn.at - $0.at < Self.namedWithin ? $0.id : nil }
                var event = began(turn, replaces: unnamed)
                if turn.by != .continued, let at = typed[tab], turn.at >= at { event.driven = true; typed[tab] = nil }
                // A prompt sent while the turn before it still held the tab takes over from it: no end of that one follows.
                if let known, known.open, unnamed == nil {
                    events += record([TaskEvent(.turnEnded, at: max(known.at, min(event.at, over)), tab: tab, id: known.id)])
                }
                events += record([event])
            }
        } else if let turn = session.turn, let known, turn.by != known.by || turn.text != known.text {
            var amended = began(turn)
            amended.at = known.at
            if known.driven { amended.driven = true }
            events += record([amended])
        } else if session.turn == nil, !ended, known?.open != true {
            var event = TaskEvent(.turnBegan, at: now, tab: tab, id: "\(Self.unnamedPrefix)\(tab)-\(Int(now * 1000))")
            event.agent = session.agent
            events += record([event])
        }
        guard let current = tabs[tab]?.turn else { return events }
        if ended, current.open {
            var event = TaskEvent(.turnEnded, at: max(current.at, over), tab: tab, id: current.id)
            event.error = session.stoppedOn?.error
            events += record([event])
        } else if !ended, !current.open, session.turn == nil || session.turn?.id == current.id {
            events += record([TaskEvent(.turnResumed, at: now, tab: tab, id: current.id)])
        }
        return events
    }

    private mutating func waitEvents(_ session: SessionInfo, at now: Double, over: Double) -> [TaskEvent] {
        let tab = session.sessionId, text = session.statusDetail
        guard session.state == .needsInput else {
            guard let wait = tabs[tab]?.wait else { return [] }
            return record([TaskEvent(.waitOver, at: over, tab: tab, id: wait.id)])
        }
        guard let wait = tabs[tab]?.wait else {
            return record([TaskEvent(.inputAsked, at: now, tab: tab, id: "w\(Int(now * 1000))", text: text)])
        }
        // The text arrives after the wait itself; another text is another question. One that disappears says nothing.
        guard let text, text != wait.text else { return [] }
        if wait.text == nil { return record([TaskEvent(.inputAsked, at: now, tab: tab, id: wait.id, text: text)]) }
        return record([TaskEvent(.waitOver, at: now, tab: tab, id: wait.id),
                       TaskEvent(.inputAsked, at: now, tab: tab, id: "w\(Int(now * 1000))", text: text)])
    }

    private mutating func jobEvents(_ jobs: [JobRun], of session: SessionInfo, over: Double) -> [TaskEvent] {
        let tab = session.sessionId, from = session.jobsFrom
        var events: [TaskEvent] = []
        let listed = Set(jobs.map(\.historyKey))
        // An agent first seen at hook time keeps that key when the transcript supplies
        // its true start. Resolve the same alias for the commands that reference it.
        var aliases: [String: String] = [:]
        for run in jobs where run.kind.isAgent {
            aliases[run.historyKey] = key(of: run, among: jobs, from: from, tab: tab, listed: listed)
        }
        var named = Set<String>()
        for run in jobs {
            let key = aliases[run.historyKey] ?? key(of: run, among: jobs, from: from, tab: tab, listed: listed)
            let known = tabs[tab]?.runs[key]
            named.insert(key)
            var run = run
            // A terminal found again by its id alone has lost its command.
            if let known, key != run.historyKey, run.kind == .shell { run.text = known.text ?? run.text; run.displayLabel = known.label }
            if known == nil, !run.state.isLive, (run.changes.last?.at ?? run.startedAt) < since { continue }
            let owner = run.owner.map {
                let key = JobRun.historyKey($0.id, $0.startedAt)
                return aliases[key] ?? key
            } ?? known?.owner
            let label = run.ownerLabel.map { $0 + " · " + (run.displayLabel ?? "Shell") } ?? run.displayLabel
            if known == nil || known?.text != run.text || known?.label != label || known?.owner != owner || (run.port != nil && known?.port != run.port) {
                var event = TaskEvent(.jobStarted, at: max(run.startedAt, since), tab: tab, id: key, text: run.text)
                event.owner = owner
                event.label = label; event.job = run.kind; event.startedAt = run.startedAt; event.port = run.port
                events += record([event])
            }
            // A run this recorder closed, because its agent no longer named it, stays closed.
            guard known?.live != false else { continue }
            for change in run.changes.dropFirst(known?.changes ?? 0) {
                events += record([changed(key, to: change.state, at: change.at, tab: tab)])
            }
        }
        for (key, run) in (tabs[tab]?.runs ?? [:]).sorted(by: { $0.key < $1.key }) where run.live && !named.contains(key) {
            let started = run.startedAt ?? 0
            // One from before the part of the record that was read may still run; so may an agent the helper did not see start.
            if let from, run.kind == .shell, started < from { continue }
            if uncounted.contains(tab + key), !session.state.turnEnded { continue }
            events += record([changed(key, to: .ended, at: max(started, over), tab: tab)])
        }
        return events
    }

    /// The key `run` is recorded under: that of a run known by the same id and another start, where both are one. An agent's
    /// hook reports its start before its transcript does. And a record read from its end (`from`) shows a job that began
    /// before that by a later poll of it.
    private func key(of run: JobRun, among jobs: [JobRun], from: Double?, tab: String, listed: Set<String>) -> String {
        guard let runs = tabs[tab]?.runs, runs[run.historyKey] == nil else { return run.historyKey }
        let first = jobs.filter { $0.id == run.id }.map(\.startedAt).min() == run.startedAt
        return runs.filter { key, known in
            guard key.hasPrefix(run.id + "@"), !listed.contains(key), let started = known.startedAt else { return false }
            if run.kind.isAgent { return abs(started - run.startedAt) < Self.sameStart }
            guard let from, first, started < from else { return false }
            return known.live || (known.changedAt ?? 0) >= run.startedAt
        }.max { ($0.value.startedAt ?? 0) < ($1.value.startedAt ?? 0) }?.key ?? run.historyKey
    }

    private func changed(_ run: String, to state: JobRun.State, at: Double, tab: String) -> TaskEvent {
        var event = TaskEvent(.jobChanged, at: at, tab: tab, id: run)
        event.state = state
        return event
    }

    private func close(_ tab: String, at: Double) -> [TaskEvent] {
        endOfWork(tab, at: at, jobs: true) + [TaskEvent(.tabClosed, at: at, tab: tab)]
    }

    /// The ends of what a tab's agent left open when it went.
    private func endOfWork(_ id: String, at: Double, jobs: Bool) -> [TaskEvent] {
        guard let tab = tabs[id] else { return [] }
        return (tab.wait.map { [TaskEvent(.waitOver, at: at, tab: id, id: $0.id)] } ?? [])
            + (jobs ? tab.runs.filter(\.value.live).keys.sorted().map { changed($0, to: .ended, at: at, tab: id) } : [])
            + (tab.turn.flatMap { $0.open ? [TaskEvent(.turnEnded, at: at, tab: id, id: $0.id)] : nil } ?? [])
    }

    private mutating func record(_ events: [TaskEvent]) -> [TaskEvent] {
        for event in events { apply(event) }
        return events
    }

    private static let unnamedPrefix = "state-"
    /// What every note AiTerm writes to an agent begins with, whatever sent it.
    static let ownPrefix = "[AiTerm] "

    private mutating func apply(_ event: TaskEvent) {
        isEmpty = false
        latest = max(latest, event.at)
        switch event.kind {
        case .recordingBegan: findsTabs = true
        case .stageBegan, .stageEnded, .takenOver, .questionAsked, .answered, .decisionAsked, .decided: break
        default: findsTabs = false
        }
        applyDriven(event)
        guard let id = event.tab else { return }
        if event.kind == .tabClosed { tabs[id] = nil; return }
        var tab = tabs[id] ?? Tab()
        switch event.kind {
        case .tabOpened: tab.opened = event
        case .turnBegan:
            let open = event.id == tab.turn?.id ? tab.turn?.open ?? true : true
            tab.turn = Turn(id: event.id ?? "", at: event.at, by: event.by, text: event.text, open: open,
                            unnamed: event.id?.hasPrefix(Self.unnamedPrefix) == true, driven: event.driven == true)
        case .turnEnded: tab.turn?.open = false
        case .turnResumed: tab.turn?.open = true
        case .inputAsked: tab.wait = event.id.map { Wait(id: $0, text: event.text) }
        case .waitOver: tab.wait = nil
        case .jobStarted:
            guard let run = event.id else { break }
            var known = tab.runs[run] ?? Run()
            known.text = event.text; known.label = event.label; known.owner = event.owner; known.port = event.port ?? known.port
            known.startedAt = event.startedAt ?? known.startedAt; known.kind = event.job ?? known.kind
            tab.runs[run] = known
        case .jobChanged:
            guard let run = event.id else { break }
            tab.runs[run]?.changes += 1
            tab.runs[run]?.live = event.state?.isLive ?? false
            tab.runs[run]?.changedAt = event.at
        case .recordingBegan, .recordingPaused, .recordingResumed, .earlierDropped, .taskOpened, .tabClosed, .stageBegan, .stageEnded, .takenOver,
             .questionAsked, .answered, .decisionAsked, .decided: return
        }
        tabs[id] = tab
    }

    private mutating func applyDriven(_ event: TaskEvent) {
        let id = event.id ?? ""
        switch event.kind {
        case .stageBegan: stage = (id, true)
        case .stageEnded: stage = (id, false)
        case .takenOver: stage = nil
        case .questionAsked:
            questions.insert(id)
            if let tab = event.tab { standing[tab] = event.text }
        case .answered: answers.insert(id)
        case .decisionAsked: decisions[id] = .some(nil)
        case .decided: decisions[id] = event.outcome
        case .turnBegan:
            if let tab = event.tab, tabs[tab]?.turn?.id != event.id { standing[tab] = nil }
        default: break
        }
    }
}

public extension JobRun {
    /// The run's identity: agents reuse ids, so its start belongs to it.
    var historyKey: String { Self.historyKey(id, startedAt) }
    fileprivate static func historyKey(_ id: String, _ startedAt: Double) -> String { "\(id)@\(Int(startedAt * 1000))" }
}
