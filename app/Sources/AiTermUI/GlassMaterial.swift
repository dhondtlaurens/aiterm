import SwiftUI

/// The material of what stands on a pane's stack: panes of glass, thick enough to have walls. A recipe is one material, so
/// its shares of `Palette`'s tokens live here together, the one place besides `Palette` that derives a colour.
public struct GlassMaterial: Sendable {
    /// The front, from its lower left corner to its upper right one, and the line around it.
    public let face: Gradient
    public let rim: Gradient
    /// The far side, seen through the front, and the walls between the two: those that face up and those that face right.
    public let back: Color
    public let top: Color
    public let side: Color
    /// The band of light that crosses the front, and the soft line just inside its edge.
    public let shine: Color
    public let bevel: Color

    /// Dark and see-through: what stands behind.
    public static let smoked = GlassMaterial(
        face: stops((Palette.muted, 0.62, 0), (Palette.tertiary, 0.5, 0.5), (Palette.controlActive, 0.75, 1)),
        rim: stops((Palette.text, 0.95, 0), (Palette.muted, 0.6, 0.5), (Palette.muted, 0.55, 1)),
        back: Palette.tertiary.opacity(0.3), top: Palette.muted.opacity(0.75), side: Palette.controlActive.opacity(0.8),
        shine: Palette.onAccent.opacity(0.1), bevel: Palette.text.opacity(0.16))
    /// Bright and nearly solid: what says what the mark is.
    public static let milky = GlassMaterial(
        face: stops((Palette.onAccent, 1, 0), (Palette.text, 0.88, 0.42), (Palette.muted, 0.56, 1)),
        rim: stops((Palette.onAccent, 1, 0), (Palette.text, 0.85, 0.5), (Palette.text, 0.5, 1)),
        back: Palette.muted.opacity(0.5), top: Palette.text.opacity(0.8), side: Palette.tertiary.opacity(0.95),
        shine: Palette.onAccent.opacity(0.3), bevel: Palette.tertiary.opacity(0.35))
    /// A dark ground for a logo, which tints it.
    public static let clear = GlassMaterial(
        face: stops((Palette.controlActive, 0.9, 0), (Palette.sidebar, 0.9, 0.5), (Palette.field, 0.92, 1)),
        rim: milky.rim,
        back: Palette.button.opacity(0.9), top: Palette.text.opacity(0.75), side: Palette.tertiary.opacity(0.9),
        shine: Palette.onAccent.opacity(0.1), bevel: Palette.text.opacity(0.16))

    /// A sheet of the stack, seen from above: its face, its walls and its near edge.
    public static let sheet = stops((Palette.tertiary, 0.72, 0), (Palette.controlActive, 0.6, 0.48), (Palette.surfaceRaised, 0.62, 1))
    public static let sheetWall = stops((Palette.muted, 0.85, 0), (Palette.tertiary, 0.85, 0.5), (Palette.controlActive, 0.85, 0.52),
                                        (Palette.button, 0.85, 1))
    public static let sheetEdge = Palette.text.opacity(0.5)

    /// What is written on milky glass, and faintly drawn on smoked glass.
    public static let ink = Palette.sidebar.opacity(0.88)
    public static let etched = Palette.text.opacity(0.1)
    /// The line around the far side.
    public static let backEdge = Palette.text.opacity(0.25)

    /// Light of one colour from a middle outwards, at `strength` there: a logo's in its pane, and what glass throws on a sheet.
    public static func glow(_ colour: Color, _ strength: Double) -> Gradient {
        stops((colour, strength, 0), (colour, strength * 0.94, 0.4), (colour, strength * 0.5, 0.7), (colour, strength * 0.1, 0.9), (colour, 0, 1))
    }

    private static func stops(_ stops: (colour: Color, share: Double, at: CGFloat)...) -> Gradient {
        Gradient(stops: stops.map { .init(color: $0.colour.opacity($0.share), location: $0.at) })
    }
}
