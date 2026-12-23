import SwiftUI
import AiTermUI
import AiTermCore

extension TaskRow {
    /// A task's card always has a history to show once its file is read, whatever runs.
    var backgroundCard: BackgroundCard { BackgroundCard(jobs: background, reason: waitReason, hasHistory: true) }
}

extension TerminalRow {
    var backgroundCard: BackgroundCard { BackgroundCard(jobs: background, reason: waitReason) }
}

/// A row's work, grouped by what it means to you (proposal “Background work, now and history”, 1A, 15 Dec 2026): what
/// works now first, each with how long it has run and the reviewers its tabs hold; then the servers left running, jobs
/// that hold a port open; then the idle teammates (`BackgroundJob.idle`), alive but running nothing. Servers and
/// teammates fold to one line each from two up and unfold on a click. Raw commands remain on each job for its line and
/// help; the visual and spoken descriptions use the same label.
struct BackgroundCard: Equatable {
    let jobs: [BackgroundJob]
    var reason: WaitReason? = nil
    /// Whether its row keeps a history, which the card shows beside what runs now: a task's, not a terminal's.
    var hasHistory = false
    /// That history, resolved for the open card alone; nil for a card without tabs.
    var timeline: TaskTimeline? = nil
    var isEmpty: Bool { !hasNow && !hasHistory }
    /// Whether Now has a line to show.
    var hasNow: Bool { !jobs.isEmpty || reason != nil }

    /// The card's tabs (2A, and 3C as the third).
    enum Tab: Hashable, CaseIterable {
        case now, history, timeline
        var label: String {
            switch self {
            case .now: "Now"
            case .history: "History"
            case .timeline: "Timeline"
            }
        }
    }
    var tabs: [Tab] { timeline == nil ? [] : Tab.allCases }
    /// The tab it opens on: what runs in the background or asks now while anything does, else History, whose last stop is the turn. A teammate that finished does neither.
    var firstTab: Tab { timeline == nil || reason != nil || jobs.contains { !$0.idle } ? .now : .history }

    /// Work that is neither a server nor idle; the reviewers of a stopped round close it.
    var working: [BackgroundJob] {
        let work = jobs.filter { !$0.idle && $0.port == nil }
        return work.filter { !$0.isStoppedRound } + work.filter(\.isStoppedRound)
    }
    var servers: [BackgroundJob] { jobs.filter { !$0.idle && $0.port != nil } }
    var idle: [BackgroundJob] { jobs.filter(\.idle) }

    /// A group the card folds to one line.
    enum Fold: Hashable { case servers, teammates }

    /// A line of a card.
    enum Row: Equatable {
        case job(BackgroundJob)
        /// The servers as one line: their ports, lowest first, and when the first of them started.
        case servers(count: Int, ports: [Int], startedAt: Double?)
        /// The idle teammates as one line, and when the last of them went idle.
        case teammates(count: Int, since: Double?)
    }

    /// Lines that belong together, under their name; without one they stand on the pane itself, as work that is over.
    struct Group: Equatable {
        var title: String?
        var agents: AvatarGroup? = nil
        /// The group a click on its name puts away again, and since when it is over.
        var folds: Fold? = nil
        var since: Double? = nil
        var rows: [Row]
    }

    /// What Now shows under a question, top to bottom.
    func groups(unfolded: Set<Fold> = []) -> [Group] {
        var groups: [Group] = []
        if !working.isEmpty { groups.append(Group(title: "Working", agents: agents, rows: working.map(Row.job))) }
        switch servers.count {
        case 0: break
        case 1: groups.append(Group(title: "Left running", rows: [.job(servers[0])]))
        case let count where unfolded.contains(.servers):
            groups.append(Group(title: "Left running · \(count) servers", folds: .servers, rows: servers.map(Row.job)))
        case let count:
            groups.append(Group(title: "Left running", rows: [.servers(count: count, ports: servers.compactMap(\.port).sorted(),
                                                                       startedAt: servers.compactMap(\.startedAt).min())]))
        }
        // Nobody has been idle longer than since the last of them stopped; unknown for one is unknown for the group.
        let since = idle.allSatisfy { $0.idleSince != nil } ? idle.compactMap(\.idleSince).max() : nil
        switch idle.count {
        case 0: break
        case 1: groups.append(Group(title: nil, rows: [.job(idle[0])]))
        case let count where unfolded.contains(.teammates):
            groups.append(Group(title: Self.teammates(count), folds: .teammates, since: since, rows: idle.map(Row.job)))
        case let count: groups.append(Group(title: nil, rows: [.teammates(count: count, since: since)]))
        }
        return groups
    }

    static func teammates(_ count: Int) -> String { "\(count) teammates finished" }

    /// The agents at work as the task row's avatar group, from two up (C1): idle teammates, tools and the reviewers on
    /// their job's own line do not count.
    var agents: AvatarGroup? {
        let marks = working.filter { $0.kind.isAgent && !$0.isStoppedRound }.map(Self.mark)
        return marks.count < 2 ? nil : SidebarModel.avatars(of: marks)
    }

    /// The card in words, the row's value for VoiceOver: every job, which the card may scroll or cut short.
    var spoken: String {
        let what = working.map { job in
            let reviewers = job.isStoppedRound ? [] : job.reviewers.compactMap { $0.agentKind?.displayName }
            return job.label + (reviewers.isEmpty ? "" : " with " + reviewers.sentenceList)
        }.joined(separator: ", ")
        let left = servers.map { $0.label + ($0.port.map { " on port \($0)" } ?? "") }.joined(separator: ", ")
        let waiting = idle.map(\.label).joined(separator: ", ")
        var parts: [String] = []
        if !what.isEmpty { parts.append("Background work: " + what) }
        if !left.isEmpty { parts.append("Left running: " + left) }
        if !waiting.isEmpty { parts.append("Idle, can be messaged: " + waiting) }
        return parts.isEmpty ? TaskStatus.background.label : parts.joined(separator: ". ")
    }

    /// Preserve the turn/input status and the row's other detail, without repeating jobs its
    /// Operator tooltip already names. The visual card stays accessibility-hidden.
    func accessibilityValue(status: TaskStatus, detail: String? = nil) -> String {
        var parts = [status.label]
        if let detail, !detail.isEmpty, detail != status.label { parts.append(detail) }
        if let reason { parts.append(reason.text) }
        let remaining = jobs.filter { !(detail?.contains($0.text) ?? false) && !(detail?.contains($0.label) ?? false) }
        if !remaining.isEmpty { parts.append(BackgroundCard(jobs: remaining).spoken) }
        return parts.joined(separator: ". ")
    }

    /// One line as the card draws it (proposal “The two floating cards”, C, 26 Nov 2026).
    struct Line: Equatable {
        /// The kind in words ahead of a raw command: "Shell". Nil for a description.
        var kind: String?
        /// The description, its first letter raised, or the command exactly as it ran.
        var text: String
        /// The text is a command, drawn in a quiet mono chip.
        var isCommand: Bool
        /// The line's whole text: a described shell's command, else the words.
        var help: String
    }

    /// A job's line: a raw command says "Shell" and its command; anything else says its description, its first letter
    /// raised, as every line of a card starts with a capital.
    static func line(_ job: BackgroundJob) -> Line {
        if job.isCommand { return Line(kind: job.ownerLabel.map(sentence) ?? "Shell", text: job.text, isCommand: true, help: job.text) }
        let text = sentence(job.label)
        return Line(kind: nil, text: text, isCommand: false, help: job.kind == .shell ? job.text : text)
    }

    /// `text` with its first letter raised; the rest as it was written.
    static func sentence(_ text: String) -> String {
        guard let first = text.first, first.isLowercase else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// Whose mark leads a line (A): agent work (a subagent, a teammate, a workflow, a cloud session, a dream) wears the
    /// vendor of the tab it runs in, Claude unless the tab names another; everything else (a shell, a monitor, an MCP
    /// task, a test run) the terminal's.
    static func mark(_ job: BackgroundJob) -> SessionAgent {
        job.kind.isAgent ? job.agent ?? AgentKind.defaultAgent.session : .shell
    }
}
