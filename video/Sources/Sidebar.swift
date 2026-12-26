import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// Camera originals split above and below the task. This lets the list reflow
/// smoothly while every visible row still goes through the app's projection.
@MainActor
private struct Rows {
    let owner: AppController
    let row: TaskRow
    var rows: SidebarProjection { owner.rows }
    let key: String
    let visit: Visit

    private static var controllers = [String: AppController]()
    init(_ work: Work, _ tab: BackgroundCard.Tab? = nil, visit: Visit = .moon) {
        self.visit = visit
        key = work.rawValue + "-" + (tab?.label ?? "closed") + "-" + visit.rawValue
        if let ready = Self.controllers[key] {
            owner = ready
        } else {
            owner = Orbit.desk(work, tab: tab, visit: visit)
            Self.controllers[key] = owner
        }
        row = owner.rows.sections.flatMap(\.tasks).first { $0.id == Orbit.moon.id }!
    }

    var top: some View {
        var section = rows.sections.first { $0.id == Orbit.project.id }!
        section.tasks.removeAll(where: { $0.id == row.id })
        let before = section
        return VStack(alignment: .leading, spacing: 0) {
            Desk.controls
            SnapshotColumn(width: Desk.sidebar.width, spacing: SidebarRowLayout.listGap,
                           verticalInset: Space.base, fitsVertically: true) {
                SidebarView.operatorRows(in: rows, controller: owner)
                SectionHeading(controller: owner, kind: .projects).standing(rows.projectsDistance)
                SidebarView.rows(of: .project(before), in: rows, controller: owner)
                    .environment(\.seededHover, visit == .overPlanets ? SeededHover(row: Orbit.lookup.id) : nil)
            }
        }.sidebarOriginal()
    }

    var lower: some View {
        let atlas = rows.sections.first { $0.id == Orbit.atlas.id }!
        return SnapshotColumn(width: Desk.sidebar.width, spacing: SidebarRowLayout.listGap,
                              verticalInset: Space.base, fitsVertically: true) {
            SidebarView.rows(of: .project(atlas), in: rows, controller: owner)
        }.sidebarOriginal()
    }

    var focus: some View {
        TaskRowView(row: row, controller: owner)
            .environment(\.seededHover, visit == .overMoon ? SeededHover(row: Orbit.moon.id) : nil)
            .padding(.horizontal, Space.inset).sidebarOriginal()
    }

    var activity: BackgroundCard {
        let selection = RowSelection.task(row.id)
        let card = RowActivity.eligible(row.backgroundCard, source: selection, controller: owner)
        return RowWork.resolved(card, source: selection, controller: owner)!
    }

    func plot(at pointer: CGPoint) -> some View {
        RowPaneDeck(card: activity, activity: owner.activity, timelinePointer: pointer)
            .padding(.horizontal, Space.inset).sidebarOriginal()
    }

    var ground: Color {
        visit == .overMoon ? Palette.rowHoverSolid : visit.away ? Palette.sidebar : Palette.selectedSolid
    }

    var foot: some View { SidebarFooterHost(controller: owner).sidebarOriginal() }
}

private extension View {
    @MainActor func sidebarOriginal() -> some View {
        frame(width: Desk.sidebar.width).fixedSize(horizontal: false, vertical: true)
            .background(Palette.sidebar).tint(Palette.accent)
            .interfaceScale(.standard).surface(.sidebar)
    }
}

extension Stage {
    /// Move the snapshot pose through Core Animation's turn and animate the
    /// shadow as a crossfade between the unlit and lit native ring.
    func status(_ status: TaskStatus, at p: CGPoint, on camera: Camera, over background: Color,
                alpha: Double = 1) {
        let waiting = status == .needsInput || status == .done
        let strength = pow(cos((time - Edit.ask) * .pi / Motion.beckon), 2)
        let spin = status == .working ? StatusMark.spinDuration : StatusMark.backgroundSpinDuration
        let angle = waiting ? 0 : (time / spin).truncatingRemainder(dividingBy: 1) * 2 * .pi
        let mark = cached("ring-\(status)", scale: 6) {
            Artwork.render(StatusMark(status: status, size: Size.statusMark)
                .frame(width: Size.slot, height: Size.slot).surface(.sidebar), scale: 6)
        }
        draw(mark, in: box(p.x - Size.slot / 2, p.y - Size.slot / 2, Size.slot, Size.slot),
             on: camera, alpha: alpha * (waiting ? 1 - strength : 1), colour: background,
             mode: .ring, params: vec(angle))
    }

    /// Keep a full border of air around the active deck. Dolly before the
    /// deck grows and come back after it contracts, so neither edge clips.
    func cardFraming(direct: Bool = false) -> Camera {
        let t = time
        let lift = ease(t, Edit.open - 0.07, Edit.open + 0.47)
        let history = direct ? 0 : ease(t, Edit.history - 0.07, Edit.history + 0.44)
        let timeline = ease(t, Edit.timeline, Edit.timeline + 0.58)
        let initial = Camera(210, 160, 468, pitch: -1, yaw: 3, roll: -0.21)
        guard t > Edit.open - 0.07 && t < 36.18 else { return initial }
        let y = cached("top") { Artwork.render(Rows(.asking).top) }.size.height - RowDistance.below(.standard)
        func frame(_ tab: BackgroundCard.Tab, yaw: Double) -> Camera {
            let item = Rows(.asking, tab)
            let height = cached(item.key) { Artwork.render(item.focus) }.size.height
            let width = (height + 2.5 * Space.margin) * gate.width / gate.height
            return Camera(Desk.sidebar.midX, y + height / 2, width, yaw: yaw)
        }
        let tilt = ease(t, 27.02, 29.1)
        let now = frame(.now, yaw: mix(3.2, 0, tilt))
        let past = direct ? now : frame(.history, yaw: -1.5)
        let chart = frame(.timeline, yaw: 0)
        return initial.to(now, lift).to(past, history).to(chart, timeline)
    }

    /// On the fully open chart, the question occupies the final row.
    func questionOrigin(on camera: Camera) -> CGPoint {
        let item = Rows(.asking, .timeline)
        let height = cached(item.key) { Artwork.render(item.focus) }.size.height
        return point(Scrub.path.questionText, camera.focus.y + height / 2 - Space.base - Size.control / 2)
    }

    func questionRow() -> (plate: Plate, origin: CGPoint) {
        let path = Scrub.path
        let pointer = point(path.question.x - Scrub.left, path.question.y)
        let frame = cached("active-question") {
            Artwork.render(Rows(.asking, .timeline).plot(at: pointer))
        }
        return (frame, point(path.questionText, frame.size.height - Space.base - Size.control / 2))
    }

    /// Returns the active task's bounds for shots anchored to this list.
    @discardableResult
    func sidebar(_ work: Work, on camera: Camera, alpha: Double = 1, shadow: Double = Desk.sideShadow,
                 direct: Bool = false, selection: VisitMotion = VisitMotion()) -> CGRect {
        let visit = selection.current
        let model = Rows(work, visit: visit)
        let top = cached("top-\(visit)") { Artwork.render(model.top) }
        let lower = cached("lower") { Artwork.render(model.lower) }
        let closed = cached(model.key) { Artwork.render(model.focus) }
        let foot = cached("foot-\(work)-\(visit)") { Artwork.render(model.foot) }

        let inset = RowDistance.below(.standard)
        let y = top.size.height - inset
        let base = Desk.sidebar.maxY - foot.size.height
        let x = Desk.sidebar.maxX - Space.inset - Space.base - Size.statusMark / 2
        let centre = point(x, y + closed.size.height / 2)
        let footer = foot.bounds.offsetBy(dx: 0, dy: base)
        let motion = CardMotion(time, y: y, height: closed.size.height, direct: direct)
        let mouse = motion.pointer > 0 ? motion.mouse(centre) : centre
        let body = alpha * (1 - motion.lift)
        draw(in: Desk.sidebar, on: camera, radius: Radius.panel, shadow: shadow, alpha: body, colour: Palette.sidebar)
        draw(top, in: top.bounds, on: camera, radius: Radius.panel, alpha: body)
        draw(foot, in: footer, on: camera, radius: Radius.panel, alpha: body)
        let edit = work.transition(at: time)
        let height: Double
        if let edit {
            revision(work, from: edit.from, by: edit.amount, visit: visit, on: camera,
                     row: closed, y: y, footer: footer, alpha: alpha)
            height = closed.size.height
        } else {
            height = taskRow(on: camera, motion: motion, mouse: mouse, closed: closed, alpha: alpha)
        }
        let next = y + height - inset
        let room = box(0, next + inset, Desk.sidebar.width, max(0, base - next - inset))
        if room.height > 0 {
            draw(lower, in: lower.bounds.offsetBy(dx: 0, dy: next), on: camera, alpha: body, clip: room)
        }
        let other = point(x, next + lower.size.height - Space.base + inset - Size.row / 2)
        if other.y < base { status(.working, at: other, on: camera, over: Palette.sidebar, alpha: body) }
        var baseColour = model.ground
        if let source = selection.previous {
            let from = Rows(work, visit: source)
            let weight = body * (1 - selection.amount)
            let head = cached("top-\(source)") { Artwork.render(from.top) }
            let row = cached(from.key) { Artwork.render(from.focus) }
            let previous = cached("foot-\(work)-\(source)") { Artwork.render(from.foot) }
            draw(head, in: head.bounds, on: camera, radius: Radius.panel, alpha: weight)
            draw(row, in: row.bounds.offsetBy(dx: 0, dy: y), on: camera, alpha: weight)
            draw(previous, in: footer, on: camera, radius: Radius.panel, alpha: weight)
            baseColour = from.ground.mix(with: model.ground, by: selection.amount)
        }
        switch work {
        case .start, .writing, .building, .drawing:
            status(.working, at: centre, on: camera, over: baseColour, alpha: alpha)
        case .asking:
            let surface = baseColour.mix(with: Palette.sidebarFooter, by: motion.fill)
            status(.needsInput, at: centre, on: camera, over: surface, alpha: alpha)
            if let edit {
                status(.working, at: centre, on: camera, over: baseColour, alpha: alpha * (1 - edit.amount))
            }
            let call = during(time, Edit.ask, Edit.ask + 0.70, 0.23)
            if call > 0 {
                let halo = Size.slot * 1.8
                draw(in: box(centre.x - halo, centre.y - halo, 2 * halo, 2 * halo), on: camera,
                     alpha: call * 0.19 * alpha, colour: Palette.amber, mode: .light)
            }
        case .finished: break
        }
        draw(in: Desk.sidebar, on: camera, radius: Radius.panel, edge: Hairline.thickness,
             alpha: body, colour: Palette.borderStrong, mode: .border)
        activityHover(motion, mouse: mouse, at: centre, on: camera, alpha: motion.pointer * alpha)
        pointer(mouse, on: camera, click: motion.click, alpha: motion.pointer * alpha)
        return box(Space.inset, y, Desk.sidebar.width - 2 * Space.inset, height)
    }

    /// Measure the very same quiet editor badge the row draws. There is
    /// no badge or moving branch on a host without VS Code.
    private func split(after work: Work) -> Double {
        guard ExternalApps.vscode != nil else { return 0 }
        let badge = cached("diff-\(work)") {
            let change = Badge.Diff(added: work.changes.added, removed: work.changes.removed)
            return Artwork.render(Badge(icon: .brand(Palette.vscode), diff: change, style: .quiet)
                .fixedSize().interfaceScale(.standard).surface(.sidebar))
        }
        return Space.inset + RowPaneLayout.words(.standard) + badge.size.width + Space.gap / 2
    }

    private func revision(_ work: Work, from: Work, by amount: Double, visit: Visit, on camera: Camera,
                          row: Plate, y: Double, footer: CGRect, alpha: Double) {
        let model = Rows(from, visit: visit)
        let old = cached(model.key) { Artwork.render(model.focus) }
        let foot = cached("foot-\(from)-\(visit)") { Artwork.render(model.foot) }
        func title(_ state: Work) -> Double {
            let style = state == .asking ? Typography.bodyWaiting : Typography.body
            return (Orbit.title as NSString).size(withAttributes: [.font: style.nsFont]).width
        }
        let left = split(after: from)
        let right = split(after: work)
        draw(row, in: row.bounds.offsetBy(dx: 0, dy: y), on: camera, alpha: alpha,
             mode: .revision,
             params: vec(amount, left, right, row.size.width - Space.inset - 3 * Size.slot),
             outline: [vec(Space.inset + RowPaneLayout.words(.standard), title(from), title(work), Space.tight)],
             field: old.texture)
        draw(foot, in: footer, on: camera, radius: Radius.panel, alpha: alpha * (1 - amount))
    }

    /// Hover changes the row button's wash and the tab's ink. Take the
    /// brighter label from the selected state of that native tab.
    private func activityHover(_ motion: CardMotion, mouse p: CGPoint, at mark: CGPoint, on camera: Camera, alpha: Double) {
        guard alpha > 0 else { return }
        func hover(_ box: CGRect, inset: Double) -> Double {
            let dx = min(p.x - box.minX, box.maxX - p.x)
            let dy = min(p.y - box.minY, box.maxY - p.y)
            return alpha * ease(min(dx, dy), -inset, 0)
        }

        let extra = Size.chevron + 2 * Space.tight
        let width = Size.slot + extra * motion.fill
        let button = box(mark.x + Size.slot / 2 - width, mark.y - Size.slot / 2, width, Size.slot)
        let over = hover(button, inset: Space.tight)
        if over > 0 {
            draw(in: button, on: camera, radius: Radius.chip, alpha: over, colour: Palette.badgeHovered)
            if motion.fill == 1 {
                let up = cached("chevron") {
                    Artwork.render(Image(systemName: "chevron.up").font(Typography.micro)
                        .foregroundStyle(Palette.text).frame(width: Size.chevron, height: Size.slot))
                }
                draw(up, in: up.bounds.offsetBy(dx: button.minX + Space.tight, dy: button.minY), on: camera, alpha: over)
            }
        }

        guard motion.open == 1, motion.slide == 1, time < Edit.timeline else { return }
        for item in BackgroundCard.Tab.allCases where item != motion.to {
            let frame = motion.tab(item)
            let strength = hover(frame, inset: Space.base) * (1 - ease(time, motion.click - 0.045, motion.click))
            if strength > 0 {
                let selected = Rows(.asking, item)
                let plate = cached(selected.key) { Artwork.render(selected.focus) }
                let text = frame.insetBy(dx: -Space.tight, dy: Space.tight)
                draw(plate, in: text, on: camera, crop: text.offsetBy(dx: 0, dy: -motion.y), alpha: strength)
            }
        }
    }

    /// History shows just the time. Move those same digits along the
    /// Timeline rail, then reveal “elapsed” in the space they made.
    private func duration(_ pane: Plate, on camera: Camera, motion m: CardMotion, alpha: Double) {
        let font = Typography.caption.tabular.nsFont
        let travel = (" elapsed" as NSString).size(withAttributes: [.font: font]).width
        let y = m.head - Pane.rail + Space.base
        let end = Scrub.right + Space.hairline
        let word = box(end - travel, y, travel, Pane.rail - 2 * Space.base)
        let age = word.offsetBy(dx: -travel, dy: 0)
        let area = age.union(word).offsetBy(dx: 0, dy: m.y)
        draw(in: area, on: camera, alpha: alpha, colour: Palette.sidebarFooter)
        let t = m.time - Edit.timeline
        let shift = travel * (1 - ease(t, 0, 0.36))
        draw(pane, in: age.offsetBy(dx: shift, dy: m.y), on: camera, crop: age, alpha: alpha)
        draw(pane, in: word.offsetBy(dx: 0, dy: m.y), on: camera, crop: word, alpha: alpha * ease(t, 0.275, 0.48))
    }

    private func taskRow(on camera: Camera, motion m: CardMotion, mouse: CGPoint, closed: Plate, alpha: Double) -> Double {
        if m.open <= 0 {
            draw(closed, in: closed.bounds.offsetBy(dx: 0, dy: m.y), on: camera, alpha: alpha)
            return closed.size.height
        }
        let a = Rows(.asking, m.from)
        let b = Rows(.asking, m.to)
        let old = cached(a.key) { Artwork.render(a.focus) }
        let new = cached(b.key) { Artwork.render(b.focus) }
        let height = mix(closed.size.height, mix(old.size.height, new.size.height, m.slide), m.open)
        let frame = box(Space.inset, m.y, Desk.sidebar.width - 2 * Space.inset, height)
        if m.lift > 0 {
            let pulse = pow(cos((time - Edit.ask) * .pi / Motion.beckon), 2)
            let sweep = ease(time, Edit.history - 0.1, Edit.history + 0.88) + ease(time, Edit.timeline - 0.1, Edit.timeline + 0.88)
            let mark = camera.project(point(frame.maxX - Space.base - Size.statusMark / 2, frame.minY + Size.row / 2))
            let centre = mix(mark, screenCentre, m.lift)
            draw(in: gate, alpha: alpha * m.lift, colour: Palette.amber, mode: .orbitLight,
                 params: vec(m.lift, pulse, sweep, (time - Edit.open) / (Edit.close - Edit.open)),
                 outline: [vec(centre.x, centre.y)])
            let focus = box(frame.midX - 368, frame.midY - 349, 736, 698)
            draw(in: focus, on: camera, alpha: alpha * 0.091 * m.lift, colour: Palette.amber, mode: .light)
        }
        if m.slide == 1 {
            // The closed pill is indented. Grow it out to the project margin
            // and uncover the tabs without dimming the shared row above them.
            let inset = Space.section * (1 - m.fill)
            let pill = box(frame.minX + inset, frame.minY, frame.width - inset, height)
            let radius = mix(Radius.control, Radius.panel, m.fill)
            let safe = closed.bounds.insetBy(dx: Space.inset + Space.tight, dy: Space.tight)
            let limits = vec((safe.minX + Space.section) / closed.size.width, safe.minY / closed.size.height,
                             safe.maxX / closed.size.width, safe.maxY / closed.size.height)
            let tabs = ease(height, m.head - Space.gap, m.head + Space.base)
            draw(new, in: pill, on: camera, crop: pill.offsetBy(dx: 0, dy: -m.y),
                 radius: radius, edge: Hairline.thickness * m.lift, shadow: Space.margin * m.lift, alpha: alpha,
                 mode: m.fill < 1 ? .unfold : .image, params: vec(m.fill, new.size.height / closed.size.height, tabs, Space.tight),
                 outline: [limits, Palette.sidebarFooter.rgba], field: closed.texture)
            draw(in: pill, on: camera, radius: radius, edge: Hairline.thickness, alpha: alpha * (1 - m.fill),
                 colour: Palette.selectedEdge, mode: .border)
        } else {
            // The tab names stay still. The rule slides to the next name while
            // the new deck slips in below it. A flat crop always keeps type sharp.
            draw(in: frame, on: camera, radius: Radius.panel, shadow: Space.margin * m.lift, alpha: alpha, colour: Palette.surface)
            // Extend the top past the tab rule before clipping it, so only
            // the two outside corners round off as the deck travels.
            let header = box(Space.inset, 0, frame.width, m.head + Radius.panel)
            let rail = box(Space.inset, m.y, frame.width, m.head)
            for (art, weight, delta) in [(old, 1 - m.slide, -m.slide), (new, m.slide, 1 - m.slide)] where weight > 0 {
                draw(art, in: header.offsetBy(dx: 0, dy: m.y), on: camera, crop: header,
                     radius: Radius.panel, alpha: alpha * (delta < 0 ? 1 : weight), clip: rail)
                let deck = box(Space.inset + Space.tight, m.head, frame.width - 2 * Space.tight, art.size.height - m.head - Space.tight)
                let shift = (frame.width - 2 * Space.tight) * delta
                let visible = frame.insetBy(dx: Space.tight, dy: Space.tight)
                draw(art, in: deck.offsetBy(dx: shift, dy: m.y), on: camera, crop: deck,
                     alpha: alpha, clip: visible)
            }
            if m.to == .timeline { duration(new, on: camera, motion: m, alpha: alpha) }
            let rule = box(frame.minX + Space.tight, m.y + m.head - Size.tabIndicator,
                           frame.width - 2 * Space.tight, Size.tabIndicator)
            let strip = box(rule.minX, rule.minY - Hairline.thickness, rule.width, rule.height + Hairline.thickness)
            draw(in: strip, on: camera, alpha: alpha, colour: Palette.sidebarFooter)
            draw(in: box(rule.minX, rule.maxY - Hairline.thickness, rule.width, Hairline.thickness),
                 on: camera, alpha: alpha, colour: Palette.border)
            let start = m.tab(m.from), end = m.tab(m.to)
            draw(in: box(mix(start.minX, end.minX, m.slide), rule.minY, mix(start.width, end.width, m.slide),
                         Size.tabIndicator), on: camera, alpha: alpha, colour: Palette.text)
            draw(in: frame, on: camera, radius: Radius.panel, edge: Hairline.thickness, alpha: alpha,
                 colour: Palette.borderStrong, mode: .border)
        }
        if m.scrubbing { scrub(b, on: camera, frame: frame, motion: m, mouse: mouse, alpha: alpha) }
        return height
    }

    private func scrub(_ rows: Rows, on camera: Camera, frame: CGRect,
                       motion m: CardMotion, mouse: CGPoint, alpha: Double) {
        let scale = 4.0
        func sample(_ p: CGPoint) -> Plate {
            let at = Scrub.path.anchor(p)
            return cached("scrub-\(at)", scale: scale) { Artwork.render(rows.plot(at: at), scale: scale) }
        }

        // SwiftUI snaps the line to the backing pixels of the plot. Interpolate
        // its two neighbours so the playhead stops exactly under the pointer.
        let local = point(mouse.x - Scrub.left, mouse.y - m.plotTop)
        let x = local.x * scale
        let first = sample(point(floor(x) / scale, local.y))
        let second = sample(point(ceil(x) / scale, local.y))
        let crop = box(Space.inset + Space.base + Hairline.thickness, Space.gap + Hairline.thickness,
                       frame.width - 2 * (Space.base + Hairline.thickness),
                       first.size.height - Space.gap - Space.base - 2 * Hairline.thickness)
        let top = m.y + m.head
        draw(second, in: crop.offsetBy(dx: 0, dy: top), on: camera, crop: crop, radius: Radius.group,
             alpha: alpha, mode: .dissolve, params: vec(x - floor(x)), field: first.texture)

        // The pointer crosses two narrow gaps between the marks. Give the
        // readout time to leave, so the hint never flashes between commands.
        let path = Scrub.path
        guard let change = path.change(at: time, direct: m.direct) else { return }
        let readout = path.readout.offsetBy(dx: 0, dy: m.plotTop)
        let (stamp, words) = readout.divided(atDistance: change.fixed, from: .maxXEdge)
        let label = sample(point(change.at.x - Scrub.left, change.at.y))
        draw(in: words, on: camera, alpha: alpha, colour: Palette.surfaceRaised)
        draw(label, in: words.offsetBy(dx: 0, dy: change.shift), on: camera,
             crop: words.offsetBy(dx: 0, dy: -top), alpha: alpha * change.weight, clip: words)
        draw(label, in: stamp, on: camera, crop: stamp.offsetBy(dx: 0, dy: -top), alpha: alpha)
    }
}

@MainActor
private struct CardMotion {
    let time: Double
    let y: Double
    let head: Double
    let open, fill, slide, lift: Double
    let from, to: BackgroundCard.Tab
    let click: Double
    let direct: Bool

    init(_ t: Double, y: Double, height: Double, direct: Bool) {
        self.direct = direct
        time = t
        self.y = y
        head = height + Size.control + Space.base
        open = ease(t, Edit.open, Edit.open + 0.58) - ease(t, Edit.close, Edit.close + 0.46)
        lift = ease(t, Edit.open - 0.05, Edit.open + 0.52) - ease(t, Edit.close, Edit.close + 0.46)
        fill = ease(t, Edit.open, Edit.open + 0.245) - ease(t, Edit.close + 0.254, Edit.close + 0.46)
        let steps = direct ? [Edit.timeline] : [Edit.open, Edit.history, Edit.timeline, Edit.close, Edit.focus]
        click = steps.min { abs($0 - t) < abs($1 - t) }!
        if t < (direct ? Edit.timeline : Edit.history) {
            from = .now
            to = .now
            slide = 1
        } else {
            from = direct || t < Edit.timeline ? .now : .history
            to = t < Edit.timeline ? .history : .timeline
            let change = to == .history ? Edit.history : Edit.timeline
            slide = ease(t, change, change + 0.48)
        }
    }

    func tab(_ item: BackgroundCard.Tab) -> CGRect {
        var x = Space.inset + RowPaneLayout.words(.standard)
        for tab in BackgroundCard.Tab.allCases {
            let width = (tab.label as NSString).size(withAttributes: [.font: Typography.body.nsFont]).width
            if tab == item { return box(x, y + head - Pane.rail, width, Pane.rail) }
            x += width + Space.section
        }
        preconditionFailure()
    }

    var plotTop: Double { y + head + Space.gap + Space.inset }
    var pointer: Double { during(time, Edit.open - 1.15, Edit.focus + 0.27, 0.22) }
    var scrubbing: Bool { time >= Edit.timeline + 0.48 && time < 34.49 }

    func mouse(_ dot: CGPoint) -> CGPoint {
        let start = glide(ease(time, 25.63, 26.59), point(552, 367), dot, bend: 36)
        func target(_ item: BackgroundCard.Tab) -> CGPoint {
            let frame = tab(item)
            return point(frame.midX, frame.maxY - Space.base)
        }
        let h = direct ? start : glide(ease(time, 27.75, 29.08), start, target(.history), bend: -18)
        let l = glide(ease(time, 30.71, 31.33), h, target(.timeline), bend: 5)
        guard time > 31.80 else { return l }
        if direct {
            let question = Scrub.path.question
            return glide(ease(time, 31.8, 32.74), l, point(question.x, plotTop + question.y), bend: Space.gap)
        }
        let waiting = Scrub.path.position(time, from: l, top: plotTop)
        let closer = point(dot.x - Size.slot / 2 - Space.tight - Size.chevron / 2, dot.y)
        let close = glide(ease(time, 34.27, 34.68), waiting, closer, bend: 12)
        // Closing the card leaves the list active. Clicking the task itself
        // returns the keyboard to the terminal before the arrow keys arrive.
        return glide(ease(time, Edit.close + 0.08, Edit.focus - 0.04), close,
                     point(292, dot.y - Space.snug), bend: Space.base)
    }
}

/// Locate the two command bars and the question in the same projection
/// AiTerm uses for drawing and hit testing.
@MainActor
private struct Scrub {
    static let left = Space.inset + RowPaneLayout.marks(.standard) + RowPaneLayout.markInset(.standard)
    static let right = Desk.sidebar.maxX - 2 * Space.inset - Space.base
    static let path = Scrub()

    private let plot: TimelinePlot
    let entry: Double
    let readout: CGRect
    let commonTime: Double
    let questionText: Double
    let first, second, question: CGPoint

    private init() {
        let lanes = Rows(.asking, .timeline).activity.timeline!.lanes
        let clock = Snapshots.clock
        let chart = TimelineChart(lanes: lanes, now: clock.now, calendar: clock.calendar)
        let plot = TimelinePlot(chart: chart, width: Self.right - Self.left, scale: .standard)
        self.plot = plot
        readout = box(Self.left, plot.height + plot.rowHeight + Hairline.thickness,
                      Self.right - Self.left, plot.rowHeight).insetBy(dx: -Space.hairline, dy: Space.hairline)
        let zero = Self.left + plot.leading
        func stop(_ lane: TaskLanes.Lane, _ index: Int, at fraction: Double = 0.5) -> CGPoint {
            let row = plot.rows.firstIndex { $0.lane == lane }!
            let bar = plot.rows[row].bars[index]
            return point(zero + bar.x + bar.width * fraction, (Double(row) + 0.5) * plot.rowHeight)
        }
        let agents = plot.rows.first { $0.lane == .agents }!
        entry = zero + agents.bars[0].x / 2
        first = stop(.commands, 0)
        second = stop(.commands, 1, at: 0.42) // Let the axis reach “now” at the question.
        question = stop(.waiting, 0)

        let hit = plot.hit(at: point(question.x - Self.left, question.y))!
        let prefix = chart.detail(hit).label.dropLast(Orbit.question.count)
        let lead = (String(prefix) as NSString).size(withAttributes: [.font: Typography.label.nsFont])
        questionText = Self.left + lead.width

        // The last command and the question began in the same minute.
        // Leave the time standing while the name changes underneath.
        func detail(_ at: CGPoint) -> String? {
            plot.hit(at: point(at.x - Self.left, at.y)).map { chart.detail($0).time }
        }
        if let stamp = detail(second), !stamp.isEmpty, detail(question) == stamp {
            let font = Typography.caption.tabular.nsFont
            commonTime = ceil((stamp as NSString).size(withAttributes: [.font: font]).width) + Space.base
        } else { commonTime = 0 }
    }

    /// Vertical movement only changes the hit, so reuse the same native
    /// drawing along a bar and another in the air between bars.
    func anchor(_ p: CGPoint) -> CGPoint {
        guard p.y >= 0, p.y < plot.height else { return point(0, -1) }
        let row = floor(p.y / plot.rowHeight)
        return point(p.x, plot.hit(at: p) == nil ? 0 : (row + 0.5) * plot.rowHeight)
    }

    func change(at t: Double, direct: Bool) -> (at: CGPoint, shift: Double, weight: Double, fixed: Double)? {
        let hint = point(Self.left, -1)
        let cuts = direct ? [(32.57, hint, question)] : [(32.29, hint, first), (32.92, first, second),
                    (33.54, second, question), (34.34, question, hint)]
        for (cut, before, after) in cuts where abs(t - cut) < 0.115 {
            let weight = ease(abs(t - cut), 0, 0.092)
            let shift = Space.tight * (1 - weight)
            let stamp = before == second && after == question ? commonTime : 0
            return t < cut ? (before, -shift, weight, stamp) : (after, shift, weight, stamp)
        }
        return nil
    }

    /// Skirt the agent bar on the way down and back up. Passing straight
    /// through it would flash an extra detail for a couple of frames.
    func position(_ t: Double, from tab: CGPoint, top: Double) -> CGPoint {
        let approach = mix(tab.x, entry, ease(t, 31.80, 32.11))
        let test = mix(approach, first.x, ease(t, 32.09, 32.38))
        let suite = mix(test, second.x, ease(t, 32.75, 33.10))
        let far = mix(suite, Self.right, ease(t, 33.33, 33.51))
        let x = mix(far, question.x, ease(t, 33.56, 33.74))
        let down = mix(tab.y, top + first.y, ease(t, 31.83, 32.27))
        return point(x, mix(down, top + question.y, ease(t, 33.37, 33.70)))
    }
}

extension Stage {
    /// An AppKit pop-up is a separate window. Take the real command from the
    /// Operator heading and stage it in the app's own menu chrome.
    func signalMenu(on camera: Camera) {
        let t = time
        let add = Desk.add, x = add.x
        let arrival = ease(t, 44.17, Edit.add - 0.09)
        let item = Desk.newSignal
        let choose = ease(t, Edit.add + 0.1, Edit.signal - 0.13)
        let press = ease(t, Edit.add - 0.28, Edit.add)
        // Arc over the text and land in the room to the right of the ellipsis.
        let location = glide(choose, glide(arrival, point(791, 468), add, bend: 42), item, bend: 13)
        let opening = out(t, Edit.add, Edit.add + 0.19)
        let top = add.y + Space.block - Space.base * (1 - opening)
        let hover = ease(location.y - top, -Space.tight, Space.gap)
        let menu = opening - ease(t, Edit.signal, Edit.signal + 0.12)

        let plus = cached("op-plus") {
            Artwork.render(Image(systemName: "plus").font(Typography.label)
                .foregroundStyle(Palette.text).frame(width: Size.slot, height: Size.slot)
                .background(Palette.controlActive, in: RoundedRectangle(cornerRadius: Radius.chip)))
        }
        draw(plus, in: box(x - Size.slot / 2, add.y - Size.slot / 2, Size.slot, Size.slot),
             on: camera, alpha: press)
        if menu > 0 {
            func command(_ over: Bool) -> Plate {
                cached("add-menu-\(over)") {
                    let controller = Rows(.finished).owner
                    let choices = SectionHeading.addCommands(kind: .operator, hasDecisions: false, controller: controller)
                    return Artwork.render(Text(choices[0][0].title).font(Typography.body)
                        .foregroundStyle(over ? Palette.onAccent : Palette.text)
                        .padding(.horizontal, Space.block).frame(minWidth: 132, minHeight: Size.menuRow, alignment: .leading)
                        .background(over ? Palette.accent : .clear, in: RoundedRectangle(cornerRadius: Radius.chip))
                        .padding(Space.tight).menuChrome().padding(Space.part))
                }
            }
            let plate = command(true)
            let area = box(x - Space.gap - Space.part, top - Space.part, plate.size.width, plate.size.height)
            draw(plate, in: area, on: camera, alpha: menu, mode: .dissolve,
                 params: vec(hover), field: command(false).texture)
        }
        pointer(location, on: camera, click: t < Edit.add + 0.37 ? Edit.add : Edit.signal,
                alpha: during(t, 44.14, Edit.signal + 0.12, 0.2))
    }
}
