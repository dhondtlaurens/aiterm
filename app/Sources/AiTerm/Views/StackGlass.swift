import SwiftUI
import AiTermUI

/// The flat outlines panes of glass are cut from, in a pane's own coordinates: x along the sheet, y up from its foot.
/// A shape that changes on the way keeps its number of points, so it never jumps.
enum Outline {
    typealias Points = [CGPoint]

    /// A polygon with its corners rounded, by one radius or one each.
    static func rounded(_ corners: Points, _ radii: [CGFloat], steps: Int = 5) -> Points {
        var points: Points = []
        for (i, corner) in corners.enumerated() {
            let radius = radii.count == 1 ? radii[0] : radii[i]
            guard radius > 0 else { points.append(corner); continue }
            func toward(_ other: CGPoint) -> CGPoint {
                let length = hypot(other.x - corner.x, other.y - corner.y), share = min(radius, length / 2) / length
                return CGPoint(x: corner.x + (other.x - corner.x) * share, y: corner.y + (other.y - corner.y) * share)
            }
            let start = toward(corners[(i + corners.count - 1) % corners.count]), end = toward(corners[(i + 1) % corners.count])
            for step in 0...steps {
                let t = CGFloat(step) / CGFloat(steps), a = (1 - t) * (1 - t), b = 2 * t * (1 - t), c = t * t
                points.append(CGPoint(x: a * start.x + b * corner.x + c * end.x, y: a * start.y + b * corner.y + c * end.y))
            }
        }
        return points
    }

    static func box(_ left: CGFloat, _ bottom: CGFloat, _ right: CGFloat, _ top: CGFloat, _ radius: CGFloat) -> Points {
        rounded([CGPoint(x: left, y: bottom), CGPoint(x: right, y: bottom), CGPoint(x: right, y: top), CGPoint(x: left, y: top)], [radius])
    }

    /// Points along a circle, in degrees: 0 to the right, 90 up.
    static func bow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ from: CGFloat, _ to: CGFloat, steps: Int = 12) -> Points {
        (0...steps).map { step in
            let angle = (from + (to - from) * CGFloat(step) / CGFloat(steps)) * .pi / 180
            return CGPoint(x: x + radius * cos(angle), y: y + radius * sin(angle))
        }
    }

    static func disc(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, steps: Int = 36) -> Points {
        Array(bow(x, y, radius, 0, 360, steps: steps).dropLast())
    }

    static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Points { disc(x, y, radius, steps: 18) }

    /// A line that leaves one height upright and reaches another upright.
    static func bend(from a: CGPoint, to b: CGPoint, steps: Int = 14) -> Points {
        let reach = (b.y - a.y) * 0.56
        return (0...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps), s = 1 - t
            return CGPoint(x: (s * s * s + 3 * s * s * t) * a.x + (3 * s * t * t + t * t * t) * b.x,
                           y: s * s * s * a.y + 3 * s * s * t * (a.y + reach) + 3 * s * t * t * (b.y - reach) + t * t * t * b.y)
        }
    }

    /// A soft rod along a path, with round ends; under a `share` of 1 only its first part.
    static func rod(_ path: Points, _ width: CGFloat, share: Double = 1, steps: Int = 22) -> Points {
        let ruler = Ruler(path), drawn = ruler.length * max(CGFloat(share), 0.02), half = width / 2
        let middle = (0...steps).map { ruler.point(at: drawn * CGFloat($0) / CGFloat(steps)) }
        let angles = middle.indices.map { i in
            let a = middle[max(0, i - 1)], b = middle[min(steps, i + 1)]
            return atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        }
        func side(_ turn: CGFloat) -> Points { zip(middle, angles).map { bow($0.x, $0.y, half, $1 + turn, $1 + turn, steps: 1)[0] } }
        func end(_ i: Int, _ from: CGFloat, _ to: CGFloat) -> Points {
            Array(bow(middle[i].x, middle[i].y, half, angles[i] + from, angles[i] + to, steps: 8).dropFirst().dropLast())
        }
        return side(-90) + end(steps, -90, 90) + side(90).reversed() + end(0, 90, 270)
    }

    /// A bar with round ends, lying or standing.
    static func pill(_ left: CGFloat, _ bottom: CGFloat, _ right: CGFloat, _ top: CGFloat) -> Points {
        let width = right - left, height = top - bottom, x = (left + right) / 2, y = (bottom + top) / 2
        return width > height
            ? rod([CGPoint(x: left + height / 2, y: y), CGPoint(x: right - height / 2, y: y)], height, steps: 2)
            : rod([CGPoint(x: x, y: bottom + width / 2), CGPoint(x: x, y: top - width / 2)], width, steps: 2)
    }

    /// A line with sharp turns and flat ends, all its corners softened by `radius`.
    static func stroke(_ path: Points, _ width: CGFloat, _ radius: CGFloat) -> Points {
        var left: Points = [], right: Points = []
        for (i, point) in path.enumerated() {
            func normal(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                let length = hypot(b.x - a.x, b.y - a.y)
                return CGPoint(x: -(b.y - a.y) / length, y: (b.x - a.x) / length)
            }
            let normals = (i > 0 ? [normal(path[i - 1], point)] : []) + (i < path.count - 1 ? [normal(point, path[i + 1])] : [])
            var across = normals[0]
            if normals.count == 2 {
                let sum = CGPoint(x: normals[0].x + normals[1].x, y: normals[0].y + normals[1].y), share = 2 / (sum.x * sum.x + sum.y * sum.y)
                across = CGPoint(x: sum.x * share, y: sum.y * share)
            }
            left.append(CGPoint(x: point.x + across.x * width / 2, y: point.y + across.y * width / 2))
            right.append(CGPoint(x: point.x - across.x * width / 2, y: point.y - across.y * width / 2))
        }
        return rounded(left + right.reversed(), [radius], steps: 3)
    }

    /// The same outline running counterclockwise, which tells its walls' outsides from their insides.
    static func counterclockwise(_ points: Points) -> Points {
        let area = points.indices.reduce(CGFloat(0)) { sum, i in
            let a = points[(i + points.count - 1) % points.count], b = points[i]
            return sum + a.x * b.y - b.x * a.y
        }
        return area > 0 ? points : points.reversed()
    }

    /// Finds the point a distance along a path.
    struct Ruler {
        private let path: Points
        private var marks: [CGFloat] = [0]
        var length: CGFloat { marks[marks.count - 1] }

        init(_ path: Points) {
            self.path = path
            for i in 1..<path.count { marks.append(marks[i - 1] + hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y)) }
        }

        /// Past the last point it goes on in the last stretch's direction.
        func point(at distance: CGFloat) -> CGPoint {
            var i = 1
            while i < path.count - 1, marks[i] < distance { i += 1 }
            let stretch = marks[i] - marks[i - 1], share = stretch > 0 ? (distance - marks[i - 1]) / stretch : 0
            return CGPoint(x: path[i - 1].x + (path[i].x - path[i - 1].x) * share, y: path[i - 1].y + (path[i].y - path[i - 1].y) * share)
        }
    }
}

/// How a mark's parts move with its turn: 0 while it lies one sheet down, 1 once it stands on top, up to 2 as it leaves.
enum GlassMotion {
    /// How fast every part still moves as it reaches its end, and the turn at which the first one starts.
    private static let carry = 1.5, start = 0.08

    /// From 0 to 1 in one movement. A part starts once `late` has passed, and every part reaches 1 exactly at turn 1, still
    /// moving; past it the part goes on at that same speed. So the spring's overshoot is the end of the rise, not a second
    /// movement after a stop, and it dies out before the mark leaves.
    static func arrive(_ turn: Double, late: Double) -> Double {
        if turn >= 1 {
            let past = turn - 1
            return 1 + carry * past * exp(-pow(past / 0.12, 2))
        }
        let r = way(turn, late), speed = carry * (1 - start - late)
        return r * r * r * (10 - 15 * r + 6 * r * r + speed * (-4 + 7 * r - 3 * r * r))
    }

    /// A swell on the way that begins and ends without a jolt.
    static func swell(_ turn: Double, late: Double) -> Double {
        let r = way(turn, late)
        return 16 * r * r * (1 - r) * (1 - r)
    }

    /// From 0 to 1 between two turns, at rest at both.
    static func ease(_ turn: Double, _ from: Double, _ to: Double) -> Double {
        let t = min(max((turn - from) / (to - from), 0), 1)
        return t * t * t * (t * (6 * t - 15) + 10)
    }

    private static func way(_ turn: Double, _ late: Double) -> Double { min(max((turn - start - late) / (1 - start - late), 0), 1) }
}

/// One pane of a mark.
struct GlassPane: Sendable {
    /// What is written on a pane's front: it follows `late` after the pane.
    struct Ink: Sendable {
        var late = 0.0
        var colour = GlassMaterial.ink
        let shape: @Sendable (Double) -> [Outline.Points]
    }

    /// A logo in a pane, its middle there and its size, and the light it gives off.
    struct Logo: Sendable {
        let middle: CGPoint
        let size: CGFloat
        let glow: Color
    }

    let glass: GlassMaterial
    /// How far towards the viewer it stands from the sheet's diagonal, and how thick it is.
    let y: CGFloat
    let thickness: CGFloat
    /// How long it waits before it rises.
    var late: Double
    /// How far above its place it starts, for what comes down into it or, below 0, slides up.
    var lift: CGFloat
    /// How far from the sheet's middle it lies while it waits.
    let lay: CGFloat
    /// All its walls in one tone: on a bent rod, bright ones would come and go along it.
    let isPlain: Bool
    /// Its outlines at 0 to 1 of the way.
    let shape: @Sendable (Double) -> [Outline.Points]
    let inks: [Ink]
    let logo: Logo?

    init(_ glass: GlassMaterial, y: CGFloat, thickness: CGFloat = 12, late: Double = 0, lift: CGFloat = 0, lay: CGFloat = 0, isPlain: Bool = false,
         inks: [Ink] = [], logo: Logo? = nil, shape: @escaping @Sendable (Double) -> [Outline.Points]) {
        self.glass = glass
        self.y = y
        self.thickness = thickness
        self.late = late
        self.lift = lift
        self.lay = lay
        self.isPlain = isPlain
        self.shape = shape
        self.inks = inks
        self.logo = logo
    }

    /// Where a pane is at one turn: hinged on its foot, from lying on its back to standing.
    struct Pose {
        /// From the pane's own coordinates to the drawing's.
        let front: CGAffineTransform
        /// From its front to its far side.
        let depth: CGVector
    }

    /// `reach` is the height of the whole mark, whose middle lies on the sheet's.
    func pose(at turn: Double, reach: CGFloat) -> Pose {
        let way = GlassMotion.arrive(turn, late: late), swell = GlassMotion.swell(turn, late: late)
        let angle = way * .pi / 2, flat = cos(angle), upright = sin(angle), tall = 1 + 0.1 * swell, deep = thickness * (0.45 + 0.55 * way)
        let y = (reach / 2 + lay) * (1 - way) + self.y * way, gone = pow(max(0, turn - 1), 2)
        let up = deep * (1 - way) + 7 * swell + gone * (6 + self.y * 0.25) + lift * upright * (1 - GlassMotion.arrive(turn, late: late + 0.06))
        return Pose(front: CGAffineTransform(a: 0.86, b: 0.48, c: 0.86 * flat * tall, d: (-0.48 * flat - upright) * tall, tx: -0.86 * y, ty: 0.48 * y - up),
                    depth: CGVector(dx: deep * 0.86 * upright, dy: deep * (flat - 0.48 * upright)))
    }

    /// Its outlines as they are seen, in the drawing's coordinates.
    func outlines(at turn: Double, in pose: Pose) -> [Outline.Points] {
        shape(GlassMotion.arrive(turn, late: late + 0.08)).map { Outline.counterclockwise($0).map { $0.applying(pose.front) } }
    }
}

/// A mark of the stack: its panes, and where they stand. Every mark shares one middle and, as near as its shape allows, one
/// size: both are measured on its outlines, so none is placed by eye.
struct GlassMark: Sendable {
    let panes: [GlassPane]
    /// The colour of the light it throws on its sheet, and whether that runs out from it in lines.
    let glow: Color
    let isConnected: Bool
    /// Room to look as large as a solid mark, for one with air between its panes.
    let isOpen: Bool

    /// How tall it is, how much it is scaled, and where its foot is as it stands and as it lies.
    let reach: CGFloat
    let scale: CGFloat
    let standing: CGPoint
    let lying: CGPoint

    /// The middle every mark stands around, in the drawing's coordinates, and the middle of the sheet it lies on.
    static let middle = CGPoint(x: 240, y: 74)
    static let sheetMiddle = CGPoint(x: 240, y: 115.8)
    /// The side of the square a mark is as large as, the tallest it gets, and how far it may be scaled for that.
    private static let side: CGFloat = 126, tallest: CGFloat = 152, scales: ClosedRange<CGFloat> = 0.8...1.16

    init(_ panes: [GlassPane], glow: Color = Palette.text, isConnected: Bool = false, isOpen: Bool = false) {
        self.panes = panes
        self.glow = glow
        self.isConnected = isConnected
        self.isOpen = isOpen
        let reach = panes.flatMap { $0.shape(1).joined().map(\.y) }.max() ?? 0
        let stands = Self.bounds(of: panes, at: 1, reach: reach), lies = Self.bounds(of: panes, at: 0, reach: reach)
        let fair = (isOpen ? 1.08 : 1) * Self.side / sqrt(stands.width * stands.height)
        let scale = min(min(max(fair, Self.scales.lowerBound), Self.scales.upperBound), Self.tallest / stands.height)
        self.reach = reach
        self.scale = scale
        standing = CGPoint(x: Self.middle.x - scale * stands.midX, y: Self.middle.y - scale * stands.midY)
        lying = CGPoint(x: Self.sheetMiddle.x - scale * lies.midX, y: Self.sheetMiddle.y - 3 - scale * lies.midY)
    }

    /// Where its foot is at a turn.
    func foot(at turn: Double) -> CGPoint {
        let way = GlassMotion.arrive(turn, late: 0)
        return CGPoint(x: lying.x + (standing.x - lying.x) * way, y: lying.y + (standing.y - lying.y) * way)
    }

    /// What it covers at a turn, in the drawing's coordinates.
    func bounds(at turn: Double) -> CGRect {
        let foot = foot(at: turn), bounds = Self.bounds(of: panes, at: turn, reach: reach, whole: false)
        return CGRect(x: foot.x + scale * bounds.minX, y: foot.y + scale * bounds.minY, width: scale * bounds.width, height: scale * bounds.height)
    }

    /// `whole` measures each pane's finished outline, whatever its details still do.
    private static func bounds(of panes: [GlassPane], at turn: Double, reach: CGFloat, whole: Bool = true) -> CGRect {
        var low = CGPoint(x: CGFloat.infinity, y: .infinity), high = CGPoint(x: -CGFloat.infinity, y: -.infinity)
        for pane in panes {
            let pose = pane.pose(at: turn, reach: reach)
            let outlines = whole ? pane.shape(1).map { $0.map { $0.applying(pose.front) } } : pane.outlines(at: turn, in: pose)
            for front in outlines.joined() {
                for point in [front, CGPoint(x: front.x + pose.depth.dx, y: front.y + pose.depth.dy)] {
                    low = CGPoint(x: min(low.x, point.x), y: min(low.y, point.y))
                    high = CGPoint(x: max(high.x, point.x), y: max(high.y, point.y))
                }
            }
        }
        return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }
}

// MARK: - Drawing

extension GlassMark {
    /// Draws the mark at a turn on its sheet, in the drawing's coordinates. `logo` is what its logo pane carries.
    func draw(in sheet: GraphicsContext, at turn: Double, logo: GraphicsContext.ResolvedSymbol?) {
        var context = sheet
        let foot = foot(at: turn), way = GlassMotion.arrive(turn, late: 0)
        drawLight(in: context, foot: foot, turn: turn, way: way)
        context.opacity *= 0.42 + 0.58 * GlassMotion.ease(turn, 0, 0.45)
        context.translateBy(x: foot.x, y: foot.y)
        context.scaleBy(x: scale, y: scale)
        // Faded as one, or its panes would show through each other.
        context.drawLayer { layer in
            for pane in panes { pane.draw(in: layer, at: turn, reach: reach, logo: logo) }
        }
    }

    /// Its shadow, the light that falls through it, and a service's light running out over the sheet.
    private func drawLight(in context: GraphicsContext, foot: CGPoint, turn: Double, way: Double) {
        var sheet = context
        sheet.concatenate(StackLines.onFace)
        // Where the foot is on the sheet, from the sheet's middle.
        let across = (foot.x - Self.sheetMiddle.x) / 1.72, down = (foot.y - Self.sheetMiddle.y) / 0.96, middle: CGFloat = 92.5
        let x = down + across, y = down - across
        func patch(_ dx: CGFloat, _ dy: CGFloat, _ width: CGFloat, _ height: CGFloat, _ gradient: Gradient) {
            var patch = sheet
            patch.translateBy(x: middle + (x + dx) * way, y: middle + (y + dy) * way)
            patch.scaleBy(x: width, y: height)
            patch.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 1))
        }
        let soft: CGFloat = 1.18
        patch(18, -8, (56 + (isOpen || isConnected ? 4 : -6) * way) * soft, (46 - 18 * way) * soft, GlassMaterial.glow(Palette.field, min(0.4 + 0.4 * way, 1)))
        patch(34, -34, 40, 18, GlassMaterial.glow(glow, max(0.26 * way, 0)))
        if isConnected { drawLines(in: sheet, from: CGPoint(x: middle + x, y: middle + y), turn: turn) }
    }

    /// Where the lines leave the dock, bend and end, along the sheet from the dock's foot.
    private static let lines: [(start: CGFloat, bend: CGFloat, end: CGFloat, reach: CGFloat)] = [(-36, 26, -62, 66), (-12, 20, -24, 76), (12, 26, 24, 70), (36, 20, 58, 60)]

    private func drawLines(in sheet: GraphicsContext, from foot: CGPoint, turn: Double) {
        for (i, line) in Self.lines.enumerated() {
            let way = GlassMotion.arrive(turn, late: 0.2 + 0.02 * Double(i))
            guard way > 0.001 else { continue }
            let path = [CGPoint(x: line.start, y: 14), CGPoint(x: line.start, y: line.bend),
                        CGPoint(x: line.end, y: line.bend + abs(line.end - line.start)), CGPoint(x: line.end, y: line.reach)]
                .map { CGPoint(x: foot.x + $0.x, y: foot.y + $0.y) }
            let ruler = Outline.Ruler(path), end = ruler.point(at: ruler.length * way)
            let drawn = Path { p in
                p.move(to: path[0])
                // The bends passed so far, then where the light has come to.
                var gone: CGFloat = 0
                for j in 1..<path.count - 1 {
                    gone += hypot(path[j].x - path[j - 1].x, path[j].y - path[j - 1].y)
                    if gone < ruler.length * way { p.addLine(to: path[j]) }
                }
                p.addLine(to: end)
            }
            var light = sheet
            light.opacity *= min(way * 4, 1)
            for (width, share) in [(16.0, 0.08), (11.0, 0.12), (7.0, 0.18)] {
                var halo = light
                halo.opacity *= share
                halo.stroke(drawn, with: .color(glow), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            light.stroke(drawn, with: .color(glow), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            let radius = 5 * way
            light.fill(Path(ellipseIn: CGRect(x: end.x - radius, y: end.y - radius, width: 2 * radius, height: 2 * radius)), with: .color(glow))
        }
    }
}

private extension GlassPane {
    func draw(in context: GraphicsContext, at turn: Double, reach: CGFloat, logo symbol: GraphicsContext.ResolvedSymbol?) {
        let pose = pose(at: turn, reach: reach), outlines = outlines(at: turn, in: pose)
        let front = Path(lines: outlines), back = front.offsetBy(dx: pose.depth.dx, dy: pose.depth.dy), box = front.boundingRect
        context.fill(back, with: .color(glass.back))
        context.stroke(back, with: .color(GlassMaterial.backEdge), lineWidth: 1.2)
        let walls = walls(of: outlines, depth: pose.depth)
        context.fill(walls.side, with: .color(glass.side))
        context.fill(walls.top, with: .color(glass.top))
        let corner = CGPoint(x: box.minX, y: box.maxY), far = CGPoint(x: box.maxX, y: box.minY)
        context.fill(front, with: .linearGradient(glass.face, startPoint: corner, endPoint: far))

        var inside = context
        inside.clip(to: front)
        // A soft line inside the edge, from three thin ones: a blur would cost as much as all the rest.
        var bevel = inside
        bevel.opacity *= 0.42
        for width in [3.0, 6.5, 11.0] { bevel.stroke(front, with: .color(glass.bevel), lineWidth: width) }
        inside.concatenate(pose.front)
        if let logo {
            inside.fill(Path(ellipseIn: CGRect(x: logo.middle.x - 64, y: logo.middle.y - 64, width: 128, height: 128)),
                        with: .radialGradient(GlassMaterial.glow(logo.glow, 0.34), center: logo.middle, startRadius: 0, endRadius: 64))
        }
        let band = -78 + 95 * GlassMotion.ease(turn, 0.4 + late, 1.04)
        inside.fill(Path(lines: [[CGPoint(x: band - 90, y: -10), CGPoint(x: band - 26, y: -10), CGPoint(x: band + 34, y: 115), CGPoint(x: band - 30, y: 115)]]),
                    with: .color(glass.shine))
        if let logo, let symbol {
            var upright = inside
            upright.translateBy(x: logo.middle.x, y: logo.middle.y)
            upright.scaleBy(x: 1, y: -1)
            upright.draw(symbol, in: CGRect(x: -logo.size / 2, y: -logo.size / 2, width: logo.size, height: logo.size))
        }

        var written = context
        written.concatenate(pose.front)
        for ink in inks { written.fill(Path(lines: ink.shape(GlassMotion.arrive(turn, late: late + 0.06 + ink.late)).map(Outline.counterclockwise)), with: .color(ink.colour)) }
        context.stroke(front, with: .linearGradient(glass.rim, startPoint: corner, endPoint: far), style: StrokeStyle(lineWidth: 2.4, lineJoin: .round))
    }

    /// The walls between front and far side that face the viewer.
    func walls(of outlines: [Outline.Points], depth: CGVector) -> (top: Path, side: Path) {
        var top = Path(), side = Path()
        for outline in outlines {
            for i in outline.indices {
                let a = outline[i], b = outline[(i + 1) % outline.count], along = CGVector(dx: b.x - a.x, dy: b.y - a.y)
                guard along.dy * depth.dx - along.dx * depth.dy < 0 else { continue }
                let wall = [a, b, CGPoint(x: b.x + depth.dx, y: b.y + depth.dy), CGPoint(x: a.x + depth.dx, y: a.y + depth.dy)]
                if !isPlain, along.dx < 0, -along.dx / 0.86 > abs(along.dy) * 0.8 { top.add(wall) } else { side.add(wall) }
            }
        }
        return (top, side)
    }
}

private extension Path {
    init(lines outlines: [Outline.Points]) {
        self.init()
        for outline in outlines { add(outline) }
    }

    mutating func add(_ outline: Outline.Points) {
        addLines(outline)
        closeSubpath()
    }
}
