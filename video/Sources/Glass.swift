import Metal
import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// The point in PaneHeader where a moving stack meets its native counterpart.
/// A narrow pane pulls the stack nearer its right edge.
struct StackDock {
    let width: Double
    let right: Double
    let anchor: CGPoint

    init(_ width: Double) {
        let measures = PaneMeasures(width)
        self.width = width
        right = width - (measures.isNarrow ? Pane.stackInset : measures.edge)
        anchor = point(right - Pane.stack / 2, Pane.stackTop + Pane.stack * GlassMark.sheetMiddle.y / PaneStack.width)
    }

    func lens(on camera: Camera) -> Camera {
        Camera(0, 0, camera.width * PaneStack.width / Pane.stack, at: camera.project(anchor))
    }
}

extension Plate {
    var dock: StackDock { StackDock(size.width) }
}

/// A small light inside a moving glass pane, in the pane's own coordinates.
struct GlassLight {
    let pane: Int
    let point: CGPoint
    let radius, power: Double
    let tint: Color
}

/// The app places its stack in an isometric projection. Invert that projection
/// for the close-ups, then bring the camera back to the app's angle to dock.
struct Isometry {
    private static let face = StackLines.onFace
    static let unit = sqrt(2.0) * face.a
    static let height = sqrt(2 * (face.a * face.a - face.b * face.b))
    var axes: Vector

    init(orbit: Double, elevation: Double) {
        let a = .pi / 4 + .pi / 180 * orbit
        let b = asin(Self.face.b / Self.face.a) + .pi / 180 * elevation
        axes = vec(cos(a), sin(a), cos(b), sin(b))
    }

    static func foot(_ p: CGPoint) -> CGPoint {
        let across = (p.x - GlassMark.sheetMiddle.x) / (2 * face.a)
        let down = (p.y - GlassMark.sheetMiddle.y) / (2 * face.b)
        return point(down + across, down - across)
    }

    /// The app draws a pane's height and thickness along the sheet's Y and
    /// vertical Z, so the two components of each vector determine both.
    static func yz(_ dx: Double, _ dy: Double) -> CGPoint {
        let y = -dx / face.a
        return point(y, (face.b * y - dy) / height)
    }
}

extension Stage {
    /// Constrain the pool of light and its guides to the same header as the
    /// stack. Grow the mask beyond the image as the stack leaves the sheet.
    func aperture(_ dock: StackDock, on camera: Camera, fit: Double) {
        let top = camera.project(point(dock.anchor.x, 0)).y
        let bottom = camera.project(point(dock.anchor.x, Pane.header)).y
        let right = camera.project(point(dock.width, Pane.header / 2)).x
        aperture(top: mix(-460, top, fit), bottom: mix(gate.maxY + 460, bottom, fit),
                 right: mix(gate.maxX + 460, right, fit), feather: 380 * (1 - fit))
    }

    /// Camera coordinates have their origin in the top sheet's centre. Spacing
    /// and relative opacity follow the actual step change, even part way up.
    func glass(_ marks: [StackMark], on camera: Camera, step: Double = 0, assembly: Double = 1,
               alpha: Double = 1, spread: Double = 1, grid: Double = 1,
               orbit: Double = 0, elevation: Double = 0, lastInk: Double = 1,
               lamp: Color? = nil, power: Double = 0, glow: GlassLight? = nil) {
        guard alpha > 0 else { return }
        let current = min(marks.count - 1, max(0, Int(step)))
        let next = min(current + 1, marks.count - 1)
        let tint = marks[current].glass.glow.mix(with: marks[next].glass.glow, by: step - Double(current))
        let light = lamp ?? tint
        let view = Isometry(orbit: orbit, elevation: elevation)
        draw(in: box(-480, -398, 960, 796), on: camera, alpha: alpha * 0.11, colour: light, mode: .light)
        draw(in: box(-820, -660, 1640, 1320), on: camera, alpha: alpha * grid,
             colour: Palette.muted, mode: .guides, params: vec(124 * spread), outline: [view.axes])
        let focus = mix(view.focus(marks[current].glass, glow: glow),
                        view.focus(marks[next].glass), step - Double(current))
        let base = spread > 0 ? 2 : 0
        let places = (0..<(marks.count + base)).map { StackGeometry.place(of: $0, at: step) }
        for index in places.indices.reversed() {
            let position = places[index]
            let opacity = alpha * position.opacity
            guard opacity > 0.002 else { continue }
            let turn = min(2, max(0, assembly - Double(index)))
            let mark = index < marks.count ? marks[index] : nil
            // The camera looks through as many as three sheets before this one.
            var above = Vector.zero, strength = Vector.zero
            for (slot, higher) in places[..<index].suffix(3).enumerated() {
                above[slot] = Float((position.offset - higher.offset) * spread / Isometry.unit)
                // The outgoing sheet evaporates as it lifts. Once the guides
                // have left there should be no kink across the rising mark.
                let solid = higher.offset < 0 ? ease(higher.guides, 0.13, 1) : 1
                strength[slot] = Float(higher.opacity * solid)
            }
            let model = Relief(mark, at: turn, axes: view.axes, focus: focus, above: above, strength: strength,
                               glow: index == current ? glow : nil)
            let field = retained(model.key) { model.surface.cast(device: device, queue: queue, pipeline: grind) }
            let logo: Plate?
            if model.hasLogo, let mark {
                logo = cached("logo-\(mark)", scale: 8) {
                    Artwork.render(mark.logo(size: 80), scale: 8)
                }
            } else {
                logo = nil
            }
            draw(logo, in: box(-172, position.offset * spread - 218, 344, 366), on: camera,
                 alpha: opacity, colour: light, mode: .relief,
                 params: vec(Isometry.unit, power, GlassMotion.ease(turn, 0, 0.45), index == marks.count - 1 ? lastInk : 1),
                 outline: model.uniforms, field: field.texture)
        }
    }
}

// A point of a particular pane as seen by the ray tracer. The panes start
// flat, pivot and settle on the sheet, while the camera has its own orbit.
extension Isometry {
    private func view(_ p: CGPoint, in pane: GlassPane, of mark: GlassMark, at turn: Double) -> (screen: CGPoint, depth: Double) {
        let foot = Self.foot(mark.foot(at: turn))
        let pose = pane.pose(at: turn, reach: mark.reach)
        let yz = point(0, p.y).applying(pose.front)
        let v = Self.yz(yz.x, yz.y)
        let x = foot.x + p.x * mark.scale
        let y = foot.y + v.x * mark.scale
        let z = v.y * mark.scale
        let across = x * Double(axes.x) - y * Double(axes.y)
        let along = x * Double(axes.y) + y * Double(axes.x)
        let down = along * Double(axes.w) - z * Double(axes.z)
        let depth = along * Double(axes.z) + z * Double(axes.w)
        return (point(Self.unit * across, Self.unit * down), depth)
    }

    func project(_ p: CGPoint, in pane: GlassPane, of mark: GlassMark, at turn: Double) -> CGPoint {
        view(p, in: pane, of: mark, at: turn).screen
    }

    /// Keep a face and its logo in the same focal plane. When a point of
    /// light travels along a pane, lead the focus along that same path.
    func focus(_ mark: GlassMark, glow: GlassLight? = nil) -> Double {
        let middle = point(0, mark.reach / 2)
        let first = mark.panes.first!, last = mark.panes.last!
        let a = view(first.logo?.middle ?? middle, in: first, of: mark, at: 1)
        let b = view(middle, in: last, of: mark, at: 1)
        let centre = mix(a.depth, b.depth, 0.45)
        guard let glow else { return centre }
        let hot = view(glow.point, in: mark.panes[glow.pane], of: mark, at: 1)
        return mix(centre, hot.depth, 0.74 * glow.power)
    }
}
