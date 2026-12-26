import SwiftUI
import AiTermUI

@MainActor
enum Moon {
    static let diameter = 556.0
    static let returnStart = 42.41
    static let returnEnd = 44.16
    static let origin = point(Desk.terminal.midX, 398)
    static let chars = ".,:;=+!oxvC%S#M@"

    /// White ink and its black shadow give the shader two masks in a single
    /// premultiplied strip. The overscan leaves room for light between letters.
    static var atlas: some View {
        HStack(spacing: 0) {
            ForEach(Array(chars), id: \.self) { c in
                Text(String(c)).font(ANSI.font.bold()).foregroundStyle(Palette.onAccent)
                    .frame(width: Space.inset, height: ANSI.step)
                    .shadow(color: Palette.markInk, radius: Space.tight * 0.7)
                    .padding(Space.inset)
            }
        }
    }
}

extension Stage {
    func moon(on camera: Camera) {
        // Slow the flight as it passes the sun. The same clock drives the
        // characters, lunar surface, light and camera.
        let dt = time - 39.89
        let t = time - 0.83 * dt * exp(-pow(dt / 0.32, 2))
        // The first glyphs come from the line under the shell command. Fly
        // through their plane into an orbit, then come to rest in the grid.
        let pull = ease(t, Moon.returnStart, Moon.returnEnd)
        let lift = ease(t, 38.63, 39.32) - ease(pull, 0.06, 0.97)
        let reveal = 1 - pow(1 - unit(t, 38.92, 41.92), 3)
        let at = t < Moon.returnStart ? mix(point(498, 376), screenCentre, reveal) : camera.project(Moon.origin)
        let size = t < Moon.returnEnd ? mix(mix(1666, 868, reveal), Moon.diameter * Desk.wide.scale, pull)
                                       : Moon.diameter * camera.scale
        let pen = ANSI.origin(row: 31, prefix: "  ⎿  ")
        let launch = box(pen.x, pen.y, ANSI.cell, 0)
        let spin = mix(-0.9, 0.02, ease(t, 38.84, 42.98))
        let phase = mix(0.137, 0.75 * .pi, ease(t, 39.17, 42.43))
        let gather = unit(t, 38.56, 40.94)
        // Pull through the terminal's edges. Everything outside its output,
        // including both the command and the prompt, is already on the desk.
        let width = Desk.terminal.width - Hairline.thickness * 2
        let view = vec(width * camera.scale, (Moon.diameter + Space.block) * camera.scale, pull)
        draw(in: gate, alpha: lift, colour: ANSI.blue.ink, mode: .sky, params: vec(size, spin, phase, gather),
             clip: box(at.x, at.y, 0, 0), outline: [view], at: t - Edit.send)
        let atlas = cached("moon-atlas", scale: 6) { Artwork.render(Moon.atlas, scale: 6) }
        draw(atlas, in: box(at.x - size / 2, at.y - size / 2, size, size), on: camera,
             colour: Palette.text, mode: .letters, params: vec(gather, spin, phase, lift), clip: launch, at: t - Edit.send)
        // The glint in the camera sits in front of the orbiting letters.
        if t < 40.89 {
            draw(in: gate, alpha: lift, colour: ANSI.blue.ink, mode: .flare, params: vec(at.x, at.y, size),
                 at: t - Edit.send)
        }
    }
}
