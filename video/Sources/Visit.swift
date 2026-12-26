import SwiftUI
import AiTermUI
@testable import AiTerm

/// A quick change of surface under the mouse, using the native row before
/// and after the gesture. Tab changes also bring in that agent's footer.
struct VisitMotion {
    let current: Visit
    let previous: Visit?
    let amount: Double

    @MainActor init(_ t: Double = 0) {
        let stops: [(at: Double, visit: Visit)] = [
            (0, .moon), (16.753, .overPlanets), (Edit.planets, .planets),
            (Edit.chart, .chart), (23.879, .overMoon), (Edit.resume, .moon)
        ]
        let i = stops.lastIndex { t >= $0.at } ?? 0
        current = stops[i].visit
        amount = ease(t, stops[i].at, stops[i].at + 0.097)
        previous = i > 0 && amount < 1 ? stops[i - 1].visit : nil
    }
}

extension Stage {
    /// Slide two separate iTerm windows through the same viewing plane. The
    /// second window keeps both tabs attached while the first works offstage.
    func visit() {
        let t = time
        let lift = ease(t, Edit.planets, 18.57)
        let back = ease(t, Edit.resume + 0.02, Edit.watch)
        let left = Camera(312, 165, 737, pitch: 1.4, yaw: -3, roll: -0.52)
        let browse = Camera(614, 315, 1368)
        let reading = Camera(898, 118, 1152, pitch: 2, yaw: -3, roll: 0.62)
        let approach = ease(t, 18.37, 19.67)
        let pair = ease(t, 22.23, 23.83)
        var lens = Desk.establishing(t)
            .to(left, ease(t, Edit.browse, 17.12))
            .to(browse, lift)
            .to(reading, approach)
            .to(Camera(898, 318, 1222, pitch: -0.75), ease(t, Edit.chart + 0.21, 21.59))
            .to(Camera(671, 350, 1441), pair)
            .to(Desk.establishing(t), back)

        // Make room for the pair before it crosses the traffic lights.
        lens.centre.y += 216 * approach * (1 - approach)
        let travel = ease(t, Edit.planets + 0.05, 18.45) - ease(t, Edit.resume + 0.04, 25.08)
        let frame = Desk.terminal
        let peak = sin(.pi * travel)
        // Keep both title bars clear of the sidebar as the windows pass.
        let rack = Camera(frame.midX, frame.midY, 1826, pitch: -21, yaw: 21, roll: -9)
        var sweep = lens.to(rack, peak)
        let corner = sweep.project(frame.origin)
        let home = lens.project(frame.origin)
        sweep.centre.x += home.x - corner.x
        sweep.centre.y += mix(home.y, 253, peak) - corner.y
        let arrival = during(t, Edit.browse + 0.13, 18.52, 0.57)
        let iris = 69 * arrival + 28 * peak
        let here = point(frame.minX + 116, 112)
        if travel > 0 {
            let next = sweep.focused(on: here, iris: iris * 0.58)
            planets(on: next, shadow: Desk.terminalShadow * ease(travel, 0, 0.31))
            draw(in: frame, on: next, radius: Radius.panel, alpha: peak * 0.88, colour: ANSI.blue.ink,
                 mode: .reflection)
        }
        if travel < 1 {
            var first = sweep.focused(on: here, iris: iris, shift: -352 * arrival)
            first.centre.y += travel * 1160
            first.centre.x += 108 * peak
            terminal(on: first, alpha: 1)
            draw(in: frame, on: first, radius: Radius.panel, alpha: peak, colour: ANSI.blue.ink,
                 mode: .reflection)
        }

        var side = lens
        side.centre.x -= 451 * (approach - pair)
        let liftFocus = during(t, 18.26, 19.77, 0.37)
        side = side.focused(on: point(61, 160), iris: 42 * liftFocus, shift: -314 * liftFocus)
        let task = sidebar(.at(t), on: side, selection: VisitMotion(t))
        let above = task.minY - RowDistance.within.points - Size.row / 2
        tabMarks(above, in: side, from: browse, to: reading, on: lens)
        let click = t < 18.5 ? Edit.planets : t < 22 ? Edit.chart : Edit.resume
        let over = glide(ease(t, 16.17, 17.15), point(590, 270), point(231, 154), bend: 18)
        let tabs = glide(ease(t, 18.09, 19.97), over, point(1168, 41), bend: -55)
        let row = glide(ease(t, 22.88, 24.14), tabs, point(263, 211), bend: 44)
        let show = during(t, 16.18, 25.05, 0.27) * (1 - during(t, Edit.chart + 0.31, 23.00, 0.25))
        pointer(row, on: lens, click: click, alpha: show)
    }

    /// The two marks on the task row split apart above the tabs that
    /// share this worktree. Bring the second one forward as it activates.
    private func tabMarks(_ y: Double, in side: Camera, from row: Camera, to reading: Camera, on lens: Camera) {
        let t = time
        guard t > 18.14, t < 21.12 else { return }
        let pick = ease(t, Edit.chart - 0.04, Edit.chart + 0.28)
        let fold = ease(t, Edit.chart + 0.26, 21.12)
        // A reflection follows the change of focus along iTerm's top edge.
        let pulse = sin(.pi * pick)
        let terminal = Desk.terminal
        let travel = terminal.midX + terminal.width * (pick - 0.5) / 2
        let tint = StackMark.agent(.codex).glass.glow.mix(with: StackMark.agent(.claude).glass.glow, by: pick)
        draw(in: box(travel - 99, -42, 198, 84), on: lens, alpha: 0.26 * pulse, colour: tint, mode: .light)
        draw(in: box(travel - 78, -2, 156, 4), on: lens, alpha: 0.74 * pulse,
             colour: tint.mix(with: Palette.text, by: 0.53), mode: .light)
        for second in [true, false] {
            let agent: StackMark = .agent(second ? .claude : .codex)
            let begin = second ? 18.22 : 18.41
            let pop = ease(t, begin, begin + 0.53)
            let fly = ease(t, begin + 0.11, second ? 19.67 : 19.50)
            let front = second ? pick : 1 - pick
            let column = point(Desk.terminal.midX + Desk.terminal.width * (second ? 0.25 : -0.25), 41)
            let tab = reading.project(column)
            let hover = point(tab.x, tab.y - 233 - 11 * front)
            let finish = mix(hover, lens.project(column), fold)
            let scale = mix(0.21 + 0.22 * pop, 0.86 + 0.17 * front, fly) * (1 - 0.82 * fold)
            let azimuth = mix(mix(-37, -19, pop), (second ? -8 : 3) - 7 * front, fly)
            let elevation = mix(mix(-6, 8, pop), -4, fly)
            let light = agent.glass.glow

            // Register the face of the miniature with the real vendor mark.
            // Ease out of the moving row as the camera passes the two windows.
            let lead = Space.inset + Space.section + Space.base
            let x = second ? AvatarGroupView.columnWidth(.standard) - Size.avatar / 2 : Size.avatar / 2
            let avatar = point(lead + x, y)
            let pane = agent.glass.panes[0]
            let view = Isometry(orbit: azimuth, elevation: elevation)
            let offset = view.project(pane.logo!.middle, in: pane, of: agent.glass, at: 1)
            var start = mix(side.project(avatar), row.project(avatar), pop)
            start.x -= scale * offset.x * (1 - pop)
            start.y -= scale * offset.y * (1 - pop) + 116 * pop
            let foot = glide(fly, start, finish, bend: second ? 74 : 32)
            let camera = Camera(0, 0, gate.width / scale, at: foot)
            let alpha = ease(t, begin, begin + 0.17) * (1 - ease(fold, 0.20, 0.70)) * (0.73 + 0.27 * front)
            let spark = during(t, begin - 0.08, begin + 0.29, 0.14)
            let reach = 1.55 * Size.avatar
            draw(in: box(avatar.x - reach, avatar.y - reach, 2 * reach, 2 * reach), on: side,
                 alpha: spark * 0.255, colour: light, mode: .light)

            let spill = ease(fly, 0.62, 0.97) * (1 - ease(fold, 0.38, 0.88)) * (0.28 + 0.72 * front)
            draw(in: box(column.x - 206, -136, 412, 272), on: lens, alpha: 0.092 * spill,
                 colour: light, mode: .light)
            draw(in: box(column.x - 148, -17, 296, 34), on: lens, alpha: 0.159 * spill,
                 colour: light, mode: .light)
            draw(in: box(column.x - 119, -1.6, 238, 3.2), on: lens, alpha: 0.64 * spill,
                 colour: light.mix(with: Palette.text, by: 0.4), mode: .light)
            // The light on each tab scans over its maker's glass.
            let beat = second ? Edit.chart + 0.19 : 19.52
            let ray = ease(t, beat - 0.32, beat + 0.30)
            let beam = GlassLight(pane: 0, point: point(mix(-57, 78, ray), mix(7, 91, ray)),
                                  radius: 25, power: 0.89 * sin(.pi * ray), tint: light)
            glass([agent], on: camera, alpha: alpha, spread: 0, grid: 0.22 * fly,
                  orbit: azimuth, elevation: elevation, power: 0.24 * front + 0.53 * spark, glow: beam)
        }
    }
}
