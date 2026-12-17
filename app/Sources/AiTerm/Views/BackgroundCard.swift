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

    /// One row of the card, `Size.chip` tall whatever it holds.
    enum Row: Equatable {
        /// A group's name; one that folds its group on a click names it, and may say since when.
        case heading(String, agents: AvatarGroup? = nil, folds: Fold? = nil, since: Double? = nil)
        case reason(WaitReason)
        case job(BackgroundJob)
        /// The servers as one line: their ports, lowest first, and when the first of them started.
        case servers(count: Int, ports: [Int], startedAt: Double?)
        /// The idle teammates as one line, and when the last of them went idle.
        case teammates(count: Int, since: Double?)
        /// Nothing runs beside its turn, said under the tabs.
        case nothing
    }

    /// The card's rows, top to bottom.
    func rows(unfolded: Set<Fold> = []) -> [Row] {
        var rows: [Row] = []
        if let reason { rows += [.heading(TaskStatus.needsInput.label), .reason(reason)] }
        if !working.isEmpty { rows += [.heading("Working", agents: agents)] + working.map(Row.job) }
        switch servers.count {
        case 0: break
        case 1: rows += [.heading("Left running"), .job(servers[0])]
        case let count where unfolded.contains(.servers):
            rows += [.heading("Left running · \(count) servers", folds: .servers)] + servers.map(Row.job)
        case let count:
            rows += [.heading("Left running"), .servers(count: count, ports: servers.compactMap(\.port).sorted(),
                                                       startedAt: servers.compactMap(\.startedAt).min())]
        }
        // Nobody has been idle longer than since the last of them stopped; unknown for one is unknown for the group.
        let since = idle.allSatisfy { $0.idleSince != nil } ? idle.compactMap(\.idleSince).max() : nil
        switch idle.count {
        case 0: break
        case 1: rows.append(.job(idle[0]))
        case let count where unfolded.contains(.teammates):
            rows += [.heading(Self.teammates(count), folds: .teammates, since: since)] + idle.map(Row.job)
        case let count: rows.append(.teammates(count: count, since: since))
        }
        return rows.isEmpty && timeline != nil ? [.nothing] : rows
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

/// Whether a background mark's card is open. It opens once the pointer has rested on the mark for `openDelay`, so a
/// pointer passing over the trailing column leaves the rows alone; it stays while the pointer is on the mark or the
/// card, so the card can be scrolled; and it closes `closeDelay` after the pointer left both, time enough to cross
/// the `Space.tight` between them. It also holds what the open card shows, which a closed one forgets.
@MainActor @Observable
final class BackgroundCardHover {
    static let openDelay: Duration = .milliseconds(300)
    static let closeDelay: Duration = .milliseconds(150)

    private(set) var isOpen = false {
        didSet {
            guard !isOpen else { return }
            crossingGap = nil
            if !unfolded.isEmpty { unfolded = [] }
            if !toggledStops.isEmpty { toggledStops = [] }
            if tab != nil { tab = nil }
        }
    }
    /// The groups the open card draws line by line.
    private(set) var unfolded: Set<BackgroundCard.Fold> = []
    /// The tab chosen by a click; nil is the one the card opened on.
    private(set) var tab: BackgroundCard.Tab?
    /// The stops of the history drawn the other way round than they open (`TaskHistoryRow.rows`).
    private(set) var toggledStops: Set<String> = []
    /// Extra crossing time only for the gap above a partly visible bottom row.
    @ObservationIgnored var crossingGap: NSRect?
    @ObservationIgnored private var onMark = false
    @ObservationIgnored private var onCard = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    init(isOpen: Bool = false, unfolded: Set<BackgroundCard.Fold> = [], tab: BackgroundCard.Tab? = nil,
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.isOpen = isOpen; self.unfolded = unfolded; self.tab = tab; self.sleep = sleep
    }

    func toggle(_ fold: BackgroundCard.Fold) { unfolded.formSymmetricDifference([fold]) }
    func toggle(stop: String) { toggledStops.formSymmetricDifference([stop]) }
    func select(_ tab: BackgroundCard.Tab) { if self.tab != tab { self.tab = tab } }

    func mark(_ hovering: Bool) { onMark = hovering; settle() }
    func card(_ hovering: Bool) { onCard = hovering; settle() }
    func close() {
        pending?.cancel(); pending = nil
        onMark = false; onCard = false; isOpen = false
    }

    private func settle() {
        pending?.cancel()
        let wanted = onMark || onCard
        guard wanted != isOpen else { return }
        pending = Task { [sleep] in
            await sleep(wanted ? Self.openDelay : Self.closeDelay)
            if !wanted, !Task.isCancelled, crossingGap?.contains(NSEvent.mouseLocation) == true {
                await sleep(Self.closeDelay)
            }
            guard !Task.isCancelled, (onMark || onCard) == wanted else { return }
            isOpen = wanted
        }
    }
}

/// The card: its tabs over a rule when its row keeps a history, then the open tab's rows, up to twelve of them before
/// they scroll. Now scrolls under its first heading: “Needs input” with its reason while there is room for both and more,
/// else the first group's name. History opens at its latest stop.
struct BackgroundCardView: View {
    let card: BackgroundCard
    var hover: BackgroundCardHover? = nil
    /// The tab to draw; nil is the one chosen, else the one the card opens on.
    var tab: BackgroundCard.Tab? = nil
    var availableHeight: CGFloat = .infinity
    /// The card's own height when its presenter holds it (`BackgroundCardPlacement`); nil fits its rows.
    var height: CGFloat? = nil
    /// A snapshot's pointer over the Timeline's plot, in the plot's coordinates.
    var timelinePointer: CGPoint? = nil
    @Environment(\.interfaceScale) private var scale
    @Environment(\.footerClock) private var clock
    #if DEBUG
    @Environment(\.motionStill) private var motionStill
    #endif

    private var snapshotDrawing: Bool {
        #if DEBUG
        motionStill == .snapshot
        #else
        false
        #endif
    }

    /// A local row-count policy, not a new shared measurement token.
    static let maximumRows = 12
    static let cornerRadius = Radius.control

    /// The card's height around `rows` of its rows.
    static func height(rows: Int, scale: InterfaceScale) -> CGFloat {
        2 * scale(Space.base) + CGFloat(rows) * scale(Size.chip) + CGFloat(max(0, rows - 1)) * scale(Space.tight)
    }

    /// What the tabs and their rule add to that; nothing for a card without them.
    static func tabsHeight(_ card: BackgroundCard, scale: InterfaceScale) -> CGFloat {
        card.tabs.isEmpty ? 0 : tabsHeight(scale: scale)
    }

    static func tabsHeight(scale: InterfaceScale) -> CGFloat {
        scale(Size.chip) + Hairline.thickness + 2 * scale(Space.tight)
    }

    /// How many rows `tab` has in all.
    static func rowCount(_ card: BackgroundCard, tab: BackgroundCard.Tab, hover: BackgroundCardHover?) -> Int {
        switch tab {
        case .now: card.rows(unfolded: hover?.unfolded ?? []).count
        case .history: card.timeline.map { TaskHistoryRow.rows($0, toggled: hover?.toggledStops ?? []).count } ?? 0
        case .timeline: card.timeline.map { TaskTimelineView.rows($0.lanes) } ?? 0
        }
    }

    /// The height `tab` asks for within `availableHeight`; nil when that holds no row under a heading.
    static func height(_ card: BackgroundCard, tab: BackgroundCard.Tab, hover: BackgroundCardHover?, availableHeight: CGFloat,
                       scale: InterfaceScale) -> CGFloat? {
        let tabs = tabsHeight(card, scale: scale)
        let fit = fit(card, tab: tab, hover: hover, availableHeight: availableHeight - tabs, scale: scale)
        return fit.rows == 0 ? nil : height(rows: fit.rows, scale: scale) + tabs + fit.footer
    }

    /// How many of `tab`'s rows show within `availableHeight` under the tabs, and what the Timeline's footer adds to
    /// them: from three rows its axis and bottom line stand under the lanes with the footer's room; with room for fewer
    /// it keeps the two-row layout without one, so the placement's floor still holds it. Three rows without the footer's
    /// room are two: the two-row layout is only ever two rows tall.
    static func fit(_ card: BackgroundCard, tab: BackgroundCard.Tab, hover: BackgroundCardHover?, availableHeight: CGFloat,
                    scale: InterfaceScale) -> (rows: Int, footer: CGFloat) {
        let total = rowCount(card, tab: tab, hover: hover)
        if tab == .timeline, total > 1 {
            let footer = TaskTimelineView.footer(scale)
            let rows = visibleRows(total, availableHeight: availableHeight - footer, scale: scale)
            if rows >= 3 { return (rows, footer) }
            return (min(2, visibleRows(total, availableHeight: availableHeight, scale: scale)), 0)
        }
        return (visibleRows(total, availableHeight: availableHeight, scale: scale), 0)
    }

    /// How many of `total` rows the card shows at once; none when the room holds no row under its heading.
    static func visibleRows(_ total: Int, availableHeight: CGFloat, scale: InterfaceScale) -> Int {
        // A height made of whole rows holds them all, whatever its last decimal says.
        let room = availableHeight - 2 * scale(Space.base) + scale(Space.tight) + 0.01
        let fits = min(CGFloat(min(maximumRows, total)), max(0, floor(room / (scale(Size.chip) + scale(Space.tight)))))
        return Int(fits) < min(2, total) ? 0 : Int(fits)
    }

    var body: some View {
        let tab = tab ?? hover?.tab ?? card.firstTab
        if tab == .timeline, let lanes = card.timeline?.lanes {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                content(tab, chart: TimelineChart(lanes: lanes, now: clock?.now ?? context.date,
                                                  calendar: clock?.calendar ?? .autoupdatingCurrent))
            }
        } else { content(tab, chart: nil) }
    }

    private func content(_ tab: BackgroundCard.Tab, chart: TimelineChart?) -> some View {
        let tabs = Self.tabsHeight(card, scale: scale)
        let fit = Self.fit(card, tab: tab, hover: hover, availableHeight: (height ?? availableHeight) - tabs, scale: scale)
        let visible = fit.rows
        return VStack(alignment: .leading, spacing: scale(Space.tight)) {
            if !card.tabs.isEmpty {
                CardTabs(tabs: card.tabs, selected: tab, startedAt: card.timeline?.startedAt, elapsed: chart?.elapsed) { hover?.select($0) }
                Hairline()
            }
            switch tab {
            case .now: now(visible: visible)
            case .history: history(visible: visible)
            case .timeline:
                if let chart {
                    TaskTimelineView(chart: chart, visible: visible, footer: fit.footer > 0, snapshot: snapshotDrawing,
                                     pointer: timelinePointer)
                }
            }
        }
        .modifier(FloatingCardChrome(height: height ?? Self.height(rows: visible, scale: scale) + tabs + fit.footer))
    }

    @ViewBuilder private func now(visible: Int) -> some View {
        let rows = card.rows(unfolded: hover?.unfolded ?? [])
        let fixed = visible == rows.count ? 0 : card.reason != nil && visible > 3 ? 2 : 1
        if fixed > 0 { lines(rows.prefix(fixed)) }
        scrollable(rows: visible - fixed, scroll: visible < rows.count) { lines(rows.dropFirst(fixed)) }
    }

    @ViewBuilder private func history(visible: Int) -> some View {
        let rows = card.timeline.map { TaskHistoryRow.rows($0, toggled: hover?.toggledStops ?? []) } ?? []
        // A drawing without a native scroll view shows the end, where the scroll view opens.
        let drawn = snapshotDrawing ? rows.suffix(visible) : rows[...]
        scrollable(rows: visible, scroll: visible < rows.count) {
            TaskHistoryLines(rows: Array(drawn)) { hover?.toggle(stop: $0) }
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
    }

    private func scrollable<Content: View>(rows: Int, scroll: Bool, @ViewBuilder content: () -> Content) -> some View {
        Group {
            // ImageRenderer cannot materialise a native scroll view. Hosted tests cover scrolling.
            if scroll && !snapshotDrawing { ScrollView(.vertical) { content() } }
            else { content() }
        }
        .frame(height: max(0, CGFloat(rows) * scale(Size.chip) + CGFloat(rows - 1) * scale(Space.tight)), alignment: .topLeading)
        .clipped()
    }

    private func lines(_ rows: ArraySlice<BackgroundCard.Row>) -> some View {
        VStack(alignment: .leading, spacing: scale(Space.tight)) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                BackgroundCardRow(row: row) { hover?.toggle($0) }
                    .frame(height: scale(Size.chip))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One row of the card: a mark `Space.inset` from its words, as the footer's lines with the same marks; what qualifies it
/// (reviewers, ports) and its time at the trailing edge, never cut.
private struct BackgroundCardRow: View {
    let row: BackgroundCard.Row
    let toggle: (BackgroundCard.Fold) -> Void
    @Environment(\.interfaceScale) private var scale

    /// How many ports the folded servers name before counting the rest.
    private static let namedPorts = 2

    var body: some View {
        switch row {
        case .heading(let text, let agents, let folds, let since):
            let heading = HStack(spacing: scale(Space.tight)) {
                HelpText(text, fixedVerticalSize: false).lineLimit(1)
                Spacer(minLength: 0)
                if let agents { AvatarGroupView(group: agents, markSize: Size.vendorMark) }
                CardTime(since: since)
            }
            if let folds { folding(folds, help: "Fold") { heading } } else { heading }
        case .nothing: HelpText("Nothing runs in the background.", fixedVerticalSize: false)
        case .reason(let reason):
            line(mark: reason.agent) {
                Text(verbatim: reason.text).font(Typography.help).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.tail)
            }
            .help(Text(verbatim: reason.text))
        case .job(let job): jobLine(job)
        case .servers(let count, let ports, let startedAt):
            folding(.servers, help: "Show each server") {
                line(mark: .shell) {
                    words("\(count) servers")
                    Spacer(minLength: 0)
                    ForEach(ports.prefix(Self.namedPorts), id: \.self) { CardChip(text: ":\($0)").fixedSize() }
                    if ports.count > Self.namedPorts { CardChip(text: "+\(ports.count - Self.namedPorts)").fixedSize() }
                    CardTime(running: startedAt)
                }
            }
        case .teammates(let count, let since):
            folding(.teammates, help: "Show each teammate") {
                line(mark: AgentKind.defaultAgent.session) {
                    words(BackgroundCard.teammates(count), ink: Palette.muted)
                    Spacer(minLength: 0)
                    CardTime(since: since)
                }
            }
        }
    }

    private func jobLine(_ job: BackgroundJob) -> some View {
        let line = BackgroundCard.line(job)
        return HStack(spacing: scale(Space.inset)) {
            if job.isStoppedRound { reviewers(job) }
            else {
                VendorMark(agent: BackgroundCard.mark(job), size: scale(Size.vendorMark))
                    .overlay(alignment: .bottomTrailing) {
                        if job.idle { IdleCorner().offset(x: scale(Space.hairline), y: scale(Space.hairline)) }
                    }
            }
            HStack(spacing: scale(Space.tight)) {
                if let kind = line.kind {
                    if job.ownerLabel != nil { words(kind) }
                    else { Text(kind).font(Typography.help).fixedSize() }
                }
                if line.isCommand { CardChip(text: line.text, font: Typography.monoChip) } else { words(line.text) }
                Spacer(minLength: 0)
                if !job.isStoppedRound, !job.reviewers.isEmpty { reviewers(job) }
                if let port = job.port { CardChip(text: ":\(port)").fixedSize() }
                if job.idle { CardTime(since: job.idleSince) } else { CardTime(running: job.startedAt) }
            }
            .foregroundStyle(job.idle || job.isStoppedRound ? Palette.muted : Palette.text)
            .help(line.help)
        }
    }

    private func reviewers(_ job: BackgroundJob) -> some View {
        AvatarGroupView(group: SidebarModel.avatars(of: job.reviewers), markSize: Size.vendorMark,
                        alignment: job.isStoppedRound ? .leading : .trailing)
    }

    private func words(_ text: String, ink: Color? = nil) -> some View {
        let words = Text(text).font(Typography.help).lineLimit(1).truncationMode(.tail)
        return Group { if let ink { words.foregroundStyle(ink) } else { words } }
    }

    private func line<Content: View>(mark: SessionAgent, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: scale(Space.inset)) {
            VendorMark(agent: mark, size: scale(Size.vendorMark))
            HStack(spacing: scale(Space.tight), content: content)
        }
    }

    private func folding<Content: View>(_ fold: BackgroundCard.Fold, help: String, @ViewBuilder _ label: () -> Content) -> some View {
        Button { toggle(fold) } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help)
    }
}

/// The card's tabs in the help size, the open one in the text ink and semibold, and how far back its history goes. Text
/// alone, unlike a sheet's `TabBar`: the rule under them is the card's own.
private struct CardTabs: View {
    let tabs: [BackgroundCard.Tab], selected: BackgroundCard.Tab, startedAt: Double?
    let elapsed: String?
    let select: (BackgroundCard.Tab) -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        HStack(spacing: scale(Space.gap)) {
            ForEach(tabs, id: \.self) { tab in
                Button { select(tab) } label: {
                    // Reserve the selected width so neighbouring targets stay put.
                    Text(tab.label).font(Typography.section).hidden().overlay {
                        Text(tab.label).font(tab == selected ? Typography.section : Typography.help)
                            .foregroundStyle(tab == selected ? Palette.text : Palette.muted)
                    }
                        .frame(height: scale(Size.chip)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            if selected == .timeline {
                if let elapsed {
                    Text(elapsed).font(Typography.help.tabular).foregroundStyle(Palette.muted).lineLimit(1)
                }
            } else { CardTime(running: startedAt) }
        }
        .frame(height: scale(Size.chip))
    }
}

/// A row's time in the muted ink with tabular digits: how long it has run or took, when it was, or since when it is over.
/// Nothing while unknown.
struct CardTime: View {
    private enum Shows { case running, since, at, took(Double) }
    private let at: Double?, shows: Shows
    @Environment(\.footerClock) private var clock

    init(running since: Double?) { at = since; shows = .running }
    init(since: Double?) { at = since; shows = .since }
    init(at: Double) { self.at = at; shows = .at }
    init(took seconds: Double) { at = 0; shows = .took(seconds) }

    var body: some View {
        if case .took(let seconds) = shows { text(seconds < 60 ? "<1m" : SidebarModel.elapsed(seconds)) }
        else if let at {
            TimelineView(.periodic(from: Date(timeIntervalSince1970: at), by: 60)) { context in
                let now = clock?.now ?? context.date, calendar = clock?.calendar ?? .autoupdatingCurrent
                let when = SignalCard.when(Date(timeIntervalSince1970: at), now: now, calendar: calendar)
                switch shows {
                case .running: text(SidebarModel.elapsed(now.timeIntervalSince1970 - at))
                case .since: text("since " + when)
                default: text(when)
                }
            }
        }
    }

    private func text(_ words: String) -> some View {
        Text(words).font(Typography.help.tabular).foregroundStyle(Palette.muted).lineLimit(1).fixedSize()
    }
}

/// A port or a raw command in a background-work line: the secondary ink on the badge wash, `Size.chip` tall, `Space.tight`
/// inside, `Radius.chip`; a command in `Typography.monoChip` shrinks to the card and cuts at the end, never recased.
struct CardChip: View {
    let text: String
    var font = Typography.chip.tabular
    var running = false
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        HStack(spacing: scale(Space.tight)) {
            if running { StatusMark(status: .background, size: scale(Size.statusMarkSmall)) }
            Text(text).font(font).foregroundStyle(running ? surface.ink : surface.secondaryInk)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, scale(Space.tight))
        .frame(height: scale(Size.chip))
        .background(RoundedRectangle(cornerRadius: scale(Radius.chip)).fill(Palette.badge))
    }
}

/// An idle teammate's corner (B2): a `Size.cornerBadge` disc in `Palette.controlActive` with `zzz` in `Palette.text`,
/// over the avatar's corner and overhanging it by `Space.hairline`, ringed in the card's ground so it reads apart from
/// the avatar, as `Badge(corner:)`'s check is.
private struct IdleCorner: View {
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    /// The glyph inside the disc, in proportion to it, as `SettledMark` draws its check.
    private static let glyphShare: CGFloat = 0.6
    /// The ring that cuts the disc from the avatar beneath, stroked under its fill so a one-point hairline shows outside
    /// it. Unscaled, as every border is.
    private static let ring: CGFloat = 2

    var body: some View {
        let size = scale(Size.cornerBadge)
        Icon(.symbol("zzz"), size: size * Self.glyphShare, tint: Palette.text)
            .frame(width: size, height: size)
            .background(Circle().fill(Palette.controlActive))
            .background { Circle().stroke(surface.occludingBackground, lineWidth: Self.ring) }
    }
}

/// The chrome a floating sidebar card is drawn in, the background-work card's and the signal card's: its padding, at
/// `height`, in `menuChrome` on the menu's surface, so a ring drawn on it occludes in the card's own ground. Hidden from
/// VoiceOver: the row's value says what the card does.
struct FloatingCardChrome: ViewModifier {
    let height: CGFloat
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        content
            .padding(.vertical, scale(Space.base)).padding(.horizontal, scale(Space.gap))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: height, alignment: .top)
            .menuChrome(cornerRadius: scale(BackgroundCardView.cornerRadius))
            .surface(.menu)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A source row's hover and native anchor, applied inside SelectableRow's padding. The sidebar
    /// presenter floats the card; standalone debug fixtures draw its content directly.
    func backgroundCard(_ card: BackgroundCard, source: RowSelection,
                        activate: @escaping () -> Void, commands: [[RowCommand]]) -> some View {
        modifier(BackgroundCardOverlay(card: card, source: source, activate: activate, commands: commands))
    }

    /// A row's trailing mark as the hover target that opens its card: the whole `Size.slot` square, or with no `slot`
    /// the view as it is laid out.
    func opensBackgroundCard(slot: CGFloat?) -> some View { modifier(OpensBackgroundCard(slot: slot)) }

    /// A task row's signal card: the hover its avatar's disc opens, on the same delays as the background card's, and
    /// its native anchor, applied inside SelectableRow's padding. `card` is nil for a row with no disc; the sidebar
    /// presenter resolves the open card from the projection, and only standalone debug fixtures call `card`.
    func signalCard(_ card: (() -> SignalCard?)?, source: RowSelection,
                    activate: @escaping () -> Void, commands: [[RowCommand]]) -> some View {
        modifier(SignalCardOverlay(card: card, source: source, activate: activate, commands: commands))
    }

    /// The signals disc as the hover target that opens its card: a `square` centred on it.
    func opensSignalCard(square: CGFloat) -> some View { modifier(OpensSignalCard(square: square)) }
}

private struct BackgroundCardHoverKey: EnvironmentKey { static let defaultValue: BackgroundCardHover? = nil }
private struct SignalCardHoverKey: EnvironmentKey { static let defaultValue: BackgroundCardHover? = nil }

private extension EnvironmentValues {
    var backgroundCardHover: BackgroundCardHover? {
        get { self[BackgroundCardHoverKey.self] }
        set { self[BackgroundCardHoverKey.self] = newValue }
    }
    /// The disc's card's hover, a second `BackgroundCardHover` beside the trailing mark's: the two open and close apart.
    var signalCardHover: BackgroundCardHover? {
        get { self[SignalCardHoverKey.self] }
        set { self[SignalCardHoverKey.self] = newValue }
    }
}

/// The hover lives here rather than in the row: a row view holding a new object on every rebuild would never equal
/// itself, and every row would redraw for any change to the sidebar.
private struct BackgroundCardOverlay: ViewModifier {
    let card: BackgroundCard
    let source: RowSelection
    let activate: () -> Void
    let commands: [[RowCommand]]
    @Environment(\.backgroundCardPresenter) private var presenter
    @Environment(\.interfaceScale) private var scale
    #if DEBUG
    @Environment(\.seededHover) private var seededHover
    #endif
    @State private var own = BackgroundCardHover()

    private var hover: BackgroundCardHover {
        #if DEBUG
        if let hover = seededHover?.backgroundCard { return hover }
        #endif
        return own
    }

    #if DEBUG
    /// The card with the history a standalone fixture gives it.
    private var seeded: BackgroundCard {
        var card = card
        card.timeline = seededHover?.timeline
        return card
    }
    #endif

    func body(content: Content) -> some View {
        content
            .environment(\.backgroundCardHover, card.isEmpty ? nil : hover)
            .background {
                if let presenter, !card.isEmpty {
                    BackgroundCardAnchor(source: source, presenter: presenter, hover: hover,
                                         activate: activate, commands: commands)
                }
            }
            .overlay(alignment: .topTrailing) {
                // ImageRenderer cannot host a native panel: standalone debug fixtures draw the
                // same content directly. Real sidebar presentation is exclusively the presenter.
                #if DEBUG
                if presenter == nil, hover.isOpen, !card.isEmpty {
                    BackgroundCardView(card: seeded, hover: hover)
                        .onHover { hover.card($0) }
                        .onDisappear { hover.card(false) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(EdgeInsets(top: -scale(Space.base), leading: -scale(Space.base), bottom: -scale(Space.base),
                                            trailing: SidebarRowLayout.trailingSlot(scale) + scale(Space.tight)))
                }
                #endif
            }
    }
}

private struct OpensBackgroundCard: ViewModifier {
    let slot: CGFloat?
    @Environment(\.backgroundCardHover) private var hover

    func body(content: Content) -> some View {
        content.frame(width: slot, height: slot).contentShape(Rectangle()).onHover { hover?.mark($0) }
    }
}

/// The signal card's hover and anchor, as `BackgroundCardOverlay` holds the background card's.
private struct SignalCardOverlay: ViewModifier {
    let card: (() -> SignalCard?)?
    let source: RowSelection
    let activate: () -> Void
    let commands: [[RowCommand]]
    @Environment(\.backgroundCardPresenter) private var presenter
    @Environment(\.interfaceScale) private var scale
    #if DEBUG
    @Environment(\.seededHover) private var seededHover
    #endif
    @State private var own = BackgroundCardHover()

    private var hover: BackgroundCardHover {
        #if DEBUG
        if let hover = seededHover?.signalCard { return hover }
        #endif
        return own
    }

    func body(content: Content) -> some View {
        content
            .environment(\.signalCardHover, card == nil ? nil : hover)
            .background {
                if let presenter, card != nil {
                    BackgroundCardAnchor(source: source, presenter: presenter, hover: hover,
                                         activate: activate, commands: commands, kind: .signal)
                }
            }
            .overlay(alignment: .topLeading) {
                // As the background card's: standalone debug fixtures draw the card here, after the avatar, from the
                // row's top to the pill's trailing edge.
                #if DEBUG
                if presenter == nil, hover.isOpen, let card {
                    SignalCardFallback(card: card, hover: hover)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(EdgeInsets(top: -scale(Space.base),
                                            leading: AvatarGroupView.columnWidth(scale) + scale(Space.tight),
                                            bottom: -scale(Space.base), trailing: -SidebarRowLayout.trailingInset(scale)))
                }
                #endif
            }
    }
}

#if DEBUG
/// Reads the card only while it is open, so a row with a closed card observes nothing of it.
private struct SignalCardFallback: View {
    let card: () -> SignalCard?
    let hover: BackgroundCardHover

    var body: some View {
        if let card = card() {
            SignalCardView(card: card)
                .onHover { hover.card($0) }
                .onDisappear { hover.card(false) }
        }
    }
}
#endif

private struct OpensSignalCard: ViewModifier {
    let square: CGFloat
    @Environment(\.signalCardHover) private var hover

    func body(content: Content) -> some View {
        content.frame(width: square, height: square).contentShape(Rectangle()).onHover { hover?.mark($0) }
    }
}
