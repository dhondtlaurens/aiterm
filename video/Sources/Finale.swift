import SwiftUI
import AiTermUI
import ImageIO

/// An orthographic turntable. The last two windows become the two sheets
/// under the icon. Match the artwork's .86/.48 isometric projection at rest,
/// then land on the shipping icon itself.
extension Stage {
    static let foldLead = 0.23

    func finale() {
        let t = time - Edit.logo
        let fold = ease(t, 0, 1.34)
        let polish = ease(t, 0.37, 1.21)
        let push = ease(t, 0.83, 2.12)
        let standing = ease(t, 1.11, 3.09)
        let retreat = ease(t, 1.95, 3.72)
        let dock = ease(t, 3.83, 5.08)
        let final = ease(t, 5.02, 5.49)

        let width = 391.0
        let centre = point(631, screenCentre.y)
        let icon = box(centre.x - width / 2, centre.y - width / 2, width, width)

        if dock > 0 {
            let tile = icon.insetBy(dx: width * 100 / 1024, dy: width * 100 / 1024)
            draw(in: tile, radius: width * 218 / 1024, edge: Hairline.thickness,
                 shadow: 35, alpha: ease(dock, 0.72, 1), colour: Palette.surface)
        }
        if final < 1 {
            let altitude = (.pi / 2) * (1 - fold) + (.pi / 10) * fold - 0.1 * push
            let elevation = mix(altitude, asin(0.48 / 0.86), retreat)
            let azimuth = mix(1.09 * fold - 1.16 * ease(t, 0.8, 2.72), .pi / 4, ease(t, 2.32, 4.1))
            let zoom = push * (1 - retreat)
            let basis = sqrt(2.0) * 0.86
            let scale = mix(mix(5.3, 5.21, fold) + 5.63 * zoom - 1.58 * retreat, width * 2.28 / 1024 * basis, dock)
            // The centre of the icon's top sheet lies 24 units below the
            // centre of the full drawing.
            let goal = point(centre.x, centre.y + 24 * width * 2.28 / 1024)
            let lens = mix(point(960 - 153 * zoom, 540 - 75 * fold + 559 * zoom + 126 * retreat), goal, dock)
            let light = ease(t, 1.69, 2.39)
            let spill = box(lens.x + 37 * scale - 980, lens.y - 473, 1960, 1300)
            draw(in: spill, alpha: 0.078 * light * (1 - dock), colour: Palette.green, mode: .light)
            // The folding windows cast their own shadows. Baking them into
            // this capture would darken the sidebar's edge a second time.
            let image = polish < 1 ? capture("last-frame") {
                operatorRows(.complete, on: Desk.wide, alpha: 1, shadow: 0)
                result(on: Desk.wide, alpha: 1, shadow: 0)
            } : nil
            foldWindows(image, at: t, axes: vec(cos(azimuth), sin(azimuth), cos(elevation), sin(elevation)),
                        framing: vec(lens.x, lens.y, scale, mix(45, 28, ease(t, 0.85, 3.82))),
                        motion: vec(fold, polish, standing, ease(t, 0.78, 1.38)),
                        expand: ease(t, 1.4, 2.66), light: light, dock: dock)
        }
        if final > 0 {
            let art = cached("icns", scale: 1) {
                let url = root.appending(path: "app/Sources/AiTerm/Resources/AiTerm.icns")
                let file = CGImageSourceCreateWithURL(url as CFURL, nil)!
                let best = (0..<CGImageSourceGetCount(file)).compactMap { CGImageSourceCreateImageAtIndex(file, $0, nil) }
                    .max { $0.width < $1.width }!
                return best
            }
            draw(art, in: icon, alpha: final)
        }
        let title = ease(t, 4.7, 5.56)
        if title > 0 {
            let name = cached("name", scale: 20) {
                Artwork.render(Text("AiTerm").font(Typography.title).foregroundStyle(Palette.text)
                    .fixedSize().padding(Space.hairline), scale: 20)
            }
            let scale = 10.1
            let frame = box(822 + (1 - title) * 62, screenCentre.y - name.size.height * scale / 2,
                            name.size.width * scale, name.size.height * scale)
            draw(name, in: frame, alpha: title)
        }
    }

    func foldWindows(_ image: Plate?, at t: Double, axes: Vector, framing: Vector, motion: Vector,
                     expand: Double = 0, light: Double = 0, dock: Double = 0, alpha: Double = 1) {
        let scale = Desk.wide.scale
        func placement(_ rect: CGRect) -> CGRect {
            let p = Desk.wide.project(rect.origin)
            return box(p.x, p.y, rect.width * scale, rect.height * scale)
        }
        let sidebar = placement(Desk.sidebar)
        let terminal = placement(Desk.terminal)
        // Settle the capture's antialiasing while the type is still in
        // register. Leave the live shadows and window edges undisturbed.
        if t < 0 {
            let room = terminal.insetBy(dx: Space.tight, dy: Space.tight)
            draw(image, in: room, crop: room, radius: Radius.panel * scale - Space.tight,
                 alpha: ease(t, -Self.foldLead, 0))
            return
        }
        let packet = [
            axes, framing, motion, vec(t, expand, light, dock),
            vec(sidebar.midX, sidebar.midY, sidebar.width, sidebar.height),
            vec(terminal.midX, terminal.midY, terminal.width, terminal.height),
            Palette.itermPrompt.rgba, Palette.text.rgba,
            Palette.sidebar.rgba, Palette.muted.rgba,
            vec(Radius.panel, Desk.sideShadow, Desk.terminalShadow, scale)
        ]
        draw(image, in: gate, alpha: alpha, mode: .crystal, outline: packet)
    }
}
