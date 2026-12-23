import SwiftUI
import AiTermUI
import AiTermCore

/// What a sheet of a pane's stack carries: its step's sign, or the mark of what was chosen in it.
enum StackMark: Hashable {
    case sign(StackSign)
    case agent(SessionAgent)
    case brand(Brand)
}

/// The steps' own signs, drawn in lines of one weight so they lie on a sheet as one family, in a `box` wide square.
enum StackSign: Shape {
    /// Where the work comes from, what runs it is told, and what closes it.
    case branch, merge, prompt, done
    /// A signal, its schedule and its agents.
    case signal, clock, agents
    /// A project and the archive.
    case folder, archive
    /// Settings' tabs, beside `agents`.
    case chat, plug, panels
    case backpack
    /// A rule between projects.
    case divider
    /// What waits for the person's yes.
    case shield

    static let box: CGFloat = 24

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func line(_ points: (CGFloat, CGFloat)...) { path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }) }
        func ring(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        }
        func wave(_ center: CGFloat, _ radius: CGFloat, _ half: Double) {
            path.move(to: CGPoint(x: center + radius * cos(half * .pi / 180), y: 12 - radius * sin(half * .pi / 180)))
            path.addArc(center: CGPoint(x: center, y: 12), radius: radius, startAngle: .degrees(-half), endAngle: .degrees(half), clockwise: false)
        }
        switch self {
        case .branch:
            line((6, 3), (6, 15)); ring(6, 18, 3); ring(18, 6, 3)
            path.move(to: CGPoint(x: 18, y: 9))
            path.addQuadCurve(to: CGPoint(x: 12, y: 13), control: CGPoint(x: 18, y: 13))
            path.addQuadCurve(to: CGPoint(x: 6, y: 17), control: CGPoint(x: 6, y: 13))
        case .merge:
            line((6, 9), (6, 21)); ring(6, 6, 3); ring(18, 18, 3)
            path.move(to: CGPoint(x: 6, y: 9))
            path.addQuadCurve(to: CGPoint(x: 15, y: 18), control: CGPoint(x: 6, y: 18))
        case .prompt: line((4, 6), (10, 12), (4, 18)); line((13, 18), (20, 18))
        case .done: line((4, 12.5), (9, 17.5), (20, 6.5))
        case .signal: ring(5.5, 12, 1.5); wave(5.3, 6.5, 43.8); wave(5.95, 11, 43); wave(5.5, 16, 38.7)
        case .clock: ring(12, 12, 9); line((12, 7), (12, 12.5), (15.5, 14.5))
        case .agents: ring(7, 8, 4); ring(17, 8, 4); ring(12, 17, 4)
        case .folder:
            line((3, 17), (3, 6.5), (4.5, 5), (9, 5), (11.5, 7.5), (19.5, 7.5), (21, 9), (21, 18), (19.5, 19.5), (4.5, 19.5), (3, 18), (3, 17))
        case .archive:
            line((2, 4), (22, 4), (22, 9), (2, 9), (2, 4)); line((4, 9), (4, 20), (20, 20), (20, 9)); line((10, 13), (14, 13))
        case .chat:
            line((4, 5), (20, 5), (20, 16), (11, 16), (7, 20), (7, 16), (4, 16)); path.closeSubpath()
        case .plug:
            line((9, 2), (9, 8)); line((15, 2), (15, 8)); line((12, 17), (12, 22))
            line((6, 11), (6, 8), (18, 8), (18, 11))
            path.addArc(center: CGPoint(x: 12, y: 11), radius: 6, startAngle: .zero, endAngle: .degrees(180), clockwise: false)
        case .divider: line((3, 12), (21, 12)); line((7, 6.5), (17, 6.5)); line((7, 17.5), (17, 17.5))
        case .shield:
            path.move(to: CGPoint(x: 12, y: 3)); path.addLine(to: CGPoint(x: 19.5, y: 5.8)); path.addLine(to: CGPoint(x: 19.5, y: 11.2))
            path.addCurve(to: CGPoint(x: 12, y: 21), control1: CGPoint(x: 19.5, y: 15.8), control2: CGPoint(x: 16.4, y: 19.1))
            path.addCurve(to: CGPoint(x: 4.5, y: 11.2), control1: CGPoint(x: 7.6, y: 19.1), control2: CGPoint(x: 4.5, y: 15.8))
            path.addLine(to: CGPoint(x: 4.5, y: 5.8)); path.closeSubpath()
            line((8.7, 11.9), (11.1, 14.3), (15.4, 9.7))
        case .backpack:
            path.move(to: CGPoint(x: 6, y: 10))
            path.addArc(center: CGPoint(x: 12, y: 10), radius: 6, startAngle: .degrees(180), endAngle: .zero, clockwise: false)
            path.addLine(to: CGPoint(x: 18, y: 19)); path.addQuadCurve(to: CGPoint(x: 16, y: 21), control: CGPoint(x: 18, y: 21))
            path.addLine(to: CGPoint(x: 8, y: 21)); path.addQuadCurve(to: CGPoint(x: 6, y: 19), control: CGPoint(x: 6, y: 21))
            path.closeSubpath()
            line((9.5, 4.5), (9.5, 2.5), (14.5, 2.5), (14.5, 4.5)); line((9, 21), (9, 15), (15, 15), (15, 21)); line((9.5, 10.5), (14.5, 10.5))
        case .panels:
            line((3, 5), (21, 5), (21, 19), (3, 19)); path.closeSubpath(); line((9, 5), (9, 19))
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / Self.box, y: rect.height / Self.box))
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// Where each sheet of the stack lies, worked out from one number: the position, 0 with the first step's sheet on
/// top, 1 with the second's. A sheet's place follows from its distance to the position, so Back is Continue reversed,
/// a jump passes the steps between, and a move cut short carries on from wherever the sheets are.
enum StackGeometry {
    struct Place: Equatable {
        /// Down from the top sheet's place; negative once it has left, straight up.
        var offset: CGFloat
        var opacity: Double
        /// The mark on it: gone by the time it lies one sheet down.
        var mark: Double
        /// The dashed lines down to the sheets under it, only while it rests on top.
        var guides: Double
    }

    /// The sheets under the top one, down to the third, which is out of sight.
    private static let depths: [CGFloat] = [0, 64, 124, 184]
    private static let opacities: [Double] = [1, 0.74, 0.34, 0]
    /// How far up a sheet goes as it leaves.
    private static let lift: CGFloat = 96

    static func place(of sheet: Int, at position: Double) -> Place {
        let distance = Double(sheet) - position
        let gone = min(max(-distance, 0), 1), under = min(max(distance, 0), Double(depths.count - 1))
        return Place(offset: CGFloat(between(depths.map(Double.init), under)) - lift * CGFloat(gone),
                     opacity: distance < 0 ? 1 - pow(gone, 1.5) : between(opacities, under),
                     mark: min(max(1.25 - 1.25 * under, 0), 1),
                     guides: max(0, 1 - 2 * abs(distance)))
    }

    private static func between(_ stops: [Double], _ at: Double) -> Double {
        let i = min(Int(at), stops.count - 2)
        return stops[i] + (stops[i + 1] - stops[i]) * min(at - Double(i), 1)
    }
}

/// A pane's steps as sheets lying on each other: Continue lifts the top one straight up and out while those below rise
/// one place, and Back is the exact reverse. Decoration: hidden from VoiceOver, and everything it shows is also said in
/// words. Nothing in it moves at rest.
struct PaneStack: View {
    /// The step on top, from 1.
    let step: Int
    let marks: [StackMark]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The drawing's own box, which the view scales to the room it gets.
    static let canvas = CGSize(width: 480, height: 366)

    var body: some View {
        GeometryReader { room in
            let scale = min(room.size.width / Self.canvas.width, room.size.height / Self.canvas.height)
            ZStack(alignment: .topLeading) {
                StackGround()
                StackSheets(position: Double(step - 1), marks: marks)
                    .animation(Self.animation(reduceMotion: reduceMotion), value: step)
            }
            .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
            .scaleEffect(scale)
            .frame(width: room.size.width, height: room.size.height)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// With Reduce Motion the sheets are simply in their new places.
    static func animation(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : Motion.turn }
}

/// The sheets at one position. The position itself animates, not each sheet's offset, so every sheet is always where
/// `StackGeometry` puts it, half way through a move too.
private struct StackSheets: View, @preconcurrency Animatable {
    var position: Double
    let marks: [StackMark]
    /// Blank sheets under the last step's, so the stack never thins out as it is worked through.
    private static let spare = 2

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach((0..<marks.count + Self.spare).reversed(), id: \.self) { sheet in
                let place = StackGeometry.place(of: sheet, at: position)
                StackSheet(mark: marks.indices.contains(sheet) ? marks[sheet] : nil, place: place)
                    // Faded as one sheet: its parts each on their own would show through each other.
                    .compositingGroup()
                    .opacity(place.opacity)
                    .offset(y: place.offset)
            }
        }
    }
}

/// One sheet, seen from above at an angle: its thickness, its face, and on the face a dashed frame and its mark.
private struct StackSheet: View {
    let mark: StackMark?
    let place: StackGeometry.Place
    /// The face's own square laid into the drawing: x runs down to the right, y down to the left.
    private static let onFace = CGAffineTransform(a: 0.86, b: 0.48, c: -0.86, d: 0.48, tx: 240, ty: 27)
    private static let frame = CGRect(x: 14, y: 14, width: 157, height: 157)
    private static let frameCorner: CGFloat = 8
    private static let markSize: CGFloat = 86
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            StackLines.guides.stroke(Palette.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .opacity(place.guides)
            StackLines.lip.fill(LinearGradient(stops: [
                .init(color: Palette.muted, location: 0), .init(color: Palette.tertiary, location: 0.5),
                .init(color: Palette.controlActive, location: 0.52), .init(color: Palette.button, location: 1),
            ], startPoint: .leading, endPoint: .trailing))
            StackLines.lip.stroke(Palette.borderStrong, lineWidth: 1)
            StackLines.face.fill(LinearGradient(stops: [
                .init(color: Palette.tertiary, location: 0), .init(color: Palette.controlActive, location: 0.48),
                .init(color: Palette.surfaceRaised, location: 1),
            ], startPoint: .topLeading, endPoint: UnitPoint(x: 0.95, y: 0.6)))
            StackLines.face.stroke(Palette.muted, lineWidth: 1)
            StackLines.edge.stroke(Palette.keycapFill, lineWidth: 1)
            Path(roundedRect: Self.frame, cornerRadius: Self.frameCorner).applying(Self.onFace)
                .stroke(Palette.keycapStroke, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            if let mark {
                // The mark stands upright on the sheet's own diagonal, as the drawing has it, then lies down with it.
                ZStack { StackMarkView(mark: mark, size: Self.markSize).id(mark).transition(.opacity) }
                    .animation(reduceMotion ? nil : Motion.settle, value: mark)
                    .rotationEffect(.degrees(-45))
                    .frame(width: Self.frame.width, height: Self.frame.height)
                    .offset(x: Self.frame.minX, y: Self.frame.minY)
                    .transformEffect(Self.onFace)
                    .opacity(place.mark)
            }
        }
    }
}

private struct StackMarkView: View {
    let mark: StackMark
    let size: CGFloat

    var body: some View {
        switch mark {
        case .sign(let sign):
            // The drawing's own line weight in its 24 pt box, whatever size it is drawn at.
            sign.stroke(Palette.text, style: StrokeStyle(lineWidth: 1.6 * size / StackSign.box, lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
        case .agent(let agent): VendorLogo(agent: agent, size: size)
        case .brand(let brand): Icon(.brand(brand), size: size)
        }
    }
}

/// The still ground under the stack: a drawing board's lines and crosses.
private struct StackGround: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            StackLines.board.stroke(Palette.borderStrong, lineWidth: 1)
            StackLines.axes.stroke(Palette.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
            StackLines.crosses.stroke(Palette.tertiary, lineWidth: 1)
        }
    }
}

/// The drawing's fixed lines, in its own coordinates.
private enum StackLines {
    static let face = Path { p in
        p.move(to: CGPoint(x: 95, y: 108)); p.addLine(to: CGPoint(x: 228, y: 34))
        p.addQuadCurve(to: CGPoint(x: 252, y: 34), control: CGPoint(x: 240, y: 27))
        p.addLine(to: CGPoint(x: 385, y: 108))
        p.addQuadCurve(to: CGPoint(x: 385, y: 124), control: CGPoint(x: 399, y: 116))
        p.addLine(to: CGPoint(x: 252, y: 198))
        p.addQuadCurve(to: CGPoint(x: 228, y: 198), control: CGPoint(x: 240, y: 205))
        p.addLine(to: CGPoint(x: 95, y: 124))
        p.addQuadCurve(to: CGPoint(x: 95, y: 108), control: CGPoint(x: 81, y: 116))
        p.closeSubpath()
    }
    /// The face's near edge, a little lit.
    static let edge = Path { p in
        p.move(to: CGPoint(x: 95, y: 124)); p.addLine(to: CGPoint(x: 228, y: 198))
        p.addQuadCurve(to: CGPoint(x: 252, y: 198), control: CGPoint(x: 240, y: 205))
        p.addLine(to: CGPoint(x: 385, y: 124))
    }
    static let lip = Path { p in
        p.move(to: CGPoint(x: 88, y: 116)); p.addLine(to: CGPoint(x: 88, y: 125))
        p.addQuadCurve(to: CGPoint(x: 95, y: 134), control: CGPoint(x: 88, y: 130))
        p.addLine(to: CGPoint(x: 228, y: 208))
        p.addQuadCurve(to: CGPoint(x: 252, y: 208), control: CGPoint(x: 240, y: 215))
        p.addLine(to: CGPoint(x: 385, y: 134))
        p.addQuadCurve(to: CGPoint(x: 392, y: 125), control: CGPoint(x: 392, y: 130))
        p.addLine(to: CGPoint(x: 392, y: 116))
        p.closeSubpath()
    }
    static let guides = lines([[(106, 127), (106, 251), (240, 326), (374, 251), (374, 127)], [(240, 200), (240, 326)]])
    static let board = lines([[(0, 67), (480, 334)], [(0, 334), (480, 67)], [(0, 159), (286, 0)], [(194, 0), (480, 159)],
                              [(0, 185), (324, 366)], [(156, 366), (480, 185)]])
    static let axes = lines([[(240, 0), (240, 366)], [(87, 36), (87, 312)], [(393, 36), (393, 312)]])
    static let crosses = Path { path in
        for center in [CGPoint(x: 87, y: 116), CGPoint(x: 393, y: 116), CGPoint(x: 87, y: 265), CGPoint(x: 393, y: 265)] {
            path.move(to: CGPoint(x: center.x - 5, y: center.y)); path.addLine(to: CGPoint(x: center.x + 5, y: center.y))
            path.move(to: CGPoint(x: center.x, y: center.y - 5)); path.addLine(to: CGPoint(x: center.x, y: center.y + 5))
        }
    }

    private static func lines(_ runs: [[(CGFloat, CGFloat)]]) -> Path {
        Path { path in
            for run in runs { path.addLines(run.map { CGPoint(x: $0.0, y: $0.1) }) }
        }
    }
}
