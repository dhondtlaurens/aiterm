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
    private let time: DateFormatter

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
        guard !lanes.spans.isEmpty, let first = axis.first?.from, let last = axis.last?.to else {
            start = ""; end = ""; elapsed = nil
            return
        }
        let from = Date(timeIntervalSince1970: first), to = Date(timeIntervalSince1970: last)
        let live = lanes.spans.contains { $0.endedAt == nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: now)).day ?? 0
        let date = days >= 7 ? "d MMM " : days > 0 ? "EEE " : ""
        formatter.dateFormat = date + "HH:mm"
        start = formatter.string(from: from)
        if live {
            formatter.dateFormat = "EEE"
            end = days > 0 ? formatter.string(from: to) + " · now" : "now"
        } else {
            end = formatter.string(from: to)
        }
        formatter.dateFormat = "HH:mm"
        elapsed = (last - first < 60 ? "<1m" : SidebarModel.elapsed(last - first)) + " elapsed"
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

    let rows: [Row]
    let breaks: [Break]
    let leading: CGFloat
    private let pitch: CGFloat
    let height: CGFloat
    private let rowHeight: CGFloat
    private let markHeight: CGFloat

    init(chart: TimelineChart, width: CGFloat, scale: InterfaceScale) {
        let lanes = chart.lanes.lanes
        let font = Typography.help.scaled(by: scale).nsFont
        let label = lanes.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let inset = ceil(label) + scale(Space.base)
        leading = inset
        rowHeight = scale(Size.chip)
        markHeight = scale(Size.trailingGlyph)
        pitch = rowHeight + scale(Space.tight)
        let h = CGFloat(lanes.count) * pitch - scale(Space.tight)
        height = h
        let projection = TaskLanes.Projection(chart.axis, width: max(0, width - inset), squeezed: scale(Space.gap))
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
}

/// The panel never becomes key. Track even when another app has focus without intercepting the card's clicks or help.
final class TimelineTrackingView: NSView {
    var plot: TimelinePlot?
    var selection: Binding<TimelineChart.Hit?>?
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
        let hit = visibleRect.contains(point) ? plot?.hit(at: point) : nil
        if selection?.wrappedValue != hit { selection?.wrappedValue = hit }
    }
    override func mouseExited(with event: NSEvent) { selection?.wrappedValue = nil }
}

private struct TimelineTracking: NSViewRepresentable {
    let plot: TimelinePlot
    @Binding var selection: TimelineChart.Hit?
    func makeNSView(context: Context) -> TimelineTrackingView { TimelineTrackingView() }
    func updateNSView(_ view: TimelineTrackingView, context: Context) {
        view.plot = plot
        view.selection = $selection
    }
}

/// A lane per kind of work over a shared time axis. Only the lanes and axis scroll, keeping the readout visible.
struct TaskTimelineView: View {
    let chart: TimelineChart
    let visible: Int
    let snapshot: Bool
    @Environment(\.interfaceScale) private var scale
    @State private var selection: TimelineChart.Hit?

    static func rows(_ lanes: TaskLanes) -> Int { lanes.spans.isEmpty ? 1 : lanes.lanes.count + 2 }

    var body: some View {
        if chart.lanes.spans.isEmpty {
            HelpText("Nothing has run yet.", fixedVerticalSize: false).frame(height: scale(Size.chip))
        } else {
            VStack(alignment: .leading, spacing: scale(Space.tight)) {
                if visible < Self.rows(chart.lanes) && !snapshot {
                    ScrollView(.vertical) { plot }
                        .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, _ in selection = nil }
                } else { plot }
                readout
            }
            .onChange(of: chart.lanes) { selection = nil }
            .onChange(of: chart.axis) { selection = nil }
            .onChange(of: scale) { selection = nil }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in selection = nil }
        }
    }

    private var plot: some View {
        GeometryReader { space in
            let layout = TimelinePlot(chart: chart, width: space.size.width, scale: scale)
            VStack(alignment: .leading, spacing: scale(Space.tight)) {
                ForEach(layout.rows, id: \.lane) { row in
                    HStack(spacing: 0) {
                        Text(row.lane.label).font(Typography.help)
                            .foregroundStyle(selection == .name(row.lane) ? Palette.text : Palette.muted)
                            .lineLimit(1).frame(width: layout.leading, alignment: .leading)
                        ZStack(alignment: .leading) {
                            ForEach(Array(row.bars.enumerated()), id: \.offset) { _, bar in
                                let shape = RoundedRectangle(cornerRadius: min(Space.hairline, bar.width / 2))
                                shape.fill(row.lane.ink)
                                    .frame(width: bar.width, height: scale(Size.trailingGlyph))
                                    .overlay { if selection == .mark(bar) { shape.stroke(Palette.text, lineWidth: Hairline.thickness) } }
                                    .help(Text(verbatim: chart.help(bar)))
                                    .offset(x: bar.x)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: scale(Size.chip))
                }
                HStack(spacing: scale(Space.tight)) {
                    Text(chart.start)
                    Spacer(minLength: 0)
                    Text(chart.end)
                }
                .font(Typography.help.tabular).foregroundStyle(Palette.muted).lineLimit(1)
                .padding(.leading, layout.leading)
                .frame(height: scale(Size.chip))
            }
            .background(alignment: .topLeading) {
                ForEach(Array(layout.breaks.enumerated()), id: \.offset) { _, gap in
                    dottedLine(height: layout.height, highlighted: selection == .gap(gap.stretch))
                        .offset(x: gap.rect.midX - Hairline.thickness / 2)
                }
            }
            .overlay {
                if !snapshot { TimelineTracking(plot: layout, selection: $selection) }
            }
        }
        .frame(height: CGFloat(chart.lanes.lanes.count) * (scale(Size.chip) + scale(Space.tight)) + scale(Size.chip))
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

    private var readout: some View {
        HStack(spacing: scale(Space.tight)) {
            if let selection {
                let detail = chart.detail(selection)
                Text(verbatim: detail.label).foregroundStyle(Palette.text)
                if detail.additional > 0 { Text("+\(detail.additional)").fixedSize() }
                if !detail.time.isEmpty {
                    Spacer(minLength: 0)
                    Text(detail.time).fixedSize()
                }
            } else {
                if !chart.gaps.isEmpty {
                    dottedLine(height: scale(Space.gap)).padding(.horizontal, scale(Space.tight))
                }
                Text(chart.hint)
            }
        }
        .font(Typography.help.tabular).foregroundStyle(Palette.muted).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: scale(Size.chip))
        .overlay(alignment: .top) { Hairline().offset(y: -scale(Space.tight) / 2) }
    }
}
