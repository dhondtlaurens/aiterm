import SwiftUI
import CoreText
import AiTermUI

/// In the sidebar and sheets, words are set in proportional text. In iTerm
/// they occupy fixed cells. Slice the actual artwork at the glyph advances
/// so the lettering is identical at both ends of a move.
@MainActor
struct Transfer {
    let offsets: [Double]
    let row: String
    let indent: Double
    let scale: Double
    let width: Double

    private init(_ text: String, from style: TypeStyle, prefix: String = "", scale: Double = 6) {
        self.scale = scale
        row = prefix + text
        indent = (prefix as NSString).size(withAttributes: [.font: ANSI.type]).width
        let string = NSAttributedString(string: text, attributes: [.font: style.nsFont])
        let line = CTLineCreateWithAttributedString(string)
        var i = 0
        offsets = [0] + text.map { c in
            i += c.utf16.count
            return CTLineGetOffsetForStringIndex(line, i, nil)
        }
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    static let reply = Transfer(Review.proposal, from: Typography.body, prefix: Reply.prefix)
    static let question = Transfer(Orbit.question, from: Typography.label, scale: ANSI.macro)

    var count: Int { offsets.count - 1 }
    func turn(_ i: Int, at t: Double) -> Double {
        let start = 0.13 + 0.56 * Double(i) / Double(count)
        return ease(t, start, start + 0.18)
    }

    func width(at progress: Double) -> Double { mix(width, Double(count) * ANSI.cell, progress) }

    /// Move the spacing with the glyphs. As the first letters acquire their
    /// terminal widths, share the remaining space along the rest of the line.
    func step(_ i: Int, at progress: Double) -> Double {
        let factor = mix(progress, turn(i, at: progress), 0.52)
        return mix(offsets[i + 1] - offsets[i], ANSI.cell, factor)
    }
}

@MainActor
enum Reply {
    static let picker = box(64, 180, 588, 87)
    static let decision = box(64, 283, 588, 220)
    static let source = point(81, 477)
    static let line = 6
    static let prefix = "› "
    static let anchor = ANSI.origin(row: line, prefix: prefix)
    static let handoff = Edit.answer - 0.19
    static let lands = 69.08
    static let ready = lands - 0.17

    static func desk(_ t: Double) -> Camera {
        Camera(582, 231, 1108, pitch: -6, yaw: 7, roll: -2)
            .to(Camera(505, 187, 1052, yaw: 3), ease(t, Edit.answer, ready))
            .to(Desk.wide, ease(t, Edit.test - 0.56, Edit.test + 0.71))
    }

    static func arrival(_ t: Double) -> Double { ease(t, Edit.answer + 0.03, ready) }

    static func right(_ t: Double) -> Camera {
        var lens = desk(t)
        lens.centre.x += 1204 * (1 - arrival(t))
        return lens
    }
}

extension Stage {
    /// Isolate the last line of the card. With the window out of focus,
    /// its frame closes around the reply and becomes the terminal highlight.
    func carry(_ pane: Plate, from source: Camera) {
        let t = time
        let lift = ease(t, Reply.handoff + 0.052, 68.52)
        let travel = ease(t, 68.52, Reply.lands - 0.064)
        let here = Reply.source
        let focus = Camera(here.x, here.y, 628, at: point(452, 539))
        let first = source.to(focus, lift)
        let last = Reply.right(Reply.lands).matching(here, to: Reply.anchor, by: 1)
        let lens = first.to(last, travel, tracking: here)
        let reply = Transfer.reply
        let padding = Space.gap
        let line = box(here.x - padding, here.y - Size.control / 2, reply.width(at: 0) + 2 * padding, Size.control)
        if lift < 1 {
            let frame = mix(Reply.decision, line, lift)
            draw(pane, in: frame, on: lens, crop: frame, radius: Radius.group, edge: Hairline.thickness,
                 shadow: Space.block, mode: .focus, params: vec(ease(t, Reply.handoff, 68.24), ease(lift, 0.62, 0.91)),
                 outline: [line.vector, Palette.surfaceRaised.rgba])
            return
        }
        let expand = ease(t, Reply.ready - 0.05, Reply.lands)
        let column = Reply.anchor.x - Desk.terminal.minX - Space.gap
        let row = box(here.x - column, here.y - ANSI.step / 2, Desk.terminal.width - 2 * Space.gap, ANSI.step)
        let width = reply.width(at: travel)
        let field = mix(box(line.minX, line.minY, width + 2 * padding, line.height), row, expand)
        let ground = Palette.surfaceRaised.mix(with: ANSI.message, by: travel)
        draw(in: field, on: lens, radius: Radius.group * (1 - expand),
             edge: Hairline.thickness * (1 - expand), shadow: Space.block * (1 - expand),
             colour: ground)

        let shine = during(t, 68.52, 68.96, 0.145)
        draw(in: field, on: lens, radius: Radius.group * (1 - expand), alpha: 0.74 * shine * (1 - expand),
             colour: Palette.green, mode: .reflection, params: vec(travel, 1))
        transfer(reply, source: pane, row: here, from: here, on: lens, travel: travel)
    }

    func transfer(_ phrase: Transfer, source: Plate, row: CGPoint, from here: CGPoint, on lens: Camera, travel: Double) {
        let mono = response(phrase.row, scale: phrase.scale)
        let ink = [Palette.surfaceRaised.rgba, Palette.text.rgba]
        let extent = (0..<phrase.count).reduce(0.0) { $0 + phrase.step($1, at: travel) }
        let fit = phrase.width(at: travel) / extent
        var pen = here.x
        for i in 0..<phrase.count {
            let at = phrase.offsets[i]
            let width = phrase.offsets[i + 1] - at
            let advance = Double(i) * ANSI.cell
            let turn = phrase.turn(i, at: travel)
            let step = phrase.step(i, at: travel) * fit
            let x = pen + step / 2
            pen += step
            let y = here.y - Space.tight * sin(.pi * turn)
            let depth = Space.block * sin(.pi * turn)
            let area = box(x - width / 2, y - ANSI.step / 2, width, ANSI.step)
            let tile = box(row.x + at, row.y - ANSI.step / 2, width, ANSI.step)
            let cell = box(x - ANSI.cell / 2, y - ANSI.step / 2, ANSI.cell, ANSI.step)
            let glyph = box(Space.tight + phrase.indent + advance, 0, ANSI.cell, ANSI.step)
            draw(source, in: area, on: lens, crop: tile, alpha: 1 - turn * turn, depth: depth,
                 mode: .label, outline: ink)
            draw(mono, in: cell, on: lens, crop: glyph, alpha: 1 - (1 - turn) * (1 - turn), depth: depth)
        }
    }
}
