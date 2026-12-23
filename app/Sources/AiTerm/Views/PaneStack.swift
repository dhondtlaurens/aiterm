import SwiftUI
import AiTermUI
import AiTermCore

/// Where each sheet of the stack lies, worked out from one number: the position, 0 with the first step's sheet on
/// top, 1 with the second's. A sheet's place follows from its distance to the position, so Back is Continue reversed,
/// a jump passes the steps between, and a move cut short carries on from wherever the sheets are.
enum StackGeometry {
    struct Place: Equatable {
        /// Down from the top sheet's place; negative once it has left, straight up.
        var offset: CGFloat
        var opacity: Double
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
                     guides: max(0, 1 - 2 * abs(distance)))
    }

    private static func between(_ stops: [Double], _ at: Double) -> Double {
        let i = min(Int(at), stops.count - 2)
        return stops[i] + (stops[i + 1] - stops[i]) * min(at - Double(i), 1)
    }
}

/// A pane's steps as sheets of glass lying on each other: Continue lifts the top one straight up and out while those below
/// rise one place and the next mark stands up on its sheet. Back sends sheets and marks the same way back, each on its own spring. Decoration: hidden from VoiceOver,
/// and everything it shows is also said in words. Nothing in it moves at rest.
///
/// It fills its room from the top: the drawing starts `Pane.stackTop` down, and the room above it is for the marks taller
/// than the drawing and a sheet on its way out, since a canvas cuts what is drawn past its edges.
struct PaneStack: View {
    /// The step on top, from 1.
    let step: Int
    let marks: [StackMark]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The drawing's size in its own coordinates, which its room's width scales.
    nonisolated static let width: CGFloat = 480, height: CGFloat = 366

    var body: some View {
        ZStack(alignment: .topLeading) {
            StackCanvas { context in
                context.stroke(StackLines.board, with: .color(Palette.borderStrong), lineWidth: 1)
                context.stroke(StackLines.axes, with: .color(Palette.borderStrong), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                context.stroke(StackLines.crosses, with: .color(Palette.tertiary), lineWidth: 1)
            }
            GeometryReader { room in
                StackSheets(position: Double(step - 1), step: step, marks: marks, scale: room.size.width / Self.width)
                    .animation(Self.animation(Motion.turn, reduceMotion: reduceMotion), value: step)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// With Reduce Motion the sheets and their marks are simply in their new places.
    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation? { reduceMotion ? nil : animation }
}

/// A canvas in the drawing's own coordinates, as wide as its room.
private struct StackCanvas: View {
    let draw: (GraphicsContext) -> Void

    var body: some View {
        Canvas { context, size in draw(context.inDrawing(size)) }
    }
}

private extension GraphicsContext {
    func inDrawing(_ size: CGSize) -> GraphicsContext {
        var context = self
        context.translateBy(x: 0, y: Pane.stackTop)
        context.scaleBy(x: size.width / PaneStack.width, y: size.width / PaneStack.width)
        return context
    }
}

/// The sheets at one position. The position itself animates, not each sheet's offset, so every sheet is always where
/// `StackGeometry` puts it, half way through a move too.
private struct StackSheets: View, @preconcurrency Animatable {
    var position: Double
    /// Where the marks are going. They follow a spring of their own, so they are not told the sheets' position.
    let step: Int
    let marks: [StackMark]
    let scale: CGFloat
    /// Blank sheets under the last step's, so the stack never thins out as it is worked through.
    private static let spare = 2
    /// Under this a sheet cannot be seen, and is not drawn.
    private static let unseen = 0.002

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach((0..<marks.count + Self.spare).reversed(), id: \.self) { sheet in
                let place = StackGeometry.place(of: sheet, at: position), isSeen = place.opacity > Self.unseen
                ZStack(alignment: .top) {
                    // As tall as the drawing: the dashed lines reach past the header, and rise into it as the sheet leaves.
                    StackPlate(guides: place.guides, isSeen: isSeen).frame(height: Pane.stackTop + PaneStack.height * scale)
                    if marks.indices.contains(sheet) { StackMarkView(mark: marks[sheet], step: step, sheet: sheet, isSeen: isSeen) }
                }
                // Faded as one sheet: its parts each on their own would show through each other.
                .compositingGroup()
                .opacity(place.opacity)
                .offset(y: place.offset * scale)
            }
        }
    }
}

/// One sheet of glass, seen from above at an angle: its thickness, its face, and on the face a dashed frame.
struct StackPlate: View {
    /// The dashed lines down to the sheets under it.
    let guides: Double
    let isSeen: Bool

    var body: some View {
        StackCanvas { context in
            guard isSeen else { return }
            if guides > 0 {
                var faded = context
                faded.opacity = guides
                faded.stroke(StackLines.guides, with: .color(Palette.borderStrong), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            let wall = StackLines.lip.boundingRect, face = StackLines.face.boundingRect
            context.fill(StackLines.lip, with: .linearGradient(GlassMaterial.sheetWall, startPoint: CGPoint(x: wall.minX, y: 0), endPoint: CGPoint(x: wall.maxX, y: 0)))
            context.stroke(StackLines.lip, with: .color(Palette.borderStrong), lineWidth: 1)
            context.fill(StackLines.face, with: .linearGradient(GlassMaterial.sheet, startPoint: face.origin,
                                                                endPoint: CGPoint(x: face.minX + 0.95 * face.width, y: face.minY + 0.6 * face.height)))
            context.stroke(StackLines.face, with: .color(Palette.muted), lineWidth: 1)
            context.stroke(StackLines.edge, with: .color(GlassMaterial.sheetEdge), lineWidth: 1)
            context.stroke(StackLines.frame, with: .color(Palette.keycapStroke), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
    }
}

/// The mark on a sheet: it lies while its sheet is under another, and assembles itself as the sheet comes on top.
private struct StackMarkView: View {
    let mark: StackMark
    let step: Int
    let sheet: Int
    let isSeen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        StackMarkTurn(turn: Double(step - sheet), mark: mark, isSeen: isSeen, swap: PaneStack.animation(Motion.settle, reduceMotion: reduceMotion))
            .animation(PaneStack.animation(Motion.assemble, reduceMotion: reduceMotion), value: step)
    }
}

/// The turn of the mark on one sheet, which is what animates. It is the sheet's, not the mark's: another mark picked half
/// way up cross-fades in at the turn the first had reached, and carries on from there.
private struct StackMarkTurn: View, @preconcurrency Animatable {
    var turn: Double
    let mark: StackMark
    let isSeen: Bool
    let swap: Animation?

    var animatableData: Double {
        get { turn }
        set { turn = newValue }
    }

    var body: some View {
        ZStack { GlassMarkView(turn: turn, mark: mark, isSeen: isSeen).id(mark).transition(.opacity) }
            .animation(swap, value: mark)
    }
}

/// A mark at one turn: 0 lying one sheet down, 1 standing on top, 2 gone.
struct GlassMarkView: View {
    let turn: Double
    let mark: StackMark
    var isSeen = true
    /// The size its logo is handed to the canvas in: larger than it is ever drawn, so it stays sharp.
    private static let logoSize: CGFloat = 96
    #if DEBUG
    @Environment(\.stackTurnLog) private var log
    #endif

    var body: some View {
        #if DEBUG
        let _ = log?.add(mark, at: turn)
        #endif
        let glass = mark.glass
        Canvas { context, size in
            guard isSeen else { return }
            glass.draw(in: context.inDrawing(size), at: min(max(turn, 0), 2), logo: context.resolveSymbol(id: 0))
        } symbols: {
            mark.logo(size: Self.logoSize).tag(0)
        }
    }
}

#if DEBUG
/// The turns a hosted stack drew its marks at, for tests of its movement. Normal presentations leave it unset.
@MainActor final class StackTurnLog {
    private(set) var turns: [StackMark: [Double]] = [:]
    func add(_ mark: StackMark, at turn: Double) { turns[mark, default: []].append(turn) }
}

private struct StackTurnLogKey: EnvironmentKey { static let defaultValue: StackTurnLog? = nil }

extension EnvironmentValues {
    var stackTurnLog: StackTurnLog? {
        get { self[StackTurnLogKey.self] }
        set { self[StackTurnLogKey.self] = newValue }
    }
}
#endif

/// The drawing's fixed lines, in its own coordinates.
enum StackLines {
    /// The face's own square laid into the drawing: x runs down to the right, y down to the left.
    static let onFace = CGAffineTransform(a: 0.86, b: 0.48, c: -0.86, d: 0.48, tx: 240, ty: 27)
    /// The dashed frame on it.
    static let frame = Path(roundedRect: frameBox, cornerRadius: frameCorner).applying(onFace)
    private static let frameBox = CGRect(x: 14, y: 14, width: 157, height: 157), frameCorner: CGFloat = 8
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
        // Back along the face's near edge: the sheet is see-through, so the wall must not run on under it.
        p.addQuadCurve(to: CGPoint(x: 385, y: 124), control: CGPoint(x: 392, y: 120))
        p.addLine(to: CGPoint(x: 252, y: 198))
        p.addQuadCurve(to: CGPoint(x: 228, y: 198), control: CGPoint(x: 240, y: 205))
        p.addLine(to: CGPoint(x: 95, y: 124))
        p.addQuadCurve(to: CGPoint(x: 88, y: 116), control: CGPoint(x: 88, y: 120))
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
