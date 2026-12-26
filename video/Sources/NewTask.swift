import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

extension Stage {
    /// The glass branch starts at full scale next to the first step, comes
    /// home to the header, then the sheet rises as the next two steps open.
    func creation() {
        let t = time
        let wide = Camera(464, 280, 1146)
        let dock = ease(t, 1.98, 3.05)
        let gallery = ease(t, 3.9, 4.87)
        let solo = ease(t, 6.58, 7.72)
        let settle = ease(t, 8.41, 9.32)
        let prompt = ease(t, 9.34, 10.11)
        let full = ease(t, 12.37, 13.36)
        var camera = Camera(379, 213, 885, pitch: -6, yaw: -11, roll: -2.6)
            .to(Camera(387, 220, 858, pitch: -2, yaw: -4, roll: -0.5), ease(t, -0.72, 2.64))
            .to(wide, dock)
            .to(Camera(560, 128, 750), gallery)
            .to(Camera(312, 84, 296), solo)
            .to(wide, settle)
            .to(Camera(211, 255, 487, yaw: -3), prompt)
            .to(wide, full)

        let entrance = ease(t, -0.91, -0.12)
        camera.centre.x -= (1 - entrance) * 1420
        let step = t < Edit.next ? 1 : (t < Edit.promptStep ? 2 : 3)
        let who: AgentKind = t < Edit.choose ? .codex : .claude
        let name = Edit.name.text(at: t)
        let instruction = Edit.prompt.text(at: t)
        let pane = task(step: step, agent: who, name: name, prompt: instruction)
        if t > Edit.create + 0.06 {
            carryPrompt(pane, from: wide)
            return
        }
        let terminal = 1 - ease(t, 9.84, 10.02)
        let mask = step == 3 ? terminal : 1
        let opacity = 1 - ease(gallery, 0.02, 0.58) + ease(settle, 0.22, 0.93)
        let feather = vec(862, 1138, 1 - dock, mask)
        let onHeader = pane.dock.lens(on: camera)

        let change = StepChange(t - Edit.next, widths: (53.75, 61.75),
                                previous: task(step: 1, agent: who, name: name, prompt: instruction))
        let lift = during(t, 0.17, 2.76, 0.89)
        panel(pane, on: camera, alpha: opacity * entrance, feather: feather, change: change, recess: ease(lift, 0, 0.36))

        let marks: [StackMark] = [.sign(.branch), .agent(who.session), .sign(.prompt)]
        if t < 3.9 {
            let arc = ease(t, -0.66, 2.53)
            let lens = Camera(0, 27, mix(785, 842, arc), yaw: mix(-6, 1, dock),
                              at: point(1464 + 22 * arc + 31 * during(t, -0.26, 1.98, 0.85), 528 - 21 * arc)).to(onHeader, dock)
            let dt = max(0, t - Edit.next)
            let rise = Motion.assembleSpring.value(target: 1.0, time: max(0, min(2, 0.424 + 0.74 * t)))
            aperture(pane.dock, on: camera, fit: ease(dock, 0.48, 1))
            let spill = 0.11 * (1 - dock) + 0.58 * lift
            let lamp = Palette.text.mix(with: Palette.accent, by: spill)
            glass(marks, on: lens, step: ease(dt, 0, 0.39),
                  assembly: rise + Motion.assembleSpring.value(target: 1.0, time: dt),
                  alpha: opacity * ease(t, -1.12, -0.64), spread: 1 + 0.18 * (1 - ease(t, -0.25, 1.52)), grid: 0.68 - 0.34 * dock,
                  orbit: mix(-24, 4, arc) * (1 - dock), elevation: mix(-7, 1, arc) * (1 - dock),
                  lamp: spill > 0 ? lamp : nil, power: 0.83 * spill, glow: branchLight)
            aperture()
        }
        if t >= 3.9 && terminal > 0 {
            lineup(pane: pane, camera: camera, header: pane.dock.lens(on: wide), home: onHeader, gallery: gallery, solo: solo,
                   settle: settle, terminal: terminal)
        }

        press(box(780.5, 516, 123.5, Size.control), on: camera, in: pane, at: Edit.next)
        if step == 1 {
            fields(pane, on: camera, lift: lift, dock: dock, feather: feather, name: name, alpha: entrance)
            let arrival = ease(t, 2.54, 3.4)
            pointer(glide(arrival, point(602, 397), point(853, 536), bend: -14), on: camera,
                    click: Edit.next, alpha: ease(t, 2.55, 2.86))
        } else if step == 2 && t < 7 {
            let move = ease(t, 4.12, 6.14)
            let from = wide.project(point(853, 536))
            let to = camera.project(point(330, 234))
            pointer(glide(move, from, to, bend: -87),
                    on: Camera(), click: t < 4 ? Edit.next : Edit.choose, alpha: 1 - ease(t, 6.44, 6.74))
        } else if step == 3 {
            let caretOpacity = during(t, 9.5, 12.81, 0.055)
            caret(instruction, style: Typography.promptMono, at: point(51.5, 229), on: camera, alpha: caretOpacity)
            press(box(763.5, 516, 140.5, Size.control), on: camera, in: pane, at: Edit.create)
            pointer(glide(ease(t, 12.57, 13.61), point(443, 321), point(854, 536), bend: -20),
                    on: camera, click: Edit.create, alpha: ease(t, 12.66, 12.95) * (1 - ease(t, Edit.create, Edit.create + 0.06)))
        }
    }

    /// Follow the two bends in GlassSigns.branch, from knot to knot.
    private static let arm = Outline.Ruler([point(-32, 18)]
        + Outline.bow(-10, 26, 22, 180, 90)
        + Outline.bow(10, 70, 22, 270, 360)
        + [point(32, 78)])

    private var branchLight: GlassLight? {
        let power = during(time, -0.22, 2.45, 0.54)
        guard power > 0 else { return nil }
        let way = ease(time, 0.22, Edit.name.strokes.last!)
        let p = Self.arm.point(at: way * Self.arm.length)
        return GlassLight(pane: 2, point: p, radius: 19, power: power, tint: Palette.accent)
    }

    /// The two values under the hands come forward together. Both grow
    /// from their places on the sheet and land back on the same ink.
    private func fields(_ pane: Plate, on camera: Camera, lift: Double, dock: Double, feather: Vector,
                        name: String, alpha: Double) {
        let t = time
        let up = lift * ease(lift, 0.06, 0.32)
        let roll = mix(-3.3, -1.2, ease(t, 0.21, 2.38))
        let mask = vec(850, 1052, 1 - ease(lift, 0.11, 0.64))
        let source = box(24, 244, 420, 161)
        let close = Camera(source.minX, source.minY, 560, pitch: -2, yaw: -5, roll: roll, at: point(95, 481))
        let lens = camera.to(close, up, tracking: source.origin)
        let frame = mix(source, box(24, 244, 288, 116), up)
        let raised = alpha * ease(lift, 0, 0.17)
        draw(in: frame, on: lens, radius: Radius.group, edge: Hairline.thickness,
             shadow: Space.block * up, alpha: raised, colour: Palette.surfaceRaised, mode: .feather, params: mask)
        for first in [false, true] {
            let field = box(233, first ? 262 : 361, 194, Size.control)
            let label = box(34, first ? 262 : 327, 68, Size.control)
            let y = source.minY + (first ? 32.0 : 84.0)
            var values = lens
            values.focus.x += (field.minX - 101) * up
            values.focus.y += (field.midY - y) * up
            var labels = lens
            labels.focus.y += (label.midY - y) * up
            if lift > 0 {
                draw(pane, in: field, on: values, crop: field, radius: Radius.control, edge: Hairline.thickness * up,
                     shadow: Space.tight * up, alpha: raised, mode: .feather, params: mask)
                draw(pane, in: label, on: labels, crop: label, alpha: raised, mode: .label,
                     outline: [Palette.surfaceRaised.rgba, Palette.text.rgba])
            }
            if first {
                let focusIn = ease(lift, 0, 0.17)
                let long = box(233, 262, 654, Size.control)
                focus(long, on: camera, alpha: alpha * (1 - focusIn) * (1 - dock), feather: feather)
                focus(field, on: values, alpha: alpha * focusIn, feather: mask)
                caret(name, style: Typography.body, at: point(243, 268.5), on: values,
                      alpha: alpha * (1 - during(t, 1.81, 2.27, 0.035) - ease(t, 2.28, 2.8)))
            }
        }
    }

    /// Close the sheet around the sentence, then pass that same line of
    /// text to the first terminal prompt as the new workspace opens.
    private func carryPrompt(_ pane: Plate, from source: Camera) {
        let t = time
        let lift = ease(t, Edit.create + 0.06, 14.13)
        let narrow = ease(t, 13.96, 14.245)
        let arrive = ease(t, 14.20, 14.30)
        let words = Orbit.prompt as NSString
        let width = words.size(withAttributes: [.font: Typography.promptMono.nsFont]).width
        let ratio = words.size(withAttributes: [.font: ANSI.type]).width / width
        let field = box(41, 219, 846, 150)
        let line = box(50.5, 227.5, width + 3, 18)
        let crop = mix(mix(pane.bounds, field, lift), line, narrow)
        var desk = Desk.establishing(t)
        desk.centre.x += Desk.offset(t)
        let target = desk.matching(point(52, line.midY), to: ANSI.origin(row: 2, prefix: "❯ "), by: ratio)
        let camera = source.to(target, ease(t, 13.85, 14.205))
        draw(pane, in: crop, on: camera, crop: crop,
             radius: mix(Radius.panel, Radius.control, lift) * (1 - narrow),
             edge: Hairline.thickness * (1 - narrow), shadow: 35 * (1 - narrow), alpha: 1 - arrive,
             mode: .focus, params: vec(ease(lift, 0, 0.54)), outline: [field.vector])
    }

    /// Carry the four native picker tiles into the foreground. The chosen agent
    /// keeps its place on the sheet as the other three leave the frame.
    private func lineup(pane: Plate, camera: Camera, header: Camera, home: Camera, gallery: Double, solo: Double,
                        settle: Double, terminal: Double) {
        let t = time
        let pick = ease(t, Edit.choose - 0.04, Edit.choose + 0.35)
        let start = 233.0, tileWidth = 157.5
        let strip = ease(gallery, 0, 0.36) * (1 - ease(solo, 0.04, 0.52))
        let rack = camera.to(Camera(560, 128, 750), solo)
        for (index, agent) in AgentKind.allCases.enumerated().reversed() {
            let i = Double(index)
            let tile = box(start + (tileWidth + Space.base) * i, 197, tileWidth, Size.row)
            let selected = agent == .codex ? 1 - pick : (agent == .claude ? pick : 0)
            let anchor = agent == .codex
            let appear = anchor ? t - Edit.next : t - 4.29 - i * 0.086
            let leave = agent == .claude ? 0 : ease(t + 0.037 * i, 6.61, 7.12)
            let reveal = (anchor ? 1 : ease(appear, 0, 0.48)) * (1 - leave)
            let amount = reveal * (0.78 + selected * 0.22) * terminal
            if amount > 0 {
                let position = rack.project(tile.centrePoint)
                let y = 436 + 96 * (1 - reveal) - selected * 22 + 7 * sin(1.7 * t + i)
                let startLens = Camera(0, 24, mix(1700, 1532, selected) * (1 + leave * 0.24),
                                       at: point(position.x + leave * 310, y))
                let flight = ease(t, 3.90, 4.93)
                var lens = startLens
                if agent == .claude {
                    // Aim at the final header while the sheet comes back.
                    // Chasing its moving edge sends a corner out of frame.
                    let destination = settle < 1 ? header : home
                    lens = startLens.to(Camera(0, 30, 698, at: point(960, 534)), solo).to(destination, settle, rise: 46)
                } else if anchor {
                    // The picker already has this agent selected. Follow the
                    // same stack from its header down to the selected tile.
                    lens = header.to(startLens, flight, rise: 48.5)
                }
                let dt = max(0, t - Edit.promptStep)
                let turn = Motion.assembleSpring.value(target: 1.0, time: min(appear, 1.85))
                let next = Motion.assembleSpring.value(target: 1.0, time: dt * 0.85)
                let orbit = -15 * (1 - reveal) + 2.5 * sin(i * 0.43 + t * 1.06)
                let rig = -15 * ease(t, 6.58, 7.79) + 20 * ease(t, 7.74, 8.86)
                let marks: [StackMark] = agent == .claude || anchor ? [.agent(agent.session), .sign(.prompt)] : [.agent(agent.session)]
                let release = anchor ? flight : 1
                aperture(pane.dock, on: camera, fit: ease(anchor ? 1 - flight : settle, 0.48, 1))
                glass(marks, on: lens, step: ease(dt, 0, 0.49), assembly: turn + next,
                      alpha: amount, spread: mix(1, mix(0.58, 1, solo), release),
                      grid: mix(0.34, mix(0.43, 0.9, solo) - 0.56 * settle, release),
                      orbit: (orbit + rig) * (1 - settle) * release,
                      elevation: (-3.1 * solo - 2 * selected) * (1 - settle) * release)
                aperture()
            }
            if strip > 0 {
                let dt = t - Edit.choose
                let down = agent == .claude ? ease(dt, -0.07, 0.015) - ease(dt, 0.015, 0.16) : 0
                let frame = tile.insetBy(dx: tile.width * 0.018 * down, dy: tile.height * 0.018 * down)
                let old = dt >= 0 && dt < 0.16 ? task(step: 2, agent: .codex, name: Orbit.title, prompt: "") : nil
                draw(pane, in: frame, on: camera, crop: tile, radius: Radius.group, edge: 0.65 * gallery,
                     shadow: Space.base * gallery, alpha: strip, mode: old == nil ? .image : .dissolve,
                     params: vec(ease(dt, 0, 0.16)), field: old?.texture)
            }
        }
    }

    private func task(step: Int, agent: AgentKind, name: String, prompt: String) -> Plate {
        cached("task-\(step)-\(agent)-\(name)-\(prompt)") {
            let sheet = Orbit.taskSheet(step: step, agent: agent, name: name, prompt: prompt)
            let pane = sheet.surface(.sheet).frame(width: Orbit.size.width, height: Orbit.size.height)
            return Artwork.pane(pane) { sheet.model.agentIsReady && sheet.model.branchesLoaded }
        }
    }
}
