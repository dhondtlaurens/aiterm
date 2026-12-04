import SwiftUI

/// Round marks share a 15% stroke, kept inside their diameter. A trimmed circle's
/// centered stroke needs the same half-stroke inset that strokeBorder supplies.
public enum RingGeometry {
    public static func strokeWidth(_ diameter: CGFloat) -> CGFloat { diameter * 0.15 }
    public static func inset(_ diameter: CGFloat) -> CGFloat { strokeWidth(diameter) / 2 }
    /// How far the glow of a ring that waits on you reaches at its peak: 30% of the diameter, 3 pt at 10,
    /// so it scales with the mark as the stroke does.
    public static func glowRadius(_ diameter: CGFloat) -> CGFloat { diameter * 0.3 }
}
