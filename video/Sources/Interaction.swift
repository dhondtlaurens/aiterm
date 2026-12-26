import SwiftUI
import AiTermUI
@testable import AiTerm

extension Stage {
    /// Use the system pointer and its true hotspot. Limit the effect of a macro
    /// push on cursor size so the pointer never obscures the item it selects.
    func pointer(_ position: CGPoint, on camera: Camera, click: Double, alpha: Double = 1) {
        guard alpha > 0 else { return }
        let arrow = NSCursor.arrow
        let image = cached("arrow") {
            Artwork.render(Image(nsImage: arrow.image).padding(Space.base)
                .shadow(color: Palette.markInk, radius: Space.hairline, y: Space.hairline))
        }
        let p = camera.project(position)
        let dt = time - click
        let press = ease(dt, -0.07, 0.015) - ease(dt, 0.015, 0.16)
        let scale = min(3.2, max(2.2, camera.scale * 1.1)) * (1 - 0.16 * press)
        let f = out(dt, 0, 0.32)
        if dt > 0 && dt < 0.32 {
            let radius = scale * mix(Space.tight, Space.block, f)
            draw(in: box(p.x - radius, p.y - radius, radius * 2, radius * 2), radius: radius,
                 edge: scale * (1.0 - f), alpha: 0.36 * (1 - f) * alpha, colour: Palette.keycapFill)
        }
        draw(image, in: box(p.x - (arrow.hotSpot.x + Space.base) * scale,
            p.y - (arrow.hotSpot.y + Space.base) * scale, image.size.width * scale, image.size.height * scale), alpha: alpha)
    }

    func caret(_ text: String, style: TypeStyle, at origin: CGPoint, on camera: Camera, alpha: Double) {
        let w = (text as NSString).size(withAttributes: [.font: style.nsFont]).width
        draw(in: box(origin.x + w, origin.y, Hairline.thickness, Size.editorLine), on: camera, alpha: alpha, colour: Palette.accent)
    }

    func focus(_ field: CGRect, on camera: Camera, alpha: Double, feather: Vector) {
        let halo = Space.tight
        let ring = cached("focus-\(field.width)") {
            Artwork.render(Color.clear.frame(width: field.width, height: field.height).focusRing(true).padding(halo))
        }
        draw(ring, in: field.insetBy(dx: -halo, dy: -halo), on: camera, alpha: alpha, mode: .feather, params: feather)
    }

    func press(_ frame: CGRect, on camera: Camera, in pane: Plate, at t: Double) {
        let pressure = during(time, t - 0.09, t + 0.12, 0.07)
        guard pressure > 0 else { return }
        draw(pane, in: frame, on: camera, crop: frame, radius: Radius.control, alpha: pressure,
             mode: .pressed, params: Palette.accentPressed.rgba, outline: [Palette.surface.rgba])
    }
}

/// A film transition between two native steps. Move the indicator along
/// the rail and slip the controls underneath the stationary window chrome.
struct StepChange {
    let previous: Plate
    let amount: Double
    let indicator: CGRect

    init?(_ elapsed: Double, widths: (Double, Double), previous: @autoclosure () -> Plate) {
        guard elapsed >= 0, elapsed < 0.32 else { return nil }
        self.previous = previous()
        amount = elapsed / 0.32
        let start = PaneMeasures(self.previous.size.width).edge
        let p = ease(amount, 0, 1)
        let x = start + (widths.0 + Space.margin) * p
        indicator = box(x, Pane.header - Size.tabIndicator, mix(widths.0, widths.1, p), Size.tabIndicator)
    }
}

extension Stage {
    /// Delay the trailing help column until the stack clears the text.
    func reserveColumn(beside card: CGRect, on camera: Camera, dock: Double) -> Vector {
        let edge = camera.project(point(card.maxX, card.midY))
        return vec(edge.x - 88, edge.x + 130, 1 - ease(dock, 0.68, 0.955), 1)
    }

    func panel(_ pane: Plate, on camera: Camera, alpha: Double, feather: Vector, change: StepChange? = nil, recess: Double = 0) {
        let header = box(pane.dock.right - Pane.stack, 0, Pane.stack, Pane.header - Hairline.thickness)
        let bottom = pane.size.height - 2 * Space.block - Size.control - Hairline.thickness
        let move = vec(change?.amount ?? 1, Pane.header, bottom, Space.block)
        // Keep the lifted controls in focus. Let fine print on the sheet
        // fall out of focus before the glass passes in front of it.
        let pull = ease(1 - alpha, 0, 0.62)
        let back = camera.focused(on: pane.bounds.centrePoint, iris: 72 * pull, shift: -836 * pull)
        draw(pane, in: pane.bounds, on: back, radius: Radius.panel, edge: Hairline.thickness, shadow: 35,
             alpha: alpha, mode: .pane, params: feather, clip: header,
             outline: [Palette.sidebarFooter.rgba, Palette.surfaceRaised.rgba, move, change?.indicator.vector ?? .zero,
                       Palette.surface.rgba, Palette.text.rgba, vec(recess)], field: change?.previous.texture)
    }
}
