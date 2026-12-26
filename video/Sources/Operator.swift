import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// The signal launches one review. A decision pending in the Operator's
/// session gives both rows the same amber state as the actual workflow.
@MainActor
enum Exchange: String {
    case start, waiting, replying, testing, complete

    static let focus = Camera(305, 114, 664)
    static let shield = point(339, Desk.add.y)
    static let count = focus.project(shield)

    var worker: TaskItem {
        var item = Review.worker
        if self == .complete {
            item.signalTask?.phase = .done
            item.signalTask?.thenApplied = true
        }
        return item
    }

    var act: String? {
        switch self {
        case .start: "starting its worker"
        case .replying: "answering its worker"
        default: nil
        }
    }

    func column() -> some View {
        let owner = Orbit.desk(.finished, exchange: self)
        let rows = owner.rows
        // ImageRenderer freezes the marching dots. Let the projector draw the
        // live stroke between these same two marks for the exchange instead.
        if act != nil {
            rows.statusLine[OperatorSession.rowID] = nil
            rows.statusLine[OperatorSession.projectRowID(Orbit.project.id)] = nil
            rows.statusLine[worker.id] = nil
        }
        return VStack(alignment: .leading, spacing: 0) {
            Desk.controls
            SnapshotColumn(width: Desk.sidebar.width, spacing: SidebarRowLayout.listGap,
                           verticalInset: Space.base, fitsVertically: true) {
                SidebarView.operatorRows(in: rows, controller: owner)
                SidebarView.projectRows(in: rows, controller: owner)
            }
            Spacer(minLength: 0)
            SidebarFooterHost(controller: owner)
        }
        .frame(width: Desk.sidebar.width, height: Desk.sidebar.height)
        .background(Palette.sidebar).tint(Palette.accent)
        .interfaceScale(.standard).surface(.sidebar)
    }
}


extension Stage {
    func operate() {
        let t = time
        let arrival = ease(t, Edit.save + 0.06, Edit.save + 0.63)
        let inspect = ease(t, Edit.inspect + 0.046, Edit.inspect + 0.63)
        let exit = ease(t, Reply.handoff, Edit.answer + 0.25)
        let first = arrival * (1 - ease(inspect, 0.75, 1))
        let frame = Camera(323, 180, 924, pitch: -6, yaw: 10, roll: -2)
            .to(Camera(337, 155, 750, pitch: -2, yaw: 3, roll: -0.5), ease(t, Edit.save + 0.13, 59.72))
            .to(Exchange.focus, ease(t, 60.51, 61.86))
        var opening = frame
        opening.centre.x -= (1 - arrival) * 126 + inspect * 1496
        opening.centre.y -= inspect * 121
        if first > 0 {
            operatorRows(t < Edit.waiting ? .start : .waiting, on: opening, alpha: first)
        }
        let arrivalBack = Reply.arrival(t)
        if arrivalBack > 0 {
            var desk = Reply.desk(t)
            desk.centre.x -= (1 - arrivalBack) * 1120
            let state: Exchange = t < Edit.test ? .replying : t < Edit.finish ? .testing : .complete
            var terminal = Reply.right(t)
            // Focus travels with the reply. The windows are one plane behind
            // the letters until the line has found its place in the transcript.
            let rack = 1 - ease(t, 68.64, Reply.lands)
            if rack > 0 {
                desk = desk.focused(on: Reply.anchor, iris: 94 * rack, shift: -435)
                terminal = terminal.focused(on: Reply.anchor, iris: 94 * rack, shift: -375)
            }
            operatorRows(state, on: desk, alpha: 1)
            result(on: terminal, alpha: 1)
        }
        if t < Edit.save + 0.67 { review() }
        if t < Edit.inspect + 0.68 { exchange(alpha: 1 - ease(inspect, 0.07, 0.74), on: opening, inspect: inspect) }
        if inspect > 0 && t < Reply.lands { approval(inspect: inspect, exit: exit) }
    }

    func operatorRows(_ state: Exchange, on camera: Camera, alpha: Double, shadow: Double = Desk.sideShadow) {
        let plate = cached("operator-\(state)") { Artwork.render(state.column()) }
        let left = Desk.sidebar
        let top = ReadmeDesktop.titleBar + Space.base + Size.menuRow + Space.tight / 2 + Size.row / 2
        let gap = Size.row + Space.section + Size.projectRow + Space.tight
        let x = left.maxX - Space.inset - Space.base - Size.statusMark / 2
        let collapse = ease(time, Edit.finish, Edit.finish + 0.46)
        if state == .complete && collapse < 1 {
            let last = cached("operator-testing") { Artwork.render(Exchange.testing.column()) }
            let shift = Size.row + Space.section
            let fixed = top - Size.row / 2 - Space.tight / 2
            let visible = box(0, fixed, left.width, shift * (1 - collapse))
            let crop = box(0, fixed, left.width, plate.size.height - fixed)
            let footer = box(0, left.maxY - 240, left.width, 240)
            draw(in: left, on: camera, radius: Radius.panel, shadow: shadow, alpha: alpha, colour: Palette.sidebar)
            let heading = box(0, 0, left.width, fixed)
            draw(plate, in: left, on: camera, radius: Radius.panel, alpha: alpha, clip: heading)
            draw(last, in: left, on: camera, alpha: alpha * (1 - collapse), clip: visible)
            let room = box(0, fixed, left.width, footer.minY - fixed)
            draw(plate, in: crop.offsetBy(dx: 0, dy: visible.height), on: camera, crop: crop, alpha: alpha, clip: room)
            draw(plate, in: left, on: camera, radius: Radius.panel, alpha: alpha, clip: footer)
            draw(in: left, on: camera, radius: Radius.panel, edge: Hairline.thickness,
                 alpha: alpha, colour: Palette.borderStrong, mode: .border)
        } else {
            draw(plate, in: left, on: camera, radius: Radius.panel, edge: Hairline.thickness, shadow: shadow, alpha: alpha)
        }
        let upper = point(x, top)
        let lower = point(x, top + gap)
        if state.act != nil {
            let rhythm = StatusLineSegment.dash(.standard)
            let length = rhythm.reduce(0, +)
            let offset = (time * Motion.march).truncatingRemainder(dividingBy: length)
            let width = StatusLineSegment.lineWidth(.standard)
            var cursor = offset - length
            let room = gap - 2 * Space.base
            while cursor < room {
                let from = max(0, cursor), to = min(room, cursor + rhythm[0] + width)
                if to > from {
                    draw(in: box(x - width / 2, upper.y + Space.base + from, width, to - from), on: camera,
                         radius: min(width, to - from) / 2, alpha: alpha, colour: StatusLineSegment.color(.acting))
                }
                cursor += length
            }
        }
        if state != .complete {
            let ring: TaskStatus = state == .waiting ? .needsInput : .working
            if state != .testing {
                status(ring, at: upper, on: camera, over: Palette.operatorRowSolid, alpha: alpha)
            }
            status(ring, at: lower, on: camera, over: Palette.selectedSolid, alpha: alpha)
        }
    }

    /// The two agents on the moving status line. The approach of a decision
    /// stops the dashes and turns both marks amber, just as on the sidebar.
    private func exchange(alpha: Double, on camera: Camera, inspect: Double) {
        let t = time
        let asking = ease(t, Edit.waiting - 0.09, Edit.waiting + 0.21)
        let drift = ease(t, Edit.save + 0.35, Edit.inspect + 0.44)
        let x = mix(1450, 1540, drift) + 477 * inspect
        let a = point(x, 277 - 17 * drift - 284 * inspect)
        let drop = ease(t, Edit.save + 0.35, Edit.save + 1.17)
        let b = point(x, a.y + mix(129, 471 + 31 * drift, drop) + 568 * inspect)
        let open = ease(t, Edit.save + 0.52, Edit.save + 1.26)
        let line = Palette.text.mix(with: Palette.amber, by: asking)
        draw(in: gate, alpha: alpha * open, colour: line, mode: .exchange,
             params: vec(a.x, a.y, b.y, asking))
        let width = 1640 - 92 * drift
        let orbit = mix(6, -15, drift)
        let elevation = -4 - 3 * asking
        if drop > 0 {
            let elapsed = max(0, t - Edit.save - 0.73)
            let lift = Motion.assembleSpring.value(target: 1.0, time: elapsed)
            glass([.agent(Review.task.agent.session)], on: Camera(0, 0, width, at: b), assembly: lift,
                  alpha: alpha * ease(drop, 0.14, 0.86), spread: 1 + 0.26 * (1 - open),
                  grid: 0.88, orbit: orbit, elevation: elevation)
        }
        // Keep the Done stack on the gate as the editor moves down. Its
        // next glass sheet stands up as the Operator starting its worker.
        let origin = Review.wide
        let header = Review.dock.lens(on: origin)
        let fly = ease(t, Edit.save, Edit.save + 0.58)
        let turn = ease(t, Edit.save + 0.21, Edit.save + 0.69)
        let rise = Motion.assembleSpring.value(target: 1.0, time: max(0, t - Edit.save - 0.21))
        let lens = header.to(Camera(0, 0, width, at: a), fly)
        aperture(Review.dock, on: origin, fit: 1 - fly)
        glass([.sign(.done), .agent(Review.session.agent.session)], on: lens, step: turn, assembly: 1 + rise,
              alpha: alpha, grid: mix(0.38, 0.88, fly), orbit: orbit * fly, elevation: elevation * fly,
              lastInk: ease(t, Edit.save, Edit.save + 0.26))
        aperture()

        let p = glide(ease(t, 61.12, Edit.inspect - 0.13), point(182, 198), Exchange.shield, bend: 31)
        pointer(p, on: camera, click: Edit.inspect, alpha: during(t, 61.12, Edit.inspect + 0.11, 0.11))
    }
}

extension Stage {
    /// Catch the two strokes of the shield's tick as it comes into the light.
    private static let approvalTick = Outline.Ruler([point(-22.85, 53.05), point(-10.25, 39.4), point(12.85, 66.7)])

    private var approvalLight: GlassLight? {
        let t = time - Edit.approve
        let power = during(t, 0.26, 1.25, 0.23)
        guard power > 0 else { return nil }
        let tick = Self.approvalTick
        let spot = tick.point(at: tick.length * ease(t, 0.33, 0.95))
        return GlassLight(pane: 1, point: spot, radius: 16, power: 0.52 * power, tint: Palette.green)
    }

    private func approval(inspect: Double, exit: Double) {
        let t = time
        let arrival = ease(t, Edit.inspect + 0.07, Edit.inspect + 0.78)
        let approach = ease(t, 63.35, 64.11)
        let full = ease(t, 65.42, 66.26)
        let check = ease(t, Edit.approve + 0.035, 67.53)
        let close = approach - full + check
        let approved = t >= Edit.approve
        let pane = cached("decision-\(approved)") {
            Artwork.pane(DecisionsPane(decisions: Review.decision(approved: approved))
                .surface(.sheet).frame(width: Review.pane.width, height: Review.pane.height))
        }
        let wide = Review.wide
        let hold = Camera(358, 341, 902, yaw: -2, at: point(707, 540))
        let camera = Camera(456, 258, 1358, pitch: 13, yaw: -7, roll: -2, at: point(931, 1745))
            .to(Camera(435, 264, 1076, pitch: 1, yaw: -3), arrival)
            .to(hold, approach)
            .to(wide, full)
            .to(Camera(358, 371, 904, yaw: 2, at: point(707, 570)), check)
        let dock = full - check
        let mask = reserveColumn(beside: Reply.picker, on: camera, dock: dock)
        let background = (1 - ease(close, 0, 0.65)) * (1 - exit)
        panel(pane, on: camera, alpha: background, feather: mask)
        // Pick the shield up from the decision count, then lower it into
        // the pane. The light follows the state of the approval dot.
        let at = glide(inspect, Exchange.count, point(1618, 504), bend: -131)
        let size = mix(3970, 1172, out(t, Edit.inspect + 0.05, Edit.inspect + 0.69))
        let hero = Camera(0, 0, size + 72 * approach, yaw: 2 * (1 - arrival), at: at)
        let lens = hero.to(pane.dock.lens(on: wide), dock, rise: 94)
        let lifted = Motion.assembleSpring.value(target: 1.0, time: max(0, t - Edit.inspect - 0.11))
        aperture(pane.dock, on: camera, fit: ease(dock, 0.15, 0.91))
        let light = approved ? Palette.green : Palette.amber
        let tint = Palette.text.mix(with: light, by: 1 - dock)
        let power = approved ? 0.83 + 0.54 * sin(.pi * check) : 0.32 + 0.19 * cos(.pi * (t - Edit.inspect))
        let turn = -26 + 31 * ease(t, 62.61, 66.16) + 10 * check - 35 * ease(t, 67.12, 68.7)
        glass([.sign(.shield)], on: lens, assembly: lifted,
              alpha: ease(t, Edit.inspect + 0.04, Edit.inspect + 0.22) * (1 - exit),
              spread: 1 + 0.33 * (1 - arrival), orbit: turn * (1 - dock),
              elevation: -11 * (1 - dock), lamp: tint, power: power * (1 - dock), glow: approvalLight)
        aperture()

        if close > 0 {
            lift(pane, Reply.picker, on: camera, rise: close, alpha: 1 - exit)
            if t < Reply.handoff {
                lift(pane, Reply.decision, on: camera, rise: close)
            } else {
                carry(pane, from: camera)
            }
        }
        let button = box(832.5, 622, 111.5, Size.control)
        let p = glide(ease(t, 65.37, 66.62), point(477, 461), point(button.midX + Space.inset, button.maxY - Space.tight), bend: 14)
        if !approved { press(button, on: camera, in: pane, at: Edit.approve) }
        pointer(p, on: camera, click: Edit.approve, alpha: during(t, 65.46, 67.14))
    }
}
