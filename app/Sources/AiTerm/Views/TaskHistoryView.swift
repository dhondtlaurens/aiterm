import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

/// What the History tab draws, line by line.
enum TaskHistoryRow: Equatable, Identifiable {
    /// A stop; `folded` counts what is under it while that is hidden.
    case stop(TaskTimeline.Stop, folded: Int)
    case item(TaskTimeline.Item, under: String)

    var id: String {
        switch self {
        case .stop(let stop, _): stop.id
        case .item(let item, let stop): stop + "/" + item.id
        }
    }

    /// The stops, latest first, and under each what it set going, in the order it did. The latest shows what is under it
    /// and the ones before fold to their own line, each the other way round once clicked (`toggled`).
    static func rows(_ timeline: TaskTimeline, toggled: Set<String> = []) -> [TaskHistoryRow] {
        let open = timeline.openStop
        return timeline.stops.reversed().flatMap { stop -> [TaskHistoryRow] in
            let unfolded = (stop.id == open) != toggled.contains(stop.id)
            return unfolded ? [.stop(stop, folded: 0)] + stop.items.map { .item($0, under: stop.id) } : [.stop(stop, folded: stop.items.count)]
        }
    }
}

/// The cards the History tab lays its stops on: the latest on one of its own, over those before it. Two stops or fewer
/// share one, which needs no name.
struct TaskHistoryGroup: Equatable, Identifiable {
    let title: String?
    let rows: [TaskHistoryRow]
    /// It holds the latest stop, which is set heavier.
    let isLatest: Bool
    /// The latest stop waits on you.
    let asks: Bool
    var id: Bool { isLatest }

    static func groups(_ timeline: TaskTimeline, toggled: Set<String> = []) -> [TaskHistoryGroup] {
        let rows = TaskHistoryRow.rows(timeline, toggled: toggled)
        guard timeline.stops.count > 2, let latest = timeline.stops.last else {
            return rows.isEmpty ? [] : [TaskHistoryGroup(title: nil, rows: rows, isLatest: false, asks: false)]
        }
        let under = rows.dropFirst().firstIndex { if case .stop = $0 { true } else { false } } ?? rows.endIndex
        let asks = latest.mark == .waiting || latest.items.contains { $0.mark == .waiting }
        return [TaskHistoryGroup(title: "Latest", rows: Array(rows[..<under]), isLatest: true, asks: asks),
                TaskHistoryGroup(title: "Earlier", rows: Array(rows[under...]), isLatest: false, asks: false)]
    }
}

extension TaskTimeline {
    /// The stops in words, latest first: the row's custom content for VoiceOver, which reads it without opening the row.
    func spoken(now: Date, calendar: Calendar) -> String {
        stops.reversed().map { stop in
            let when = SignalCard.when(Date(timeIntervalSince1970: stop.at), now: now, calendar: calendar)
            let what = "\(when), \(BackgroundCard.sentence(stop.text))" + (stop.mark.word.map { ", " + $0 } ?? "")
                + (stop.runningCount > 0 ? ", \(stop.runningCount) running" : "")
            let items = stop.items.map { $0.text + ($0.isMoment && $0.mark != .waiting ? "" : $0.mark.word.map { ", " + $0 } ?? "") }
            return items.isEmpty ? what : what + ": " + items.joined(separator: "; ")
        }.joined(separator: ". ")
    }
}

extension TaskTimeline.Mark {
    var word: String? {
        switch self {
        case .event: nil
        case .done, .succeeded: "done"
        case .waiting: "waiting for input"
        case .running: "running"
        case .failed: "failed"
        case .stopped: "stopped"
        case .ended: "ended"
        }
    }
}

/// A card's lines and the rail down their marks: a stop's work under the words of its stop, its mark a step further in.
struct TaskHistoryLines: View {
    let rows: [TaskHistoryRow]
    var latest = false
    let toggle: (String) -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                TaskHistoryLine(row: row, latest: latest, toggle: toggle)
                    .frame(height: scale(Size.control))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(alignment: .topLeading) { TaskHistoryRail(strokes: TaskHistoryRail.strokes(rows, scale: scale)) }
    }
}

/// One piece of the History rail, in the lines' top-down points: a straight run, or one that turns a rounded corner.
struct TaskHistoryStroke: Equatable {
    var points: [CGPoint]
    var corner: CGFloat = 0
    var ink: StatusLineInk

    var dotted: Bool { ink == .acting }

    func path(height: CGFloat? = nil) -> CGPath {
        // Top-down points, or a layer's bottom-up ones `height` tall.
        let points = height.map { height in self.points.map { CGPoint(x: $0.x, y: height - $0.y) } } ?? self.points
        let path = CGMutablePath()
        path.move(to: points[0])
        if points.count == 3 {
            path.addArc(tangent1End: points[1], tangent2End: points[2], radius: corner)
            path.addLine(to: points[2])
        } else {
            for point in points.dropFirst() { path.addLine(to: point) }
        }
        return path
    }

    /// Where along its dash a stroke starts, by its start's y down the lines, so the dots of the pieces down the rail
    /// fall in step.
    func phase(period: CGFloat) -> CGFloat { StatusLineStroke.phase(top: points[0].y, period: period) }
}

/// The History rail, a `Hairline` wide, stopping `Space.hairline` clear of each mark. It runs from stop to stop; each
/// line under an open stop branches off it, and under a card's last stop it ends in a `Radius.chip` elbow into the last
/// line, so it never runs past the last mark. The stretch to running work is dotted in `text` and marches down; to a
/// question it is `amber`. A piece of the rail takes the strongest ink of the lines it leads to, as the Operator's status
/// line does (an exchange over a question over rest).
struct TaskHistoryRail: View {
    let strokes: [TaskHistoryStroke]
    @Environment(\.interfaceScale) private var scale
    @Environment(\.motionStill) private var motionStill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A stop's mark from the lines' leading edge, under the middle of the row's first avatar, and its work's.
    static func stopMark(_ scale: InterfaceScale) -> CGFloat { RowPaneLayout.markInset(scale) + scale(Size.vendorMark) / 2 }
    static func itemMark(_ scale: InterfaceScale) -> CGFloat { stopMark(scale) + scale(Size.vendorMark) }
    static func dash(_ scale: InterfaceScale) -> [CGFloat] { [scale(Space.hairline), scale(Space.hairline)] }

    static func strokes(_ rows: [TaskHistoryRow], scale: InterfaceScale) -> [TaskHistoryStroke] {
        let pitch = scale(Size.control), half = Hairline.thickness / 2
        let rail = stopMark(scale), column = itemMark(scale)
        func y(_ index: Int) -> CGFloat { (CGFloat(index) + 0.5) * pitch }
        func clear(_ mark: TaskTimeline.Mark) -> CGFloat {
            (mark == .event ? scale(Size.statusStop) : scale(Size.statusMark)) / 2 + scale(Space.hairline) + half
        }
        func ink(_ item: TaskTimeline.Item) -> StatusLineInk {
            switch item.mark {
            case .running: .acting
            case .waiting: .asking
            default: .rest
            }
        }
        func strongest(_ inks: [StatusLineInk]) -> StatusLineInk {
            inks.contains(.acting) ? .acting : inks.contains(.asking) ? .asking : .rest
        }
        // Each stop with the lines drawn under it; lines first drawn without their stop hang from the top edge.
        var groups: [(top: CGFloat, items: [(index: Int, item: TaskTimeline.Item)])] = []
        for (index, row) in rows.enumerated() {
            switch row {
            case .stop(let stop, _): groups.append((y(index) + clear(stop.mark), []))
            case .item(let item, _):
                if groups.isEmpty { groups.append((0, [])) }
                groups[groups.count - 1].items.append((index, item))
            }
        }
        let stops = rows.enumerated().compactMap { index, row -> (Int, TaskTimeline.Mark)? in
            if case .stop(let stop, _) = row { (index, stop.mark) } else { nil }
        }
        let firstStop = rows.first.map { if case .stop = $0 { 1 } else { 0 } } ?? 0
        var strokes: [TaskHistoryStroke] = []
        for (number, group) in groups.enumerated() {
            let next = number + firstStop < stops.count ? stops[number + firstStop] : nil
            let bottom = next.map { y($0.0) - clear($0.1) }
            var from = group.top
            for (position, entry) in group.items.enumerated() {
                let at = y(entry.index), end = column - clear(entry.item.mark)
                let below = strongest(group.items[position...].map { ink($0.item) })
                if bottom == nil && position == group.items.count - 1 {
                    let corner = min(scale(Radius.chip), max(0, at - from))
                    strokes.append(TaskHistoryStroke(points: [CGPoint(x: rail, y: from), CGPoint(x: rail, y: at), CGPoint(x: end, y: at)],
                                                     corner: corner, ink: below))
                } else {
                    if at > from { strokes.append(TaskHistoryStroke(points: [CGPoint(x: rail, y: from), CGPoint(x: rail, y: at)], ink: below)) }
                    strokes.append(TaskHistoryStroke(points: [CGPoint(x: rail, y: at), CGPoint(x: end, y: at)], ink: ink(entry.item)))
                    from = at
                }
            }
            if let bottom, bottom > from {
                strokes.append(TaskHistoryStroke(points: [CGPoint(x: rail, y: from), CGPoint(x: rail, y: bottom)], ink: .rest))
            }
        }
        return strokes
    }

    var body: some View {
        let width = Hairline.thickness, dash = Self.dash(scale)
        if motionStill == .snapshot {
            Canvas { context, _ in
                for stroke in strokes {
                    context.stroke(Path(stroke.path()), with: .color(StatusLineSegment.color(stroke.ink)),
                                   style: StrokeStyle(lineWidth: width, lineCap: .round, dash: stroke.dotted ? dash : [],
                                                      dashPhase: stroke.phase(period: dash.reduce(0, +))))
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        } else {
            TaskHistoryRailLayers(strokes: strokes, lineWidth: width, dash: dash, still: motionStill != nil || reduceMotion)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct TaskHistoryRailLayers: NSViewRepresentable {
    let strokes: [TaskHistoryStroke]
    let lineWidth: CGFloat
    let dash: [CGFloat]
    let still: Bool

    func makeNSView(context: Context) -> TaskHistoryRailView { TaskHistoryRailView() }
    func updateNSView(_ view: TaskHistoryRailView, context: Context) {
        view.lineWidth = lineWidth
        view.dash = dash
        view.still = still
        view.strokes = strokes
    }
}

/// Layer-hosting: a shape layer per stroke, the dotted ones marching down with the Operator's line. Clicks pass through.
final class TaskHistoryRailView: NSView {
    var strokes: [TaskHistoryStroke] = [] { didSet { if strokes != oldValue { needsLayout = true } } }
    var lineWidth: CGFloat = 0 { didSet { if lineWidth != oldValue { needsLayout = true } } }
    var dash: [CGFloat] = [] { didSet { if dash != oldValue { needsLayout = true } } }
    var still = false { didSet { if still != oldValue { needsLayout = true } } }
    private(set) var shapes: [CAShapeLayer] = []

    init() {
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let period = dash.reduce(0, +)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while shapes.count < strokes.count {
            let shape = CAShapeLayer()
            shape.fillColor = nil
            shape.lineCap = .round
            layer?.addSublayer(shape)
            shapes.append(shape)
        }
        while shapes.count > strokes.count { shapes.removeLast().removeFromSuperlayer() }
        for (shape, stroke) in zip(shapes, strokes) {
            shape.frame = bounds
            shape.lineWidth = lineWidth
            shape.path = stroke.path(height: bounds.height)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                shape.strokeColor = NSColor(StatusLineSegment.color(stroke.ink)).cgColor
            }
            shape.lineDashPattern = stroke.dotted ? dash.map { NSNumber(value: Double($0)) } : nil
            shape.lineDashPhase = stroke.phase(period: period)
        }
        CATransaction.commit()
        for (shape, stroke) in zip(shapes, strokes) {
            DashMarch.apply(to: shape, period: period, down: stroke.dotted && !still ? true : nil)
        }
    }
}

private struct TaskHistoryLine: View {
    let row: TaskHistoryRow
    let latest: Bool
    let toggle: (String) -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        switch row {
        case .stop(let stop, let folded):
            let unfolded = folded == 0 && !stop.items.isEmpty
            let line = line(stop.mark, at: TaskHistoryRail.stopMark(scale)) {
                words(stop.text, style: !stop.isTurn ? Typography.help : latest || unfolded ? Typography.bodyWaiting : Typography.body,
                      ink: stop.isTurn ? Palette.text : Palette.muted)
                if folded > 0 {
                    if stop.runningCount > 0 {
                        CardChip(text: "\(stop.runningCount) running", running: true).fixedSize()
                    } else { CardChip(text: "+\(folded)").fixedSize() }
                }
                if unfolded { PaneChevron(open: true) }
                CardTime(at: stop.at, style: stop.isTurn ? Typography.caption : Typography.help)
            }
            if stop.items.isEmpty { line.help(BackgroundCard.sentence(stop.text)) } else {
                Button { toggle(stop.id) } label: { line }
                    .buttonStyle(PaneFoldStyle()).help(BackgroundCard.sentence(stop.text))
                    .accessibilityHint(unfolded ? "Folds what it set going" : "Shows what it set going")
            }
        case .item(let item, _):
            let asks = item.mark == .waiting, over = item.mark == .stopped || item.mark == .ended
            line(item.mark, at: TaskHistoryRail.itemMark(scale)) {
                words(item.text, style: asks ? Typography.bodyWaiting : Typography.caption,
                      ink: asks ? Palette.amber : over ? Palette.muted : Palette.text)
                trailing(item)
            }
            .help(item.help)
            .accessibilityElement(children: .combine)
        }
    }

    private func line<Content: View>(_ mark: TaskTimeline.Mark, at x: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: scale(Space.inset)) {
            TaskHistoryMark(mark: mark).offset(x: x - scale(Size.vendorMark) / 2)
                .frame(width: AvatarGroupView.columnWidth(scale), alignment: .leading)
            HStack(spacing: scale(Space.base), content: content)
        }
        .frame(maxHeight: .infinity)
    }

    /// When a question was asked, how a job ended when not well, else how long it took or has run.
    @ViewBuilder private func trailing(_ item: TaskTimeline.Item) -> some View {
        if item.isMoment { CardTime(at: item.at, ink: item.mark == .waiting ? Palette.amber : Palette.muted) }
        else if item.mark == .failed, let word = item.mark.word {
            Text(word).font(Typography.label).foregroundStyle(Palette.destructive).fixedSize()
                .padding(.horizontal, scale(Space.tight)).frame(height: scale(Size.chip))
                .background(RoundedRectangle(cornerRadius: scale(Radius.chip)).fill(Palette.field))
        } else if item.mark == .stopped, let word = item.mark.word {
            Text(word).font(Typography.caption).foregroundStyle(Palette.muted).fixedSize()
        } else if let ended = item.endedAt { CardTime(took: ended - item.at) }
        else { CardTime(running: item.at) }
    }

    private func words(_ text: String, style: TypeStyle, ink: Color) -> some View {
        Text(BackgroundCard.sentence(text)).font(style).foregroundStyle(ink).lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How a stop or a job stands, in the avatar column's width: a ring while it can still move or asks, as the row's own
/// mark, the green check once a job is done, a plain disc for one that failed or stopped, a small one for a moment.
private struct TaskHistoryMark: View {
    let mark: TaskTimeline.Mark
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        let size = scale(Size.statusMark)
        Group {
            switch mark {
            case .event: Circle().fill(Palette.idleRing).frame(width: scale(Size.statusStop), height: scale(Size.statusStop))
            case .done: StatusMark(status: .done, size: size)
            case .waiting: StatusMark(status: .needsInput, size: size)
            case .running: StatusMark(status: .background, size: size)
            case .succeeded: SettledMark(.finished, size: size)
            case .failed: Circle().fill(Palette.destructive).frame(width: size, height: size)
            case .stopped, .ended: Circle().fill(Palette.idleRing).frame(width: size, height: size)
            }
        }
        .background(Circle().fill(surface.occludingBackground))
        .frame(width: scale(Size.vendorMark))
    }
}

/// A task row's history for VoiceOver, beside its value. A modifier of its own, so a history that moved is read here
/// alone and redraws no row.
struct TaskHistoryContent: ViewModifier {
    let history: TaskHistory
    let task: UUID
    private static let key = AccessibilityCustomContentKey(Text("History"), id: "history")

    func body(content: Content) -> some View {
        let timeline = history.timeline(task)
        content.accessibilityCustomContent(Self.key, timeline.isEmpty ? nil : Text(verbatim: timeline.spoken(now: Date(), calendar: .autoupdatingCurrent)))
    }
}
