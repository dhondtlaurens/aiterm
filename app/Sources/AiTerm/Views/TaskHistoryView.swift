import SwiftUI
import AiTermUI
import AiTermCore

/// What the History tab draws, line by line (proposal “Background work, now and history”, 3A, 15 Dec 2026).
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

    /// The stops, oldest first. The latest shows what is under it and the ones before fold to their own line, each the
    /// other way round once clicked (`toggled`).
    static func rows(_ timeline: TaskTimeline, toggled: Set<String> = []) -> [TaskHistoryRow] {
        let open = timeline.openStop
        return timeline.stops.flatMap { stop -> [TaskHistoryRow] in
            let unfolded = (stop.id == open) != toggled.contains(stop.id)
            return unfolded ? [.stop(stop, folded: 0)] + stop.items.map { .item($0, under: stop.id) } : [.stop(stop, folded: stop.items.count)]
        }
    }
}

extension TaskTimeline {
    /// The stops in words, latest first: the row's custom content for VoiceOver, since the card is hidden from it.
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

/// The rail's lines: the marks on one thin line down the leading edge, what a stop set going `Space.section` further in.
struct TaskHistoryLines: View {
    let rows: [TaskHistoryRow]
    let toggle: (String) -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: scale(Space.tight)) {
            ForEach(rows) { row in
                TaskHistoryLine(row: row, toggle: toggle)
                    .frame(height: scale(Size.chip))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(alignment: .topLeading) {
            // From the first mark's centre to the last's; the marks cover it in the card's ground.
            Rectangle().fill(Palette.borderStrong).frame(width: Hairline.thickness)
                .padding(.vertical, scale(Size.chip) / 2)
                .padding(.leading, (scale(Size.vendorMark) - Hairline.thickness) / 2)
        }
    }
}

private struct TaskHistoryLine: View {
    let row: TaskHistoryRow
    let toggle: (String) -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        switch row {
        case .stop(let stop, let folded):
            let line = HStack(spacing: scale(Space.inset)) {
                TaskHistoryMark(mark: stop.mark)
                HStack(spacing: scale(Space.tight)) {
                    words(stop.text, ink: stop.isTurn ? Palette.text : Palette.muted)
                    Spacer(minLength: 0)
                    if folded > 0 {
                        if stop.runningCount > 0 {
                            CardChip(text: "\(stop.runningCount) running", running: true).fixedSize()
                        } else { CardChip(text: "+\(folded)").fixedSize() }
                    }
                    CardTime(at: stop.at)
                }
            }
            if stop.items.isEmpty { line.help(BackgroundCard.sentence(stop.text)) } else {
                Button { toggle(stop.id) } label: { line.contentShape(Rectangle()) }
                    .buttonStyle(.plain).help(BackgroundCard.sentence(stop.text))
            }
        case .item(let item, _):
            HStack(spacing: scale(Space.inset)) {
                TaskHistoryMark(mark: item.mark)
                HStack(spacing: scale(Space.tight)) {
                    words(item.text, ink: Palette.text)
                    Spacer(minLength: 0)
                    trailing(item)
                }
            }
            .padding(.leading, scale(Space.section))
            .help(item.help)
        }
    }

    /// When a question was asked, how a job ended when not well, else how long it took or has run.
    @ViewBuilder private func trailing(_ item: TaskTimeline.Item) -> some View {
        if item.isMoment { CardTime(at: item.at) }
        else if item.mark == .failed || item.mark == .stopped, let word = item.mark.word {
            Text(word).font(Typography.help).foregroundStyle(Palette.muted).fixedSize()
        } else if let ended = item.endedAt { CardTime(took: ended - item.at) }
        else { CardTime(running: item.at) }
    }

    private func words(_ text: String, ink: Color) -> some View {
        Text(BackgroundCard.sentence(text)).font(Typography.help).foregroundStyle(ink).lineLimit(1).truncationMode(.tail)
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
