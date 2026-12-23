import SwiftUI
import AiTermUI
import AiTermCore

/// The open row's tabs, on the words edge under its header: Now, History and Timeline, the one in front underlined on
/// the header's rule, and how far back the history goes. A terminal keeps no history and has none.
struct RowPaneTabs: View {
    let card: BackgroundCard
    let activity: RowActivity
    @Environment(\.interfaceScale) private var scale
    @Environment(\.footerClock) private var clock
    /// The keyboard is on the tabs, as `TabBar` tells it.
    @State private var ringed = false

    var body: some View {
        if !card.tabs.isEmpty {
            HStack(spacing: scale(Space.section)) {
                HStack(spacing: scale(Space.section)) {
                    ForEach(card.tabs, id: \.self) { tab in
                        let on = tab == activity.tab
                        Button(tab.label) { activity.select(tab); ringed = false }
                            .fixedSize()
                            .buttonStyle(PaneTabStyle(selected: on))
                            .padding(.horizontal, scale(Space.tight))
                            .focusRing(on && ringed, cornerRadius: scale(Radius.chip))
                            .padding(.horizontal, -scale(Space.tight))
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .tabKeys(card.tabs, selection: Binding(get: { activity.tab }, set: { activity.select($0) }), ringed: $ringed)
                .accessibilityElement(children: .contain)
                Spacer(minLength: 0)
                if activity.tab == .timeline, let lanes = card.timeline?.lanes {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        let chart = TimelineChart(lanes: lanes, now: clock?.now ?? context.date, calendar: clock?.calendar ?? .autoupdatingCurrent)
                        // The tabs keep their names: the time gives up its word first, then its place.
                        ViewThatFits(in: .horizontal) {
                            if let elapsed = chart.elapsed {
                                age(elapsed + " elapsed")
                                age(elapsed)
                            }
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                } else { CardTime(running: card.timeline?.startedAt) }
            }
            .padding(.leading, RowPaneLayout.words(scale)).padding(.trailing, scale(Space.base) + scale(Space.inset))
        }
    }

    private func age(_ words: String) -> some View {
        Text(words).font(Typography.caption.tabular).foregroundStyle(Palette.muted).lineLimit(1)
    }
}

/// Where the open row's pane puts things, from the row's own edge: on the closed row's columns, so opening it moves
/// nothing.
enum RowPaneLayout {
    /// The avatars' leading edge: the row's indent and its padding.
    static func marks(_ scale: InterfaceScale) -> CGFloat { scale(Space.section) + scale(Space.base) }
    /// Where the title starts.
    static func words(_ scale: InterfaceScale) -> CGFloat { marks(scale) + AvatarGroupView.columnWidth(scale) + scale(Space.inset) }
    /// A mark in a card, which is smaller than an avatar, under the middle of one.
    static func markInset(_ scale: InterfaceScale) -> CGFloat { (scale(Size.avatar) - scale(Size.vendorMark)) / 2 }
}

private struct PaneTabStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.interfaceScale) private var scale
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.body)
            .foregroundStyle((selected || hovered) && !configuration.isPressed ? Palette.text : Palette.muted)
            .frame(height: scale(Size.control) + scale(Space.base))
            .overlay(alignment: .bottom) { if selected { Rectangle().fill(Palette.text).frame(height: Size.tabIndicator) } }
            .contentShape(Rectangle().inset(by: -scale(Space.base)))
            .onHover { hovered = $0 }
    }
}

/// What the open row's pane holds under its header: the tab's cards. A pane taller than the list has room for scrolls
/// them under a question that waits on you.
struct RowPaneDeck: View {
    let card: BackgroundCard
    let activity: RowActivity
    /// The height it has at most, under the header.
    var available: CGFloat = .infinity
    /// A drawing's pointer over the Timeline's plot, in the plot's coordinates.
    var timelinePointer: CGPoint? = nil
    @Environment(\.interfaceScale) private var scale
    @Environment(\.footerClock) private var clock
    @Environment(\.motionStill) private var motionStill
    @State private var content: CGFloat = 0
    @State private var room: CGFloat = 0
    @State private var asking: CGFloat = 0

    /// A question stays in sight while it leaves the rest three lines; a longer one, or one in a low list, scrolls along,
    /// so that all can be read.
    private var pins: Bool { asking + scale(Space.gap) + Self.leastHeight(scale) <= available }

    /// Three lines and what stands around them.
    static func leastHeight(_ scale: InterfaceScale) -> CGFloat { scale(Space.gap) + 3 * scale(Size.control) + scale(Space.base) }

    var body: some View {
        VStack(alignment: .leading, spacing: scale(Space.gap)) {
            if asks, pins { question }
            HeightLimit(shrinks: true) {
                // A drawing cannot hold a native scroll view; what does not fit it is cut at the foot.
                if content > room + 0.5, motionStill != .snapshot { ScrollView(.vertical) { cards } } else { cards }
            }
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        }
        .padding(.top, scale(Space.gap)).padding([.horizontal, .bottom], scale(Space.base))
        .surface(.sheet)
        .accessibilityElement(children: .contain)
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: scale(Space.gap)) {
            if asks, !pins { question }
            switch activity.tab {
            case .history where card.timeline != nil: history
            case .timeline where card.timeline != nil: timeline
            default: now
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { content = $0 }
    }

    /// What waits on you, over the rest: the question Now begins with, or the latest stop while it asks.
    private var question: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch activity.tab {
            case .history:
                if let latest = card.timeline.flatMap({ TaskHistoryGroup.groups($0, toggled: activity.toggledStops).first }), latest.asks {
                    historyGroup(latest)
                }
            case .timeline: EmptyView()
            case .now:
                if let reason = card.reason {
                    PaneGroup(title: TaskStatus.needsInput.label, waits: true) {
                        PaneLine(mark: VendorMark(agent: reason.agent, size: scale(Size.vendorMark))) {
                            PaneWords(reason.text, style: Typography.bodyWaiting, lines: nil)
                        }
                        .help(Text(verbatim: reason.text))
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { asking = $0 }
    }

    private var asks: Bool {
        switch activity.tab {
        case .now: card.reason != nil
        case .history: card.timeline.map { TaskHistoryGroup.groups($0, toggled: activity.toggledStops).first?.asks == true } ?? false
        case .timeline: false
        }
    }

    // -- Now ----------------------------------------------------------------------------
    @ViewBuilder private var now: some View {
        let groups = card.groups(unfolded: activity.unfolded)
        if groups.isEmpty, card.reason == nil { EmptyPane("Nothing runs in the background.") }
        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
            if let title = group.title {
                PaneGroup(title: title, agents: group.agents, since: group.since, folds: group.folds.map { fold in { activity.toggle(fold) } }) {
                    ForEach(Array(group.rows.enumerated()), id: \.offset) { index, row in
                        if case .job(let job) = row, job.isStoppedRound, index > 0,
                           case .job(let before) = group.rows[index - 1], !before.isStoppedRound {
                            Hairline().padding(.leading, RowPaneLayout.markInset(scale)).padding(.top, scale(Space.tight)).padding(.bottom, scale(Space.tight))
                        }
                        BackgroundCardRow(row: row, small: group.folds == .servers) { activity.toggle($0) }
                    }
                }
            } else {
                // Work that is over, on the pane itself.
                ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                    BackgroundCardRow(row: row, small: true) { activity.toggle($0) }
                }
                .modifier(PaneColumns())
            }
        }
    }

    // -- History ------------------------------------------------------------------------
    @ViewBuilder private var history: some View {
        if let timeline = card.timeline {
            ForEach(TaskHistoryGroup.groups(timeline, toggled: activity.toggledStops).drop(while: \.asks)) { historyGroup($0) }
        }
    }

    private func historyGroup(_ group: TaskHistoryGroup) -> some View {
        PaneGroup(title: group.title, waits: group.asks) {
            TaskHistoryLines(rows: group.rows, latest: group.isLatest) { activity.toggle(stop: $0) }
        }
    }

    // -- Timeline -----------------------------------------------------------------------
    @ViewBuilder private var timeline: some View {
        if let lanes = card.timeline?.lanes, !lanes.spans.isEmpty {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                TaskTimelineView(chart: TimelineChart(lanes: lanes, now: clock?.now ?? context.date, calendar: clock?.calendar ?? .autoupdatingCurrent),
                                 snapshot: motionStill == .snapshot, pointer: timelinePointer,
                                 most: available - scale(Space.gap) - scale(Space.inset) - scale(Space.base))
            }
            .padding(.top, scale(Space.inset))
            .padding(.leading, RowPaneLayout.markInset(scale))
            .modifier(PaneColumns())
            .raisedCard()
        } else { EmptyPane("Nothing has run yet.") }
    }
}

/// Puts what a card holds on the row's columns: its marks under the avatars, its words under the title.
private struct PaneColumns: ViewModifier {
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        content.padding(.leading, RowPaneLayout.marks(scale) - scale(Space.base)).padding(.trailing, scale(Space.inset))
    }
}

private struct EmptyPane: View {
    let line: String
    @Environment(\.interfaceScale) private var scale

    init(_ line: String) { self.line = line }

    var body: some View {
        EmptyState(line)
            .padding(.vertical, scale(Space.block)).padding(.leading, RowPaneLayout.markInset(scale))
            .modifier(PaneColumns())
            .raisedCard()
    }
}

/// A card under its name. One that `folds` puts its lines away again on a click on that name; one that `waits` on you is
/// amber.
private struct PaneGroup<Lines: View>: View {
    let title: String?
    var waits = false
    var agents: AvatarGroup? = nil
    var since: Double? = nil
    var folds: (() -> Void)? = nil
    @ViewBuilder let lines: () -> Lines
    @Environment(\.interfaceScale) private var scale

    init(title: String?, waits: Bool = false, agents: AvatarGroup? = nil, since: Double? = nil, folds: (() -> Void)? = nil,
         @ViewBuilder lines: @escaping () -> Lines) {
        self.title = title; self.waits = waits; self.agents = agents; self.since = since; self.folds = folds; self.lines = lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: scale(Space.snug)) {
            if let title {
                let heading = HStack(spacing: scale(Space.base)) {
                    Text(title).font(Typography.section).foregroundStyle(waits ? Palette.amber : Palette.muted).lineLimit(1)
                    Spacer(minLength: 0)
                    if let agents { AvatarGroupView(group: agents, markSize: Size.vendorMark, alignment: .trailing) }
                    CardTime(since: since, style: Typography.help)
                    if folds != nil { PaneChevron(open: true) }
                }
                .frame(height: scale(Size.chip))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if let folds { Button(action: folds) { heading }.buttonStyle(PaneFoldStyle()).help("Fold") } else { heading }
            }
            VStack(alignment: .leading, spacing: 0, content: lines)
                .modifier(PaneColumns())
                .padding(.vertical, scale(Space.snug))
                .raisedCard(waits: waits)
        }
    }
}

/// A line that folds or unfolds: the chevron points right while something is put away behind it.
struct PaneChevron: View {
    let open: Bool

    var body: some View {
        Image(systemName: open ? "chevron.down" : "chevron.right").font(Typography.micro).foregroundStyle(Palette.muted)
            .accessibilityHidden(true)
    }
}

/// The wash of a line in the pane that folds, past its words at each side.
struct PaneFoldStyle: ButtonStyle {
    @Environment(\.interfaceScale) private var scale
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: scale(Radius.chip))
                    .fill(configuration.isPressed ? Palette.selected : hovered ? Palette.rowHover : .clear)
                    .padding(.horizontal, -scale(Space.tight))
            }
            .onHover { hovered = $0 }
    }
}

/// A line of a card: its mark in the avatars' column, its words under the title, what qualifies it at the end.
private struct PaneLine<Mark: View, Content: View>: View {
    let mark: Mark
    @ViewBuilder let content: () -> Content
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        HStack(spacing: scale(Space.inset)) {
            mark.padding(.leading, RowPaneLayout.markInset(scale))
                .frame(width: AvatarGroupView.columnWidth(scale), alignment: .leading)
            HStack(spacing: scale(Space.base), content: content).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, scale(Space.snug))
        .frame(minHeight: scale(Size.control))
    }
}

/// A line's words. They wrap to two lines before they are cut, a question to as many as it needs.
private struct PaneWords: View {
    let text: String
    var style = Typography.body
    var lines: Int? = 2

    init(_ text: String, style: TypeStyle = Typography.body, lines: Int? = 2) { self.text = text; self.style = style; self.lines = lines }

    var body: some View {
        Text(verbatim: text).font(style).lineLimit(lines).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One row of Now. `small` lines are the many that were left running, and work that is over.
private struct BackgroundCardRow: View {
    let row: BackgroundCard.Row
    let small: Bool
    let toggle: (BackgroundCard.Fold) -> Void
    @Environment(\.interfaceScale) private var scale

    /// How many ports the folded servers name before counting the rest.
    private static let namedPorts = 2

    var body: some View {
        switch row {
        case .job(let job): jobLine(job)
        case .servers(let count, let ports, let startedAt):
            folding(.servers, help: "Show each server") {
                PaneLine(mark: mark(.shell)) {
                    PaneWords("\(count) servers", style: Typography.caption)
                    HStack(spacing: scale(Space.tight)) {
                        ForEach(ports.prefix(Self.namedPorts), id: \.self) { CardChip(text: ":\($0)").fixedSize() }
                        if ports.count > Self.namedPorts { CardChip(text: "+\(ports.count - Self.namedPorts)").fixedSize() }
                    }
                    // The column the ports' own times stand in once unfolded.
                    CardTime(running: startedAt).frame(minWidth: scale(Size.row) + scale(Space.tight), alignment: .trailing)
                    PaneChevron(open: false)
                }
            }
        case .teammates(let count, let since):
            folding(.teammates, help: "Show each teammate") {
                PaneLine(mark: mark(AgentKind.defaultAgent.session)) {
                    PaneWords(BackgroundCard.teammates(count), style: Typography.caption).foregroundStyle(Palette.muted)
                    CardTime(since: since, style: Typography.help)
                }
            }
        }
    }

    private func mark(_ agent: SessionAgent) -> VendorMark { VendorMark(agent: agent, size: scale(Size.vendorMark)) }

    private func jobLine(_ job: BackgroundJob) -> some View {
        let line = BackgroundCard.line(job), over = job.idle || job.isStoppedRound
        let style = small || over ? Typography.caption : Typography.body
        return PaneLine(mark: leading(job)) {
            if let kind = line.kind { Text(kind).font(style).fixedSize() }
            if line.isCommand {
                CardChip(text: line.text, font: Typography.mono).frame(maxWidth: .infinity, alignment: .leading)
            } else { PaneWords(line.text, style: style, lines: small ? 1 : 2) }
            if !job.isStoppedRound, !job.reviewers.isEmpty { reviewers(job) }
            if let port = job.port { CardChip(text: ":\(port)").fixedSize() }
            if job.idle { CardTime(since: job.idleSince, style: Typography.help) } else {
                CardTime(running: job.startedAt)
                    // The ports of the servers stand under each other whatever their times say.
                    .frame(minWidth: small && job.port != nil ? scale(Size.row) + scale(Space.tight) : nil, alignment: .trailing)
            }
        }
        .foregroundStyle(over ? Palette.muted : Palette.text)
        .help(line.help)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func leading(_ job: BackgroundJob) -> some View {
        if job.isStoppedRound { reviewers(job) } else {
            mark(BackgroundCard.mark(job)).overlay(alignment: .bottomTrailing) {
                if job.idle { IdleCorner().offset(x: scale(Space.hairline), y: scale(Space.hairline)) }
            }
        }
    }

    private func reviewers(_ job: BackgroundJob) -> some View {
        AvatarGroupView(group: SidebarModel.avatars(of: job.reviewers), markSize: Size.vendorMark,
                        alignment: job.isStoppedRound ? .leading : .trailing)
    }

    private func folding<Content: View>(_ fold: BackgroundCard.Fold, help: String, @ViewBuilder _ label: () -> Content) -> some View {
        Button { toggle(fold) } label: { label() }.buttonStyle(PaneFoldStyle()).help(help)
    }
}

/// A line's time in the muted ink with tabular digits: how long it has run or took, when it was, or since when it is over.
/// Nothing while unknown.
struct CardTime: View {
    private enum Shows { case running, since, at, took(Double) }
    private let at: Double?, shows: Shows, style: TypeStyle
    var ink = Palette.muted
    @Environment(\.footerClock) private var clock

    init(running since: Double?) { at = since; shows = .running; style = Typography.caption }
    init(since: Double?, style: TypeStyle = Typography.caption) { at = since; shows = .since; self.style = style }
    init(at: Double, style: TypeStyle = Typography.caption, ink: Color = Palette.muted) { self.at = at; shows = .at; self.style = style; self.ink = ink }
    init(took seconds: Double) { at = 0; shows = .took(seconds); style = Typography.caption }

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
        Text(words).font(style.tabular).foregroundStyle(ink).lineLimit(1).fixedSize()
    }
}

/// A port, a count or a raw command in a line of the pane: the secondary ink on the badge wash, `Size.chip` tall,
/// `Space.tight` inside, `Radius.chip`; a command in `Typography.mono` shrinks to the line and cuts at the end, never
/// recased.
struct CardChip: View {
    let text: String
    var font = Typography.help.tabular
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

/// Keeps its one view within `limit`, and, when it `shrinks`, within the height it is offered: the view gets that
/// height to lay itself out in, where a scroll view inside takes up the loss.
struct HeightLimit: Layout {
    var limit: CGFloat = .infinity
    var shrinks = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let whole = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let most = min(limit, shrinks ? proposal.height ?? .infinity : .infinity)
        return whole.height > most ? CGSize(width: whole.width, height: max(0, most)) : whole
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
