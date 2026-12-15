import SwiftUI
import AiTermUI
import AiTermCore

/// The Timeline tab (proposal “Background work, now and history”, 3C, 15 Dec 2026): a `Size.chip` line per lane, its name
/// in a fixed column and what ran as bars over time, then when the axis starts and ends. Quiet stretches are squeezed to
/// `Space.gap`, with a dashed line down the lanes where each one is.
struct TaskTimelineView: View {
    let lanes: TaskLanes
    @Environment(\.interfaceScale) private var scale
    @Environment(\.footerClock) private var clock

    /// The names' column: the longest of them, “Reviews” and “Servers”, at every size.
    static let nameWidth: CGFloat = 48

    /// The lanes and the axis under them; one line that says so while nothing has run.
    static func rows(_ lanes: TaskLanes) -> Int { lanes.lanes.isEmpty ? 1 : lanes.lanes.count + 1 }

    var body: some View {
        if lanes.lanes.isEmpty {
            HelpText("Nothing has run yet.", fixedVerticalSize: false).frame(height: scale(Size.chip))
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let now = clock?.now ?? context.date, axis = lanes.axis(now: now.timeIntervalSince1970)
                VStack(alignment: .leading, spacing: scale(Space.tight)) {
                    ForEach(lanes.lanes, id: \.self) { lane in
                        HStack(spacing: 0) {
                            Text(lane.label).font(Typography.help).foregroundStyle(Palette.muted).lineLimit(1)
                                .frame(width: scale(Self.nameWidth), alignment: .leading)
                            GeometryReader { space in bars(lane, axis, now: now, width: space.size.width) }
                                .frame(height: scale(Size.trailingGlyph))
                        }
                        .frame(height: scale(Size.chip))
                    }
                    ends(axis, now: now)
                }
                .background { GeometryReader { space in breaks(axis, width: space.size.width - scale(Self.nameWidth)) } }
            }
        }
    }

    private func bars(_ lane: TaskLanes.Lane, _ axis: [TaskLanes.Stretch], now: Date, width: CGFloat) -> some View {
        let bars = lanes.bars(lane, on: axis, now: now.timeIntervalSince1970, width: width, squeezed: scale(Space.gap), minimum: scale(Space.hairline))
        return ZStack(alignment: .topLeading) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                RoundedRectangle(cornerRadius: min(Space.hairline, bar.width / 2)).fill(Self.ink(bar.look))
                    .frame(width: bar.width).help(Self.help(bar)).offset(x: bar.x)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    /// A dashed line in the middle of each quiet stretch, from the first lane to the last.
    private func breaks(_ axis: [TaskLanes.Stretch], width: CGFloat) -> some View {
        Path { path in
            let height = CGFloat(lanes.lanes.count) * (scale(Size.chip) + scale(Space.tight)) - scale(Space.tight)
            for stretch in axis where stretch.quiet {
                let middle = TaskLanes.position((stretch.from + stretch.to) / 2, on: axis, width: width, squeezed: scale(Space.gap))
                path.move(to: CGPoint(x: scale(Self.nameWidth) + middle, y: 0))
                path.addLine(to: CGPoint(x: scale(Self.nameWidth) + middle, y: height))
            }
        }
        .stroke(Palette.tertiary, style: StrokeStyle(lineWidth: Hairline.thickness, dash: [Space.hairline, Space.hairline]))
    }

    private func ends(_ axis: [TaskLanes.Stretch], now: Date) -> some View {
        HStack(spacing: scale(Space.tight)) {
            if let from = axis.first?.from { CardTime(at: from) }
            Spacer(minLength: 0)
            if let to = axis.last?.to { if to >= now.timeIntervalSince1970 { HelpText("now", fixedVerticalSize: false) } else { CardTime(at: to) } }
        }
        .padding(.leading, scale(Self.nameWidth))
        .frame(height: scale(Size.chip))
    }

    private static func ink(_ look: TaskLanes.Span.Look) -> Color {
        switch look {
        case .work: Palette.idleRing
        case .waiting: Palette.amber
        case .yours: Palette.accent
        }
    }

    /// What a bar holds, a line each, the first of them when there are many.
    static func help(_ bar: TaskLanes.Bar) -> String {
        let named = bar.texts.prefix(BackgroundCardView.maximumRows).map(BackgroundCard.sentence)
        return (named + (bar.texts.count > named.count ? ["\(bar.texts.count - named.count) more"] : [])).joined(separator: "\n")
    }
}
