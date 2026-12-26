import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// A short, continuous pass through the same task for the README.
struct Cover: Encodable {
    static let fps = 30
    static let duration = 18.0
    static let fold = 16.07
    static let frames = Int(duration) * fps
    let rate = Cover.fps
    let count = Cover.frames
    let poster = Int((8.60 * Double(Cover.fps)).rounded())
    static let swishes = [1.97...3.32, 4.52...6.04, 7.22...7.61, 8.69...10.16, 11.24...11.64, 16.26...17.83]

    // The pair is (loop time, position in the full film). Change speed only
    // while the camera is settled or holding on a detail.
    static func position(_ t: Double, _ cuts: [(Double, Double)]) -> Double {
        for (start, end) in zip(cuts, cuts.dropFirst()) where t < end.0 {
            return mix(start.1, end.1, unit(t, start.0, end.0))
        }
        return cuts.last!.1
    }
}

extension Stage {
    func cover() {
        let t = time
        at(t * (2 * .pi / 0.4) / Cover.duration) { backdrop() }
        if t < 5.42 {
            let start = Cover.position(t, [(-0.2, -0.2), (1.65, 1.65), (3.35, 4.91), (4.45, 6.54), (5.42, 7.74)])
            at(start) { creation() }
        } else if t < 10.16 {
            if t <= 8.67 { coverActivity(t) }
            else { coverQuestion(t) }
        } else {
            if t < Cover.fold {
                let clock = Cover.position(t, [(10.16, 36.4), (11.57, 38.61), (12.84, 40.1),
                                               (14.33, 42.5), (15.58, Moon.returnEnd)])
                at(clock) { workspace() }
            }
            if t > Cover.fold - Self.foldLead { coverReturn(t) }
        }
    }

    private func coverActivity(_ t: Double) {
        let arrive = ease(t, 5.42, 6.12)
        let clock = Cover.position(t, [(5.42, 27.35), (6.68, 30.69), (7.22, 31.5),
                                       (9.54, 34.21)])
        at(clock) {
            var lens = cardFraming(direct: true)
            lens.centre.x = 630 - 1470 * (1 - arrive)
            lens.width *= 1.17
            sidebar(.asking, on: lens, alpha: ease(arrive, 0, 0.68), direct: true)
        }

        // Pick up the chosen agent at the end of the picker move. Let the
        // next pane turn from Claude to the terminal beside the activity.
        at(7.74 + t - 5.42) {
            let choice = Camera(0, 30, 698, at: point(960, 534))
            let aside = Camera(0, 26, 1035, at: point(1536, 515))
            let lens = choice.to(aside, arrive)
            let dt = max(0, t - 7.16)
            let spring = Motion.assembleSpring.value(target: 1.0, time: min(2, dt))
            let orbit = -12.6 + 17 * ease(t, 5.42, 7.36) - 22 * ease(t, 7.10, 9.12)
            let warm = ease(dt, 0.56, 1)
            let light = StackMark.sign(.prompt).glass.glow.mix(with: Palette.amber, by: warm)
            glass([.agent(.claude), .sign(.prompt)], on: lens, step: ease(dt, 0, 0.56),
                  assembly: 1 + spring,
                  grid: mix(0.9, 0.6, arrive), orbit: orbit, elevation: -5.1,
                  lamp: warm > 0 ? light : nil, power: 0.28 * warm)
        }
    }

    /// Carry the question from the native chart to the terminal. The
    /// Timeline's real text is visible until the camera picks it up.
    private func coverQuestion(_ t: Double) {
        let start = 8.67
        let lift = ease(t, start + 0.10, 9.39)
        let travel = ease(t, start + 0.14, 9.69)
        let land = ease(t, 9.65, 10.15)
        var card = Camera()
        at(Edit.timeline + 1.5) {
            card = cardFraming(direct: true)
            card.centre.x = 630
            card.width *= 1.17
        }
        let here = questionOrigin(on: card)
        let origin = card.project(here)
        let phrase = Transfer.question
        let width = phrase.width(at: travel)
        let inset = mix(Space.hairline, Space.base, ease(t, start + 0.05, start + 0.17))
        let text = box(here.x - inset, here.y - Size.control / 2, width + 2 * inset, Size.control)
        let anchor = ANSI.origin(row: 28, prefix: " ")
        let last = Desk.choice.matching(here, to: anchor, by: 1)
        let middle = point(here.x + width / 2, here.y)
        let centre = Camera(here.x + phrase.width(at: 1) / 2, here.y, 410)
        let end = centre.to(last, land, tracking: here)
        let camera = card.to(end, travel, tracking: here)

        if lift < 1 {
            let frame = capture("cover-question") {
                coverActivity(start)
                let mask = box(here.x - Hairline.thickness, here.y - Space.gap,
                               phrase.width(at: 0) + Space.tight, 2 * Space.gap)
                draw(in: mask, on: card, colour: Palette.surfaceRaised)
            }
            let focus = ease(t, start, start + 0.17)
            let lens = Camera(origin.x, origin.y, gate.width * (1 - 0.18 * lift), at: origin)
            draw(frame, in: gate, on: lens, alpha: 1 - lift, mode: .focus, params: vec(focus),
                 outline: [Vector.zero])
        }
        draw(in: box(middle.x - 228, middle.y - 164, 456, 328), on: camera,
             alpha: 0.23 * during(t, 8.86, 9.97, 0.39), colour: Palette.amber, mode: .light)

        if land > 0 {
            let frame = capture("cover-console") { at(36.4) { terminal(on: Desk.choice, alpha: 1) } }
            let path = Desk.choice.project(anchor)
            let scale = Desk.choice.scale
            let row = box(path.x - Space.base * scale, path.y - Size.control / 2 * scale,
                          (phrase.width(at: 1) + 2 * Space.base) * scale, Size.control * scale)
            let ratio = (width + 2 * Space.base) / (phrase.width(at: 1) + 2 * Space.base)
            let lens = Camera(path.x, path.y, gate.width * scale / camera.scale / ratio, at: camera.project(here))
            let rect = mix(row, gate, land)
            draw(frame, in: rect, on: lens, crop: rect, radius: Radius.group * scale * (1 - land),
                 edge: Hairline.thickness * scale * (1 - land), shadow: Space.block * scale * (1 - land),
                 mode: .focus, params: vec(1 - land), outline: [row.vector])
        }

        guard land < 0.23 else { return }
        let lip = ease(t, start + 0.065, start + 0.19) * (1 - ease(land, 0, 0.125))
        let paper = Palette.surfaceRaised.mix(with: Palette.sidebar, by: ease(land, 0, 0.18))
        draw(in: text, on: camera, radius: Radius.group, edge: Hairline.thickness * lip,
             shadow: Space.block * lip, colour: paper)
        let shine = during(t, start + 0.07, 9.77, 0.38)
        draw(in: text, on: camera, radius: Radius.group, alpha: shine, colour: Palette.amber,
             mode: .reflection, params: vec(travel, 1))
        let label = questionRow()
        transfer(phrase, source: label.plate, row: label.origin, from: here, on: camera, travel: travel)
    }

    /// The two windows fold down to meet the top two glass sheets in the
    /// opening angle. The branch rises as New Task arrives for the next turn.
    private func coverReturn(_ t: Double) {
        let advance = t - Cover.duration
        let lift = ease(advance, -1.12, -0.64)
        let fold = ease(t, Cover.fold, 17.18)
        let polish = ease(t, 16.33, 17.09)
        if lift < 1 {
            let image = polish < 1 ? capture("cover-desk") {
                at(Moon.returnEnd) {
                    terminal(on: Desk.wide, alpha: 1, shadow: 0)
                    sidebar(.finished, on: Desk.wide, shadow: 0)
                    moon(on: Desk.wide)
                }
            } : nil
            let turn = mix(0, .pi / 4 - 24 * .pi / 180, fold)
            let end = asin(0.48 / 0.86) - 7 * .pi / 180
            let angle = mix(.pi / 2, end, fold)
            let scale = mix(5.3, gate.width / 785 * Isometry.unit, fold)
            let centre = glide(fold, screenCentre, point(1464, 462), bend: 85)
            let gap = StackGeometry.place(of: 1, at: 0).offset * 1.18 / (Isometry.unit * cos(end))
            foldWindows(image, at: t - Cover.fold, axes: vec(cos(turn), sin(turn), cos(angle), sin(angle)),
                        framing: vec(centre.x, centre.y, scale, gap), motion: vec(fold, polish),
                        alpha: 1 - lift)
        }
        if lift > 0 { at(advance) { creation() } }
    }
}
