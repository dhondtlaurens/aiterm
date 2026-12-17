import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

/// One reading of the clock for the Timeline header, axis, marks and details.
struct TimelineChart {
    let lanes: TaskLanes
    let now: Double
    let axis: [TaskLanes.Stretch]
    let gaps: [TaskLanes.Stretch]
    let start: String
    let end: String
    let elapsed: String?
    /// Whether anything still goes on, so the axis ends at now.
    let live: Bool
    private let time: DateFormatter
    /// The start label's format, for a moment read off the plot.
    private let stamp: DateFormatter

    init(lanes: TaskLanes, now: Date, calendar: Calendar) {
        self.lanes = lanes
        self.now = now.timeIntervalSince1970
        axis = lanes.axis(now: now.timeIntervalSince1970)
        gaps = axis.filter(\.quiet)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        time = formatter
        let stamp = DateFormatter()
        stamp.locale = formatter.locale
        stamp.calendar = calendar
        stamp.timeZone = calendar.timeZone
        stamp.dateFormat = "HH:mm"
        self.stamp = stamp
        let live = lanes.spans.contains { $0.endedAt == nil }
        self.live = live
        guard !lanes.spans.isEmpty, let first = axis.first?.from, let last = axis.last?.to else {
            start = ""; end = ""; elapsed = nil
            return
        }
        let from = Date(timeIntervalSince1970: first), to = Date(timeIntervalSince1970: last)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: now)).day ?? 0
        let date = days >= 7 ? "d MMM " : days > 0 ? "EEE " : ""
        stamp.dateFormat = date + "HH:mm"
        start = stamp.string(from: from)
        if live {
            formatter.dateFormat = "EEE"
            end = days > 0 ? formatter.string(from: to) + " · now" : "now"
        } else {
            end = stamp.string(from: to)
        }
        formatter.dateFormat = "HH:mm"
        elapsed = (last - first < 60 ? "<1m" : SidebarModel.elapsed(last - first)) + " elapsed"
    }

    /// The time under the scrubbing line, on the axis: as the start label writes it, the end label's words in the last
    /// half minute of a span that goes on, and a squeezed gap's range.
    func moment(_ reading: TaskLanes.Projection.Reading) -> String {
        switch reading {
        case .quiet(let gap): return range(gap.from, gap.to)
        case .time(let at):
            if live, let last = axis.last?.to, at >= last - 30 { return end }
            return stamp.string(from: Date(timeIntervalSince1970: at))
        }
    }

    var hint: String {
        switch gaps.count {
        case 0: "Hover over a row or bar for details"
        case 1: "1 quiet gap shortened (over 30 min)"
        default: "\(gaps.count) quiet gaps shortened (over 30 min each)"
        }
    }

    enum Hit: Equatable {
        case name(TaskLanes.Lane)
        case mark(TaskLanes.Bar)
        case gap(TaskLanes.Stretch)
    }

    struct Detail: Equatable {
        let label: String
        var time: String = ""
        var additional = 0
    }

    private func range(_ start: Double, _ end: Double?) -> String {
        let from = time.string(from: Date(timeIntervalSince1970: start))
        guard start != end else { return from }
        return from + "–" + (end.map { time.string(from: Date(timeIntervalSince1970: $0)) } ?? "now")
    }

    func detail(_ hit: Hit) -> Detail {
        switch hit {
        case .name(let lane):
            return Detail(label: lane.explanation)
        case .gap(let gap):
            return Detail(label: SidebarModel.elapsed(gap.to - gap.from) + " quiet", time: range(gap.from, gap.to))
        case .mark(let bar):
            let spans = bar.spans, first = spans[0]
            let end = spans.contains { $0.endedAt == nil } ? nil : spans.compactMap(\.endedAt).max()
            return Detail(label: BackgroundCard.sentence(first.text), time: range(first.at, end), additional: spans.count - 1)
        }
    }

    @MainActor func help(_ bar: TaskLanes.Bar) -> String {
        var lines = bar.spans.prefix(BackgroundCardView.maximumRows).map {
            BackgroundCard.sentence($0.text) + " · " + range($0.at, $0.endedAt)
        }
        if bar.spans.count > lines.count { lines.append("\(bar.spans.count - lines.count) more") }
        return lines.joined(separator: "\n")
    }
}

private extension TaskLanes.Lane {
    var explanation: String {
        switch self {
        case .input: "Prompts you sent and decisions you made"
        case .waiting: "Waiting for your reply or approval"
        case .agents: "Agent turns and background agents"
        case .helpers: "Time that helper tabs were open"
        case .commands: "Shell commands run in the background"
        case .monitors: "Tools watching for changes or output"
        case .other: "Other tools running in the background"
        case .servers: "Background processes listening on a port"
        }
    }

    var ink: Color {
        switch self {
        case .input: Palette.accent
        case .waiting: Palette.amber
        default: Palette.idleRing
        }
    }
}

/// The drawing and the native pointer tracker share the same top-left origin, inside the scroll view.
struct TimelinePlot {
    struct Row {
        let lane: TaskLanes.Lane
        let bars: [TaskLanes.Bar]
    }
    struct Break {
        let stretch: TaskLanes.Stretch
        let rect: CGRect
    }
    /// Where the scrubbing line stands and what it reads there; in a squeezed band it stands on the band's dotted line.
    struct Scrub: Equatable {
        let x: CGFloat
        let reading: TaskLanes.Projection.Reading

        var gap: TaskLanes.Stretch? { if case .quiet(let gap) = reading { gap } else { nil } }
    }

    let rows: [Row]
    let breaks: [Break]
    let leading: CGFloat
    /// The width the bars share, right of the names.
    let width: CGFloat
    private let pitch: CGFloat
    /// The lanes' height, without the axis.
    let height: CGFloat
    private let rowHeight: CGFloat
    private let markHeight: CGFloat
    private let projection: TaskLanes.Projection

    init(chart: TimelineChart, width: CGFloat, scale: InterfaceScale) {
        let lanes = chart.lanes.lanes
        let font = Typography.help.scaled(by: scale).nsFont
        let label = lanes.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let inset = ceil(label) + scale(Space.base)
        leading = inset
        self.width = max(0, width - inset)
        rowHeight = scale(Size.chip)
        markHeight = scale(Size.trailingGlyph)
        pitch = rowHeight + scale(Space.tight)
        let h = CGFloat(lanes.count) * pitch - scale(Space.tight)
        height = h
        let projection = TaskLanes.Projection(chart.axis, width: max(0, width - inset), squeezed: scale(Space.gap))
        self.projection = projection
        rows = lanes.map { lane in
            Row(lane: lane, bars: chart.lanes.bars(lane, on: projection, now: chart.now, minimum: scale(Space.hairline)))
        }
        breaks = chart.gaps.map { gap in
            let start = projection.position(gap.from), end = projection.position(gap.to)
            return Break(stretch: gap, rect: CGRect(x: inset + start, y: 0, width: end - start, height: h))
        }
    }

    func hit(at point: CGPoint) -> TimelineChart.Hit? {
        guard point.y >= 0, point.y < height else { return nil }
        let index = Int(point.y / pitch), row = rows[index], y = point.y - CGFloat(index) * pitch
        if point.x < leading && y < rowHeight { return .name(row.lane) }
        if abs(y - rowHeight / 2) <= markHeight / 2,
           let bar = row.bars.first(where: { point.x >= leading + $0.x && point.x < leading + $0.x + $0.width }) {
            return .mark(bar)
        }
        return breaks.first { $0.rect.contains(point) }.map { .gap($0.stretch) }
    }

    /// The line over the lanes only: none over the names or the axis. The plot's last point is its end, which a
    /// tracker that stops short of the edge could not reach otherwise.
    func scrub(at point: CGPoint) -> Scrub? {
        guard point.y >= 0, point.y < height, point.x >= leading, point.x <= leading + width else { return nil }
        let x = point.x - leading
        // A gap's band, edge to edge, reads as the gap does on hover; elsewhere the plot's last point reads its end.
        if let band = breaks.first(where: { $0.rect.contains(CGPoint(x: point.x, y: $0.rect.midY)) }) {
            return Scrub(x: band.rect.midX, reading: .quiet(band.stretch))
        }
        guard let under = projection.reading(at: x) else { return nil }
        if case .quiet(let gap) = under, let band = breaks.first(where: { $0.stretch == gap }) {
            return Scrub(x: band.rect.midX, reading: under)
        }
        guard x >= width - Hairline.thickness, let end = projection.reading(at: width) else { return Scrub(x: point.x, reading: under) }
        return Scrub(x: point.x, reading: end)
    }
}

/// The panel never becomes key. Track even when another app has focus without intercepting the card's clicks or help.
final class TimelineTrackingView: NSView {
    var plot: TimelinePlot?
    var selection: Binding<TimelineChart.Hit?>?
    var scrub: Binding<TimelinePlot.Scrub?>?
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let inside = visibleRect.contains(point)
        let hit = inside ? plot?.hit(at: point) : nil, line = inside ? plot?.scrub(at: point) : nil
        if selection?.wrappedValue != hit { selection?.wrappedValue = hit }
        if scrub?.wrappedValue != line { scrub?.wrappedValue = line }
    }
    override func mouseExited(with event: NSEvent) {
        selection?.wrappedValue = nil
        scrub?.wrappedValue = nil
    }
}

private struct TimelineTracking: NSViewRepresentable {
    let plot: TimelinePlot
    @Binding var selection: TimelineChart.Hit?
    @Binding var scrub: TimelinePlot.Scrub?
    func makeNSView(context: Context) -> TimelineTrackingView { TimelineTrackingView() }
    func updateNSView(_ view: TimelineTrackingView, context: Context) {
        view.plot = plot
        view.selection = $selection
        view.scrub = $scrub
    }
}

/// A lane per kind of work over a shared time axis, a line that follows the pointer over the lanes with its time on the
/// axis (proposal “Scrubbing the Timeline”, 17 Dec 2026), and a bottom line for the key or what the pointer is over.
/// From three rows only the lanes scroll, and the axis and bottom line stand under them, the bottom line centred
/// between its rule and the card's edge (`footer`). With two rows the lanes and axis scroll together over the bottom
/// line, which then also carries the line's time.
struct TaskTimelineView: View {
    let chart: TimelineChart
    let visible: Int
    /// Whether the axis and bottom line stand under the lanes, with the footer's room.
    var footer = true
    let snapshot: Bool
    /// A snapshot's pointer, in the plot's coordinates; nil follows the real one.
    var pointer: CGPoint? = nil
    @Environment(\.interfaceScale) private var scale
    @State private var selection: TimelineChart.Hit?
    @State private var scrub: TimelinePlot.Scrub?
    /// The lanes' width inside their scroll view: a legacy scroller takes its width from them.
    @State private var viewport: CGFloat?

    static func rows(_ lanes: TaskLanes) -> Int { lanes.spans.isEmpty ? 1 : lanes.lanes.count + 2 }
    /// What the centred bottom line adds to the rows: its rule and `Space.base` over it, where the rows leave
    /// `Space.tight`.
    static func footer(_ scale: InterfaceScale) -> CGFloat { Hairline.thickness + scale(Space.base) }

    var body: some View {
        if chart.lanes.spans.isEmpty {
            HelpText("Nothing has run yet.", fixedVerticalSize: false).frame(height: scale(Size.chip))
        } else {
            GeometryReader { space in
                let scrolls = visible < Self.rows(chart.lanes)
                let width = scrolls && !snapshot ? min(viewport ?? space.size.width, space.size.width) : space.size.width
                let layout = TimelinePlot(chart: chart, width: width, scale: scale)
                let hit = pointer.map { layout.hit(at: $0) } ?? selection
                let line = pointer.map { layout.scrub(at: $0) } ?? scrub
                VStack(alignment: .leading, spacing: scale(Space.tight)) {
                    if footer {
                        scrolling(scrolls) { lanes(layout, hit: hit, line: line) }
                        axis(layout, line: line)
                        VStack(alignment: .leading, spacing: scale(Space.base)) {
                            Hairline()
                            readout(hit, time: nil)
                        }
                    } else {
                        scrolling(scrolls) {
                            VStack(alignment: .leading, spacing: scale(Space.tight)) {
                                lanes(layout, hit: hit, line: line)
                                axis(layout, line: line)
                            }
                        }
                        readout(hit, time: line.map { chart.moment($0.reading) })
                            .overlay(alignment: .top) { Hairline().offset(y: -scale(Space.tight) / 2) }
                    }
                }
            }
            // Its rows' own height, so a drawing that proposes no height still clips what would scroll.
            .frame(height: CGFloat(visible) * scale(Size.chip) + CGFloat(max(0, visible - 1)) * scale(Space.tight)
                   + (footer ? Self.footer(scale) : 0))
            .onChange(of: chart.lanes) { clear() }
            .onChange(of: chart.axis) { clear() }
            .onChange(of: scale) { clear() }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in clear() }
        }
    }

    private func clear() { selection = nil; scrub = nil }

    /// A drawing cannot hold a native scroll view, so it shows the top of what would scroll.
    @ViewBuilder private func scrolling<Content: View>(_ scrolls: Bool, @ViewBuilder content: () -> Content) -> some View {
        if scrolls && !snapshot {
            ScrollView(.vertical) {
                content().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewport = $0 }
            }
                .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, _ in clear() }
        } else if scrolls {
            content().frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
        } else { content() }
    }

    private func lanes(_ layout: TimelinePlot, hit: TimelineChart.Hit?, line: TimelinePlot.Scrub?) -> some View {
        VStack(alignment: .leading, spacing: scale(Space.tight)) {
            ForEach(layout.rows, id: \.lane) { row in
                HStack(spacing: 0) {
                    Text(row.lane.label).font(Typography.help)
                        .foregroundStyle(hit == .name(row.lane) ? Palette.text : Palette.muted)
                        .lineLimit(1).frame(width: layout.leading, alignment: .leading)
                    ZStack(alignment: .leading) {
                        ForEach(Array(row.bars.enumerated()), id: \.offset) { _, bar in
                            let shape = RoundedRectangle(cornerRadius: min(Space.hairline, bar.width / 2))
                            shape.fill(row.lane.ink)
                                .frame(width: bar.width, height: scale(Size.trailingGlyph))
                                .overlay { if hit == .mark(bar) { shape.stroke(Palette.text, lineWidth: Hairline.thickness) } }
                                .help(Text(verbatim: chart.help(bar)))
                                .offset(x: bar.x)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: scale(Size.chip))
            }
        }
        .frame(height: layout.height, alignment: .top)
        .background(alignment: .topLeading) {
            ForEach(Array(layout.breaks.enumerated()), id: \.offset) { _, gap in
                dottedLine(height: layout.height, highlighted: hit == .gap(gap.stretch) || line?.gap == gap.stretch)
                    .offset(x: gap.rect.midX - Hairline.thickness / 2)
            }
        }
        .overlay(alignment: .topLeading) {
            // Over the bars, so a server or a wait that crosses a gap never hides the line snapped onto it.
            if let line {
                Rectangle().fill(Palette.text)
                    .frame(width: Hairline.thickness, height: layout.height)
                    .offset(x: line.x - Hairline.thickness / 2)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if !snapshot { TimelineTracking(plot: layout, selection: $selection, scrub: $scrub) }
        }
    }

    /// The axis's ends, and the time under the line centred on it inside the plot; an end steps aside while it would
    /// come within `Space.base` of that time.
    private func axis(_ layout: TimelinePlot, line: TimelinePlot.Scrub?) -> some View {
        let font = Typography.help.tabular.scaled(by: scale).nsFont
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        let moment = line.map { chart.moment($0.reading) }
        let wide = moment.map(width) ?? 0
        let x = line.map { min(max($0.x - layout.leading - wide / 2, 0), max(0, layout.width - wide)) } ?? 0
        let hidesStart = moment != nil && x < width(chart.start) + scale(Space.base)
        let hidesEnd = moment != nil && x + wide > layout.width - width(chart.end) - scale(Space.base)
        return HStack(spacing: scale(Space.tight)) {
            Text(chart.start).opacity(hidesStart ? 0 : 1)
            Spacer(minLength: 0)
            Text(chart.end).opacity(hidesEnd ? 0 : 1)
        }
        .overlay(alignment: .leading) {
            if let moment { Text(verbatim: moment).foregroundStyle(Palette.text).fixedSize().offset(x: x) }
        }
        .font(Typography.help.tabular).foregroundStyle(Palette.muted).lineLimit(1)
        .padding(.leading, layout.leading)
        .frame(height: scale(Size.chip))
    }

    private func dottedLine(height: CGFloat, highlighted: Bool = false) -> some View {
        Path { path in
            path.move(to: CGPoint(x: Hairline.thickness / 2, y: 0))
            path.addLine(to: CGPoint(x: Hairline.thickness / 2, y: height))
        }
        .stroke(highlighted ? Palette.text : Palette.muted,
                style: StrokeStyle(lineWidth: Hairline.thickness, dash: highlighted ? [] : [Space.hairline, Space.hairline]))
        .frame(width: Hairline.thickness, height: height)
    }

    /// The key or what the pointer is over; `time`, the line's, trails the key where the axis may be out of view.
    private func readout(_ hit: TimelineChart.Hit?, time: String?) -> some View {
        HStack(spacing: scale(Space.tight)) {
            if let hit {
                let detail = chart.detail(hit)
                Text(verbatim: detail.label).foregroundStyle(Palette.text)
                if detail.additional > 0 { Text("+\(detail.additional)").fixedSize() }
                if !detail.time.isEmpty {
                    Spacer(minLength: 0)
                    Text(detail.time).fixedSize()
                }
            } else {
                if !chart.gaps.isEmpty { dottedLine(height: scale(Space.gap)) }
                Text(chart.hint)
                if let time {
                    Spacer(minLength: 0)
                    Text(verbatim: time).foregroundStyle(Palette.text).fixedSize()
                }
            }
        }
        .font(Typography.help.tabular).foregroundStyle(Palette.muted).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: scale(Size.chip))
    }
}
