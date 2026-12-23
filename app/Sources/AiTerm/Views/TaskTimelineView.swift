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

    /// How many of the spans under one bar its tooltip names before it counts the rest.
    static let namedSpans = 12

    @MainActor func help(_ bar: TaskLanes.Bar) -> String {
        var lines = bar.spans.prefix(Self.namedSpans).map {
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

/// The drawing and the native pointer tracker share the same top-left origin.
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
    /// The lanes' height, without the axis.
    let height: CGFloat
    /// A lane, the axis and the line under it are each this tall.
    let rowHeight: CGFloat
    private let markHeight: CGFloat
    private let projection: TaskLanes.Projection

    init(chart: TimelineChart, width: CGFloat, scale: InterfaceScale) {
        let lanes = chart.lanes.lanes
        let font = Typography.label.scaled(by: scale).nsFont
        let label = lanes.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let inset = ceil(label) + scale(Space.gap)
        leading = inset
        self.width = max(0, width - inset)
        rowHeight = scale(Size.control)
        markHeight = scale(Size.trailingGlyph)
        let h = CGFloat(lanes.count) * rowHeight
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

    /// What you did stands taller than what ran.
    func height(of lane: TaskLanes.Lane, _ mark: CGFloat) -> CGFloat { lane == .input ? mark * Space.block / Size.trailingGlyph : mark }

    func hit(at point: CGPoint) -> TimelineChart.Hit? {
        guard point.y >= 0, point.y < height else { return nil }
        let index = Int(point.y / rowHeight), row = rows[index], y = point.y - CGFloat(index) * rowHeight
        if point.x < leading { return .name(row.lane) }
        if abs(y - rowHeight / 2) <= height(of: row.lane, markHeight) / 2,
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

/// Tracks even when another app has focus, without intercepting the pane's clicks or help.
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
/// axis, and a bottom line for the key or what the pointer is over.
struct TaskTimelineView: View {
    let chart: TimelineChart
    let snapshot: Bool
    /// A snapshot's pointer, in the plot's coordinates; nil follows the real one.
    var pointer: CGPoint? = nil
    /// The height it has: with less than it asks for the lanes scroll, and the time and what the pointer is over stay in
    /// sight under them.
    var most: CGFloat = .infinity
    @Environment(\.interfaceScale) private var scale
    @State private var selection: TimelineChart.Hit?
    @State private var scrub: TimelinePlot.Scrub?

    static func height(_ lanes: TaskLanes, scale: InterfaceScale) -> CGFloat {
        CGFloat(lanes.lanes.count + 2) * scale(Size.control) + Hairline.thickness
    }

    var body: some View {
        GeometryReader { space in
            let layout = TimelinePlot(chart: chart, width: space.size.width, scale: scale)
            let hit = pointer.map { layout.hit(at: $0) } ?? selection
            let line = pointer.map { layout.scrub(at: $0) } ?? scrub
            VStack(alignment: .leading, spacing: 0) {
                if layout.height > room + 0.5, !snapshot {
                    ScrollView(.vertical) { lanes(layout, hit: hit, line: line) }.frame(height: room)
                } else { lanes(layout, hit: hit, line: line) }
                axis(layout, line: line)
                Hairline()
                readout(hit)
            }
        }
        .frame(height: snapshot ? Self.height(chart.lanes, scale: scale) : min(Self.height(chart.lanes, scale: scale), room + foot))
        .onChange(of: chart.lanes) { clear() }
        .onChange(of: chart.axis) { clear() }
        .onChange(of: scale) { clear() }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in clear() }
        .accessibilityElement(children: .combine)
    }

    /// The axis, the rule and the line under it.
    private var foot: CGFloat { 2 * scale(Size.control) + Hairline.thickness }
    /// What the lanes have; one at least, and in a lower list all of it scrolls.
    private var room: CGFloat { max(most - foot, scale(Size.control)) }

    private func clear() { selection = nil; scrub = nil }

    /// Something waits on you now.
    private var asks: Bool { chart.lanes.spans.contains { $0.lane == .waiting && $0.endedAt == nil } }

    private func lanes(_ layout: TimelinePlot, hit: TimelineChart.Hit?, line: TimelinePlot.Scrub?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(layout.rows, id: \.lane) { row in
                let waits = row.lane == .waiting && asks, hot = hit == .name(row.lane) || row.bars.contains { hit == .mark($0) }
                HStack(spacing: 0) {
                    Text(row.lane.label).font(waits ? Typography.label : Typography.caption)
                        .foregroundStyle(waits ? Palette.amber : hot ? Palette.text : Palette.muted)
                        .lineLimit(1).frame(width: layout.leading, alignment: .leading)
                    ZStack(alignment: .leading) {
                        Hairline()
                        ForEach(Array(row.bars.enumerated()), id: \.offset) { _, bar in
                            let shape = RoundedRectangle(cornerRadius: min(Space.hairline, bar.width / 2))
                            shape.fill(row.lane.ink)
                                .frame(width: bar.width, height: layout.height(of: row.lane, scale(Size.trailingGlyph)))
                                .overlay { if hit == .mark(bar) { shape.stroke(Palette.text, lineWidth: Hairline.thickness) } }
                                .help(Text(verbatim: chart.help(bar)))
                                .offset(x: bar.x)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: layout.rowHeight)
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
        func width(_ text: String, _ style: TypeStyle) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: style.tabular.scaled(by: scale).nsFont]).width)
        }
        let ends = Typography.help
        let moment = line.map { chart.moment($0.reading) }
        let wide = moment.map { width($0, ends) } ?? 0
        let x = line.map { min(max($0.x - layout.leading - wide / 2, 0), max(0, layout.width - wide)) } ?? 0
        let hidesStart = moment != nil && x < width(chart.start, ends) + scale(Space.base)
        let hidesEnd = moment != nil && x + wide > layout.width - width(chart.end, ends) - scale(Space.base)
        return HStack(spacing: scale(Space.tight)) {
            Text(chart.start).opacity(hidesStart ? 0 : 1)
            Spacer(minLength: 0)
            Text(chart.end).opacity(hidesEnd ? 0 : 1)
        }
        .overlay(alignment: .leading) {
            if let moment { Text(verbatim: moment).foregroundStyle(Palette.text).fixedSize().offset(x: x) }
        }
        .font(ends.tabular).foregroundStyle(Palette.muted).lineLimit(1)
        .padding(.leading, layout.leading)
        .frame(height: layout.rowHeight)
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

    /// The key or what the pointer is over.
    private func readout(_ hit: TimelineChart.Hit?) -> some View {
        HStack(spacing: scale(Space.tight)) {
            if let hit {
                let detail = chart.detail(hit)
                Text(verbatim: detail.label).font(Typography.label).foregroundStyle(Palette.text)
                if detail.additional > 0 { Text("+\(detail.additional)").fixedSize() }
                if !detail.time.isEmpty {
                    Spacer(minLength: scale(Space.base))
                    Text(detail.time).font(Typography.caption.tabular).fixedSize()
                }
            } else {
                if !chart.gaps.isEmpty { dottedLine(height: scale(Space.inset)) }
                Text(chart.hint)
            }
        }
        .font(Typography.help.tabular).foregroundStyle(Palette.muted).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: scale(Size.control))
    }
}
