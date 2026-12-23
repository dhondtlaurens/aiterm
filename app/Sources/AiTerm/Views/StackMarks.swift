import SwiftUI
import AiTermUI
import AiTermCore

/// What a sheet of a pane's stack carries: its step's sign, or the mark of what was chosen in it.
enum StackMark: Hashable {
    case sign(StackSign)
    case agent(SessionAgent)
    case brand(Brand)
}

/// The steps' own signs.
enum StackSign: CaseIterable {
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
}

extension StackMark {
    /// The mark in glass. Each is measured once, the first time it is drawn.
    @MainActor var glass: GlassMark {
        if let known = Self.measured[self] { return known }
        let mark = switch self {
        case .sign(let sign): sign.glass
        case .agent(let agent): Self.glass(agent)
        case .brand(let brand): Self.glass(brand)
        }
        Self.measured[self] = mark
        return mark
    }

    @MainActor private static var measured: [StackMark: GlassMark] = [:]

    /// The logo it carries, drawn `size` large.
    @MainActor @ViewBuilder func logo(size: CGFloat) -> some View {
        switch self {
        case .sign: EmptyView()
        case .agent(let agent): VendorLogo(agent: agent, size: size)
        case .brand(let brand): Icon(.brand(brand), size: size)
        }
    }

    /// An agent looks out from before its maker's pane.
    @MainActor private static func glass(_ agent: SessionAgent) -> GlassMark {
        let art = VendorLogo.glass(agent)
        return GlassMark([tile(x: 14, y: -26, lay: -12, glow: art.glow, scale: art.scale), .head(x: 4, y: 46, scale: 1.02, late: 0.13, lay: 44)],
                         glow: art.glow, isOpen: true)
    }

    /// A service is connected: its pane drops into a dock, and its light runs out over the sheet.
    private static func glass(_ brand: Brand) -> GlassMark {
        // GitHub's mark is monochrome, so it lights its glass in the ink every monochrome logo does.
        let glow = brand == Palette.github ? Palette.text : brand.color
        let scale: CGFloat = brand == Palette.jira ? 0.9 : brand == Palette.gitlab ? 1.04 : 1
        let dock = Outline.box(-62, 0, 62, 20, 7)
        var tile = tile(x: 0, y: -4, up: 9, lay: -8, glow: glow, scale: scale)
        tile.late = 0.04
        tile.lift = 30
        return GlassMark([
            GlassPane(.smoked, y: -18, thickness: 14, lay: 8) { _ in [dock] },
            tile,
            GlassPane(.milky, y: 13, thickness: 15, late: 0.02, lay: 8, inks: [
                .init(late: 0.2, colour: glow) { [Outline.pill(-mix(5, 30, $0), 7.5, mix(5, 30, $0), 12.5)] },
            ]) { _ in [dock] },
        ], glow: glow, isConnected: true)
    }

    /// The pane a logo sits in.
    private static func tile(x: CGFloat, y: CGFloat, up: CGFloat = 0, lay: CGFloat, glow: Color, scale: CGFloat) -> GlassPane {
        let outline = Outline.box(x - 48, up, x + 48, up + 96, 25)
        return GlassPane(.clear, y: y, thickness: 15, lay: lay, logo: .init(middle: CGPoint(x: x, y: up + 48), size: 63 * scale, glow: glow)) { _ in [outline] }
    }
}

/// Between two lengths, `share` of the way.
private func mix(_ from: CGFloat, _ to: CGFloat, _ share: Double) -> CGFloat { from + (to - from) * share }

private func points(_ points: (CGFloat, CGFloat)...) -> Outline.Points { points.map { CGPoint(x: $0.0, y: $0.1) } }

private extension GlassPane {
    /// An agent: a head with two eyes that open.
    static func head(_ glass: GlassMaterial = .milky, x: CGFloat, y: CGFloat, scale: CGFloat, late: Double = 0, lift: CGFloat = 0, lay: CGFloat,
                     ink: Color = GlassMaterial.ink) -> GlassPane {
        @Sendable func placed(_ points: Outline.Points) -> Outline.Points { points.map { CGPoint(x: x + $0.x * scale, y: $0.y * scale) } }
        let outline = placed(Outline.box(-32, 0, 32, 52, 19))
        return GlassPane(glass, y: y, thickness: 26 * scale, late: late, lift: lift, lay: lay, inks: [
            .init(late: 0.12, colour: ink) { open in
                let half = mix(4.5, 10, open)
                return [-11.5, 11.5].map { eye in placed(Outline.pill(eye - 4.6, 26 - half, eye + 4.6, 26 + half)) }
            },
        ]) { _ in [outline] }
    }
}

/// A tick whose long end is drawn last.
private func tick(from start: CGPoint, by corner: CGPoint, to end: CGPoint, _ width: CGFloat, _ radius: CGFloat, _ share: Double) -> Outline.Points {
    let drawn = mix(0.3, 1, share)
    return Outline.stroke([start, corner, CGPoint(x: corner.x + (end.x - corner.x) * drawn, y: corner.y + (end.y - corner.y) * drawn)], width, radius)
}

private extension StackSign {
    var glass: GlassMark {
        switch self {
        case .branch: GlassSigns.branch
        case .merge: GlassSigns.merge
        case .prompt: GlassSigns.prompt
        case .done: GlassSigns.done
        case .signal: GlassSigns.signal
        case .clock: GlassSigns.clock
        case .agents: GlassSigns.agents
        case .folder: GlassSigns.folder
        case .archive: GlassSigns.archive
        case .chat: GlassSigns.chat
        case .plug: GlassSigns.plug
        case .panels: GlassSigns.panels
        case .backpack: GlassSigns.backpack
        case .divider: GlassSigns.divider
        case .shield: GlassSigns.shield
        }
    }
}

/// The signs' panes, from back to front: smoked glass says where, milky glass says what.
private enum GlassSigns {
    /// A trunk, and a line that leaves it in one soft bend; the knots close it off.
    static var branch: GlassMark {
        let trunk = Outline.rod(points((-32, 17), (-32, 82)), 13)
        let line = points((-32, 20), (-32, 26)) + Outline.bow(-10, 26, 22, 180, 90, steps: 8).dropFirst()
            + Outline.bow(10, 70, 22, 270, 360, steps: 8) + points((32, 74))
        func knot(_ x: CGFloat, _ y: CGFloat, late: Double) -> GlassPane {
            let ring = Outline.disc(x, y, 18)
            return GlassPane(.milky, y: 6, thickness: 16, late: late, inks: [.init(late: 0.05) { [Outline.dot(x, y, 7.5 * $0)] }]) { _ in [ring] }
        }
        return GlassMark([
            GlassPane(.smoked, y: 0, thickness: 10) { _ in [trunk] },
            GlassPane(.milky, y: 1, thickness: 10, late: 0.06) { [Outline.rod(line, 13, share: $0, steps: 30)] },
            knot(-32, 18, late: 0.02), knot(-32, 82, late: 0.1), knot(32, 78, late: 0.18),
        ])
    }

    /// Two lines that flow into one; the arrow climbs last.
    static var merge: GlassMark {
        let side = points((33, 7)) + Outline.bend(from: CGPoint(x: 33, y: 12), to: CGPoint(x: 0, y: 64))
        let line = points((-33, 7)) + Outline.bend(from: CGPoint(x: -33, y: 12), to: CGPoint(x: 0, y: 60)) + points((0, 74))
        let arrow = Outline.rounded(points((-27, 68), (27, 68), (0, 102)), [8, 8, 6])
        return GlassMark([
            GlassPane(.smoked, y: 0, isPlain: true) { [Outline.rod(side, 14, share: $0, steps: 26)] },
            GlassPane(.milky, y: 2, late: 0.06) { [Outline.rod(line, 14, share: $0, steps: 30)] },
            GlassPane(.milky, y: 5, thickness: 16, late: 0.16, lift: -22) { _ in [arrow] },
        ])
    }

    static var prompt: GlassMark {
        let window = Outline.box(-56, 0, 56, 90, 17), chevron = Outline.stroke(points((-32, 75), (-7, 56), (-32, 27)), 14, 4)
        return GlassMark([
            GlassPane(.smoked, y: -6, thickness: 14) { _ in [window] },
            GlassPane(.milky, y: 3, thickness: 7, late: 0.1) { _ in [chevron] },
            GlassPane(.milky, y: 3, thickness: 7, late: 0.17) { [Outline.pill(5, 17, mix(20, 40, $0), 31)] },
        ])
    }

    static var done: GlassMark {
        let ring = Outline.disc(0, 47, 47)
        return GlassMark([
            GlassPane(.smoked, y: -8, thickness: 13) { _ in [ring] },
            GlassPane(.milky, y: 3, thickness: 9, late: 0.1) {
                [tick(from: CGPoint(x: -28, y: 51), by: CGPoint(x: -5, y: 32), to: CGPoint(x: 34, y: 84), 18, 5, $0)]
            },
        ])
    }

    /// A mast with a light on top; the waves leave it to both sides, the near ones first.
    static var signal: GlassMark {
        let mast = Outline.rod(points((0, 7), (0, 56)), 13), light = Outline.disc(0, 58, 14)
        @Sendable func waves(_ radius: CGFloat, _ half: CGFloat) -> [Outline.Points] {
            [Outline.bow(0, 58, radius, -half, half), Outline.bow(0, 58, radius, 180 - half, 180 + half)].map { Outline.rod($0, 13) }
        }
        return GlassMark([
            GlassPane(.smoked, y: 0, thickness: 11) { _ in [mast] },
            GlassPane(.smoked, y: 0, thickness: 11, late: 0.19) { waves(mix(34, 60, $0), 40) },
            GlassPane(.milky, y: 2, late: 0.11) { waves(mix(18, 36, $0), 42) },
            GlassPane(.milky, y: 6, thickness: 18, late: 0.04) { _ in [light] },
        ])
    }

    /// The hands run round as it rises.
    static var clock: GlassMark {
        let back = Outline.disc(4, 47, 45), face = Outline.disc(-4, 45, 45)
        @Sendable func hand(_ angle: CGFloat, _ length: CGFloat) -> [Outline.Points] {
            [Outline.rod(points((-4, 45)) + [Outline.bow(-4, 45, length, angle, angle, steps: 1)[0]], 8, steps: 4)]
        }
        return GlassMark([
            GlassPane(.smoked, y: -14) { _ in [back] },
            GlassPane(.milky, y: 12, inks: [.init { hand(90 + 330 * (1 - $0), 29) }, .init(late: 0.05) { hand(-30 + 110 * (1 - $0), 20) }]) { _ in [face] },
        ])
    }

    /// Three of them, each its own size: they come together, they do not line up.
    static var agents: GlassMark {
        GlassMark([
            .head(.smoked, x: 30, y: -44, scale: 1.02, late: 0.05, lay: -30, ink: Palette.text),
            .head(x: -32, y: 6, scale: 1.34, lay: 14),
            .head(x: 47, y: 40, scale: 0.78, late: 0.15, lift: 14, lay: 36),
        ], isOpen: true)
    }

    static var folder: GlassMark {
        let back = Outline.rounded(points((-52, 0), (52, 0), (52, 78), (4, 78), (-6, 92), (-52, 92)), [6, 6, 10, 4, 6, 9])
        let paper = Outline.box(-38, 20, 40, 76, 5), front = Outline.box(-54, 0, 50, 58, 10)
        return GlassMark([
            GlassPane(.smoked, y: -15) { _ in [back] },
            GlassPane(.milky, y: -1, thickness: 4, late: 0.12, lift: -34, inks: [.init(late: 0.1) { [Outline.pill(-28, 64, mix(-18, 22, $0), 69)] }]) { _ in [paper] },
            GlassPane(.milky, y: 13, late: 0.05) { _ in [front] },
        ])
    }

    static var archive: GlassMark {
        let back = Outline.box(-47, 0, 47, 60, 7), front = Outline.box(-48, 0, 46, 54, 8), lid = Outline.box(-56, 58, 54, 82, 7)
        return GlassMark([
            GlassPane(.smoked, y: -12) { _ in [back] },
            GlassPane(.milky, y: 10, thickness: 14, late: 0.04, inks: [
                .init(late: 0.12) { [Outline.pill(-1 - mix(8, 17, $0), 24, -1 + mix(8, 17, $0), 34)] },
            ]) { _ in [front] },
            GlassPane(.milky, y: 15, thickness: 32, late: 0.15, lift: 24) { _ in [lid] },
        ])
    }

    static var chat: GlassMark {
        let back = Outline.box(-28, 20, 54, 92, 18)
        let front = Outline.rounded(points((-54, 17), (-38, 17), (-38, 0), (-16, 17), (36, 17), (36, 82), (-54, 82)), [18, 1, 3, 1, 18, 18, 18])
        func dot(_ x: CGFloat, late: Double) -> GlassPane.Ink { .init(late: late) { [Outline.dot(x, 50, mix(2.5, 7, $0))] } }
        return GlassMark([
            GlassPane(.smoked, y: -14) { _ in [back] },
            GlassPane(.milky, y: 14, late: 0.06, inks: [dot(-31, late: 0.03), dot(-9, late: 0.08), dot(13, late: 0.13)]) { _ in [front] },
        ])
    }

    static var plug: GlassMark {
        let left = Outline.box(-25, 62, -12, 98, 4), right = Outline.box(12, 62, 25, 98, 4), cord = Outline.box(-8, 0, 8, 34, 3)
        let body = Outline.rounded(points((-39, 72), (-39, 45), (-17, 27), (17, 27), (39, 45), (39, 72)), [7, 22, 12, 12, 22, 7])
        return GlassMark([
            GlassPane(.smoked, y: -1, thickness: 11, late: 0.15, lift: -30) { _ in [left] },
            GlassPane(.smoked, y: -1, thickness: 11, late: 0.2, lift: -30) { _ in [right] },
            GlassPane(.smoked, y: 0) { _ in [cord] },
            GlassPane(.milky, y: 7, thickness: 17, late: 0.06) { _ in [body] },
        ])
    }

    static var panels: GlassMark {
        let window = Outline.box(-56, 0, 56, 88, 14), bar = Outline.box(-56, 2, -14, 86, 10)
        func row(_ y: CGFloat, late: Double) -> GlassPane.Ink { .init(late: late) { [Outline.pill(-48, y, mix(-38, -22, $0), y + 8)] } }
        return GlassMark([
            GlassPane(.smoked, y: -8, inks: [.init(late: 0.1, colour: GlassMaterial.etched) { [Outline.box(-10, 14, mix(8, 42, $0), 74, 6)] }]) { _ in [window] },
            GlassPane(.milky, y: 13, late: 0.08, inks: [row(62, late: 0.02), row(44, late: 0.07), row(26, late: 0.12)]) { _ in [bar] },
        ])
    }

    static var backpack: GlassMark {
        let back = Outline.rounded(points((-20, 78), (-20, 104), (28, 104), (28, 78), (48, 70), (48, 0), (-40, 0), (-40, 70)), [2, 12, 12, 2, 18, 10, 10, 18])
        let body = Outline.rounded(points((-45, 0), (39, 0), (39, 86), (-45, 86)), [12, 12, 34, 34]), pocket = Outline.box(-33, 4, 27, 43, 11)
        return GlassMark([
            GlassPane(.smoked, y: -13, thickness: 11) { _ in [back] },
            GlassPane(.milky, y: 5, thickness: 13, late: 0.05, inks: [
                .init(late: 0.12) { [Outline.pill(-3 - mix(6, 18, $0), 60, -3 + mix(6, 18, $0), 68)] },
            ]) { _ in [body] },
            GlassPane(.milky, y: 20, thickness: 13, late: 0.12, inks: [.init(late: 0.08) { [Outline.pill(-23, 27, mix(-12, 17, $0), 33)] }]) { _ in [pocket] },
        ])
    }

    /// Two rows, and the rule that comes between them.
    static var divider: GlassMark {
        func row(_ y: CGFloat, late: Double) -> GlassPane {
            let outline = Outline.box(-45, y, 45, y + 29, 9)
            return GlassPane(.smoked, y: 0, thickness: 13, late: late, inks: [
                .init(late: 0.1, colour: Palette.text) { [Outline.dot(-30, y + 14.5, 5 * $0), Outline.pill(-17, y + 11, mix(-7, 30, $0), y + 18)] },
            ]) { _ in [outline] }
        }
        return GlassMark([row(0, late: 0), row(65, late: 0.1), GlassPane(.milky, y: 8, thickness: 26, late: 0.17) { [Outline.pill(-mix(24, 60, $0), 40, mix(24, 60, $0), 52)] }])
    }

    static var shield: GlassMark {
        func outline(_ x: CGFloat) -> Outline.Points {
            // From the point at the foot to the right shoulder; the left is its mirror.
            let edge = (0...6).map { step -> CGPoint in
                let t = CGFloat(step) / 6, bend = t * (1 - t), end = t * t
                return CGPoint(x: 80 * bend + 42 * end, y: 28 * bend + 50 * end)
            }
            let half: Outline.Points = edge + points((42, 80), (38, 85))
            let right: Outline.Points = half.map { CGPoint(x: x + $0.x, y: $0.y) }
            let left: Outline.Points = half.dropFirst().reversed().map { CGPoint(x: x - $0.x, y: $0.y) }
            return right + points((x, 98)) + left
        }
        let back = outline(5), front = outline(-4)
        return GlassMark([
            GlassPane(.smoked, y: -13) { _ in [back] },
            GlassPane(.milky, y: 12, late: 0.05, inks: [.init(late: 0.08) {
                [tick(from: CGPoint(x: -22.85, y: 53.05), by: CGPoint(x: -10.25, y: 39.4), to: CGPoint(x: 12.85, y: 66.7), 11, 3.3, $0)]
            }]) { _ in [front] },
        ])
    }
}
