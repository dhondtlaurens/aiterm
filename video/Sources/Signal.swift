import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// Crops in native points. Agents and Prompt use the sheet's one-column
/// layout, so they have exactly the same width as the trigger's cards.
private enum SignalCard {
    static let source = box(64, 180, 588, 153)
    static let query = box(64, 349, 588, 233)
    static let preview = box(668, 180, 276, 132)
    static let agents = box(24, 180, 588, 195)
    static let prompt = box(24, 180, 588, 275)
    static let method = box(64, 180, 588, 87)
    static let done = box(64, 283, 588, 164)
    static let then = box(64, 463, 588, 108)
}

@MainActor
private struct SignalShot {
    let time: Double
    let turns = [Edit.trigger, Edit.agents, Edit.instructions, Edit.done]
    var step: Int { turns.filter { time >= $0 }.count + 1 }
    var arrival: Double { ease(time, Edit.signal + 0.11, Edit.signal + 0.82) }
    var trigger: Double { ease(time, Edit.trigger - 0.13, Edit.trigger + 0.48) }
    var query: Double { ease(time, 49.06, 49.88) }
    var match: Double { ease(time, 51.68, 52.22) }
    var cross: Double { ease(time, 52.87, Edit.agents + 0.09) }
    var wide: Double { ease(time, 57.12, 58.03) }
    var exit: Double { ease(time, Edit.save + 0.05, Edit.save + 0.67) }

    var start: Camera {
        var lens = Camera(-120, 157, 1455, pitch: 7, yaw: -18, roll: 4)
            .to(Camera(180, 207, 1235, pitch: -6, yaw: 6, roll: -2), arrival)
            .to(Camera(195, 212, 1096, pitch: -3, yaw: 3, roll: -1), ease(time, 46.87, 48.62))
            .to(Camera(147, 292, 1089, yaw: 3, roll: -1), trigger)
            .to(Camera(358, 381, 894, yaw: 1.5, at: point(1168, 536)), query)
        lens.centre.x += 962 * (1 - arrival)
        return lens
    }

    var finish: Camera {
        Camera(358, 376, 904, yaw: -2, at: point(707, 534))
            .to(Review.wide, wide)
            .to(Camera(504, 333, 1520, pitch: -18, roll: 2, at: point(846, 1660)), exit)
    }

    /// Keep a fixed centre for each card. As the GitHub mark passes over
    /// the result, the card passes below it and takes the reading position.
    func deck(_ step: Int) -> (Camera, [CGRect]) {
        switch step {
        case 2:
            let p = SignalCard.preview.centrePoint
            let at = glide(cross, point(1296, 546), point(707, 534), bend: -243)
            let first = Camera(p.x, p.y, 974, pitch: 6, yaw: -21, roll: 3, at: point(2249, 418))
            let next = Camera(p.x, p.y, mix(510, 581, cross), yaw: mix(-4, 3, cross), roll: -0.5, at: at)
            return (first.to(next, match), [SignalCard.preview])
        case 3:
            let p = SignalCard.agents.centrePoint
            let yaw = mix(-4, 0, ease(time, Edit.agents, Edit.instructions))
            return (Camera(p.x, p.y, 910, yaw: yaw, at: point(707, 534)), [SignalCard.agents])
        case 4:
            let p = SignalCard.prompt.centrePoint
            let yaw = mix(3, -1, ease(time, Edit.instructions, Edit.done))
            return (Camera(p.x, p.y, 899, yaw: yaw, at: point(707, 534)), [SignalCard.prompt])
        default: return (finish, [SignalCard.method, SignalCard.done, SignalCard.then])
        }
    }
}

extension Stage {
    func review() {
        let shot = SignalShot(time: time)
        let step = shot.step
        let paper = signalPlate(step)
        let camera = step < 3 ? shot.start : shot.finish
        let surround = 1 - ease(shot.query, 0, 0.8) + ease(shot.wide, 0.35, 0.92)
        let feather = step < 3 ? vec(502, 798, -(1 - shot.query), 1)
            : reserveColumn(beside: SignalCard.method, on: camera, dock: shot.wide)
        if surround > 0 {
            let change = StepChange(time - Edit.trigger, widths: (63.25, 98.25), previous: signalPlate(1))
            panel(paper, on: camera, alpha: surround, feather: feather, change: change)
        }
        if time < Edit.save { signalGlass(shot, on: camera, dock: paper.dock) }

        if step == 1 {
            let field = box(273, 275, 654, Size.control)
            focus(field, on: camera, alpha: shot.arrival * (1 - ease(time, Edit.trigger - 0.08, Edit.trigger)), feather: feather)
            caret(Edit.reviews.text(at: time), style: Typography.body, at: point(283, 281),
                  on: camera, alpha: during(time, 46.87, Edit.trigger, 0.12))
        }
        if step == 2 { writeQuery(shot, on: camera, in: paper) }
        if shot.match > 0 && shot.wide < 1 { cycle(shot) }
        if step == 2 { followMatch(shot, on: camera) }
        if step == 5 {
            let create = box(793.5, 622, 150.5, Size.control)
            press(create, on: camera, in: paper, at: Edit.save)
            let p = glide(ease(time, 57.16, 58.31), point(563, 474), point(create.maxX - 50, create.maxY - Space.snug), bend: -34)
            pointer(p, on: camera, click: Edit.save, alpha: during(time, 57.32, 58.81))
        }
    }

    private func signalPlate(_ step: Int, query: Review.Query? = nil) -> Plate {
        let text = Edit.reviews.text(at: time)
        let state: Review.Query = time < Edit.write ? .ready : time < Edit.match ? .writing : .matched
        let writing = query ?? (step == 2 ? state : .matched)
        let description = step == 2 ? Edit.filter.text(at: time) : ""
        return cached("signal-\(step)-\(text)-\(writing)-\(description)") {
            Artwork.pane(Review.sheet(step: step, name: text, query: writing,
                                      description: description, compact: step == 3 || step == 4))
        }
    }

    private func writeQuery(_ shot: SignalShot, on camera: Camera, in pane: Plate) {
        let match = shot.match
        if shot.query > 0 && match < 1 {
            let retract = camera.to(Camera(358, 381, 1220, pitch: 9, yaw: 25, roll: 3, at: point(632, 474)), match)
            let light = 1 - ease(match, 0.07, 0.89)
            for region in [SignalCard.source, SignalCard.query] {
                lift(pane, region, on: retract, rise: shot.query, alpha: light)
            }
        }
        if time < Edit.write {
            caret(Edit.filter.text(at: time), style: Typography.promptMono, at: point(91.5, 400), on: camera,
                  alpha: during(time, Edit.trigger + 0.22, Edit.write, 0.12))
        }
        writeButton(on: camera)
        insertFilters(on: camera)
    }

    /// Keep the right end still as the button makes room for its new
    /// label. Both captions and the spinning ring come from the real button.
    private func writeButton(on camera: Camera) {
        let t = time
        let progress = ease(t, Edit.write, Edit.write + 0.17) - ease(t, Edit.match - 0.02, Edit.match + 0.15)
        let normal = box(502.25, 365, 132.75, Size.menuRow)
        let busy = box(544.75, 365, 90.25, Size.menuRow)
        let button = mix(normal, busy, progress)
        let touch = during(t, Edit.write - 0.08, Edit.write + 0.10, 0.06)
        guard touch > 0 || progress > 0 else { return }
        let writing = signalPlate(2, query: .writing)
        if progress < 1 {
            draw(in: normal.insetBy(dx: -Space.hairline, dy: -Hairline.thickness),
                 on: camera, colour: Palette.surfaceRaised)
            let fill = Palette.button.mix(with: Palette.controlActive, by: touch)
            draw(in: button, on: camera, radius: Radius.control, colour: fill)
            draw(in: button, on: camera, radius: Radius.control, edge: Hairline.thickness,
                 colour: Palette.border, mode: .border)
            func title(_ area: CGRect, _ art: @autoclosure () -> Plate, _ alpha: Double) {
                guard alpha > 0 else { return }
                let label = area.insetBy(dx: Space.inset, dy: Space.tight)
                let target = label.offsetBy(dx: button.midX - area.midX, dy: 0)
                draw(art(), in: target, on: camera, crop: label, alpha: alpha, mode: .label,
                     outline: [Palette.button.rgba, Palette.text.rgba])
            }
            title(normal, signalPlate(2, query: .ready), 1 - ease(progress, 0.04, 0.58))
            title(busy, writing, ease(progress, 0.34, 0.91))
        }
        let slot = Space.inset + Space.tight
        let ring = box(busy.minX + Space.gap + Size.statusMark / 2 - slot / 2,
                       busy.midY - slot / 2, slot, slot)
        let turn = (t - Edit.write) * 2 * .pi / StatusMark.spinDuration
        draw(writing, in: ring.offsetBy(dx: button.midX - busy.midX, dy: 0), on: camera,
             crop: ring, alpha: ease(progress, 0.34, 0.91), colour: .clear, mode: .ring, params: vec(turn))
    }

    /// The example already contains the middle of the finished query.
    /// Slide that text over by the width of the prefix and bring the two
    /// new filters into view as the placeholder takes on the field's ink.
    private func insertFilters(on camera: Camera) {
        let p = ease(time, Edit.match - 0.14, Edit.match + 0.12)
        guard p > 0 && p < 1 else { return }
        let old = signalPlate(2, query: .writing)
        let written = signalPlate(2, query: .matched)
        let prefix = String(Review.rule.start.query.prefix { $0 != " " }) + " "
        let advance = (prefix as NSString).size(withAttributes: [.font: Typography.promptMono.nsFont]).width
        let line = box(87, 496, 492, Size.menuRow)
        draw(in: line, on: camera, colour: Palette.field)
        draw(old, in: line.offsetBy(dx: p * advance, dy: 0), on: camera, crop: line)
        let (head, rest) = line.divided(atDistance: advance, from: .minXEdge)
        draw(written, in: rest.offsetBy(dx: (p - 1) * advance, dy: 0), on: camera,
             crop: rest, alpha: ease(p, 0.22, 1))
        draw(written, in: head, on: camera, crop: head, alpha: ease(p, 0.87, 1))
        let note = box(79, 549, 516, Size.slot)
        draw(in: note, on: camera, colour: Palette.surfaceRaised)
        draw(old, in: note, on: camera, crop: note, alpha: 1 - ease(p, 0.12, 0.65))
        draw(written, in: note, on: camera, crop: note, alpha: ease(p, 0.45, 1))
    }

    private func followMatch(_ shot: SignalShot, on camera: Camera) {
        let approach = glide(ease(time, 49.76, 50.26), point(548, 452), point(601, 385), bend: 8)
        let p = glide(ease(time, 50.54, 51.21), approach, point(594, 505), bend: 15)
        let check = glide(shot.match, camera.project(p), point(927, 566), bend: -36)
        pointer(check, on: Camera(), click: Edit.write, alpha: during(time, 49.74, 52.83))
    }

    /// Move the text with its sheet. Leave a small interval between the
    /// outgoing and incoming cards so two sets of words never overlap.
    private func cycle(_ shot: SignalShot) {
        let index = shot.step
        let start = shot.turns[index - 2]
        let rise = ease(time, start, start + 0.43)
        let (current, cards) = shot.deck(index)
        let opacity = ease(shot.match, 0, 0.34)
        func drawCard(_ step: Int, on camera: Camera, in regions: [CGRect], by delta: Double, alpha: Double) {
            var lens = camera
            lens.centre.y += delta
            lens.pitch -= delta * 0.028
            aperture(feather: min(212, abs(delta)))
            let plate = signalPlate(step)
            for area in regions {
                lift(plate, area, on: lens, rise: 1 - shot.wide, alpha: alpha)
            }
            if step == 4 {
                caret(Review.rule.work.prompt, style: Typography.promptMono, at: point(51.5, 228), on: lens,
                      alpha: during(time, 55.05, 55.81, 0.09))
            }
            if step == 5 {
                caret(Review.rule.done.description, style: Typography.promptMono, at: point(91.5, 330), on: lens,
                      alpha: during(time, 56.51, 57.23, 0.09))
            }
            aperture()
        }
        if rise < 1 {
            let (last, old) = shot.deck(index - 1)
            func height(_ regions: [CGRect], _ lens: Camera) -> Double {
                (regions.last!.maxY - regions.first!.minY) * lens.scale
            }
            let travel = (height(old, last) + height(cards, current)) / 2 + Space.margin * current.scale
            drawCard(index-1, on: last, in: old, by: -travel * rise, alpha: 1 - ease(rise, 0.12, 0.94))
            drawCard(index, on: current, in: cards, by: travel * (1 - rise), alpha: ease(rise, 0.06, 0.88))
        } else {
            drawCard(index, on: current, in: cards, by: 0, alpha: opacity)
        }
    }

    private func signalGlass(_ m: SignalShot, on camera: Camera, dock: StackDock) {
        let t = time
        let marks: [StackMark] = [.sign(.signal), .brand(Palette.github), .sign(.agents), .sign(.prompt), .sign(.done)]
        let turn = m.turns.reduce(0.0) { $0 + ease(t, $1, $1 + 0.48) }
        let assembly = ([Edit.signal] + m.turns).reduce(0.0) {
            $0 + Motion.assembleSpring.value(target: 1.0, time: max(0, min(2, t - $1)))
        }
        let at = glide(m.arrival, Desk.menuLens.project(Desk.newSignal), point(377, 503), bend: 44)
        let size = mix(4200, 887, out(t, Edit.signal + 0.045, Edit.signal + 0.48)) + 25 * m.arrival
        let travel = glide(m.cross, point(393, 514), point(1625, 520), bend: 247)
        let rightSize = mix(1210, 1292, ease(t, 55.85, 56.51))
        let arc = Camera(0, 26, mix(914, rightSize, m.cross), at: travel)
        let lens = Camera(0, 23, size, pitch: 3 - 3 * m.arrival, yaw: -7 + 7 * m.arrival, at: at)
            .to(Camera(0, 25, 1370, at: point(263, 523)), m.query)
            .to(arc, m.match)
            .to(dock.lens(on: Review.wide), m.wide, rise: 94)
        let orbit = (-24 + 29 * ease(t, 46.32, 49.26) - 21 * m.query + 18 * m.match + 9 * m.cross
                     - 18 * ease(t, 53.7, 56.8)) * (1 - m.wide)
        let elevation = (-13 + 13 * ease(t, 46.1, 49.38) - 5 * m.query) * (1 - m.wide)
        let view = Isometry(orbit: orbit, elevation: elevation)
        // Let the last wave fall away before it reaches the name.
        aperture(top: -220, bottom: gate.maxY + 220, right: camera.project(point(64, 58)).x, feather: 147)
        let glow = t < Edit.trigger ? radio(marks[0].glass, at: assembly, view: view, on: lens) : queryLight
        aperture(dock, on: camera, fit: ease(m.wide, 0.15, 0.91))
        glass(marks, on: lens, step: turn, assembly: assembly,
              alpha: ease(t, Edit.signal + 0.045, Edit.signal + 0.245),
              spread: mix(1.38, 1, m.arrival), grid: mix(0.89, 0.38, m.wide),
              orbit: orbit, elevation: elevation, glow: glow)
        aperture()
    }

    /// A glint moves along the dock under the GitHub logo as the
    /// request goes out. Its position also drives the four connections.
    private var queryLight: GlassLight? {
        let power = during(time, Edit.write - 0.04, Edit.match + 0.28, 0.19)
        guard power > 0 else { return nil }
        let progress = unit(time, Edit.write - 0.03, Edit.match + 0.09)
        let x = mix(-51, 63, mix(progress, ease(progress, 0, 1), 0.28))
        return GlassLight(pane: 2, point: point(x, 10), radius: 17,
                          power: 0.82 * power, tint: Palette.accent)
    }

    /// Follow the round glass light on the tip of the signal mast.
    private func radio(_ mark: GlassMark, at turn: Double, view: Isometry, on lens: Camera) -> GlassLight? {
        let age = time - Edit.signal - 0.35
        guard age > 0, let lamp = mark.panes.last else { return nil }
        let bounds = lamp.shape(1).joined().reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        func pixel(_ dx: Double, _ dy: Double) -> CGPoint {
            let local = point(bounds.midX + dx, bounds.midY + dy)
            return lens.project(view.project(local, in: lamp, of: mark, at: turn))
        }
        let p = pixel(0, 0), x = pixel(1, 0), y = pixel(0, 1)
        let basis = vec(x.x - p.x, x.y - p.y, y.x - p.x, y.y - p.y)
        let tint = Palette.accent.mix(with: Palette.text, by: ease(age, 0.29, 1.47))
        let period = 0.46
        draw(in: gate, colour: tint, mode: .broadcast, params: vec(p.x, p.y, age, period), outline: [basis])
        let pulse = .pi * min(3, age / period)
        let power = during(age, 0, 3 * period + 0.25, 0.21) * (0.28 + 0.57 * pow(sin(pulse), 2))
        return GlassLight(pane: mark.panes.count - 1, point: bounds.centrePoint, radius: bounds.width * 0.83,
                          power: power, tint: Palette.accent)
    }

    /// Bring the lifted card through the light falling on the original
    /// sheet. It reaches full opacity before the surround falls away.
    func lift(_ pane: Plate, _ region: CGRect, on camera: Camera, rise: Double, alpha: Double = 1) {
        draw(pane, in: region, on: camera, crop: region, radius: Radius.group,
             edge: Hairline.thickness * rise, shadow: Space.block * rise, alpha: alpha * ease(rise, 0, 0.14))
    }
}
