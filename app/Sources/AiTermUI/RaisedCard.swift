import SwiftUI

public extension View {
    /// The card content stands on where it lies on a surface: `Palette.surfaceRaised` in `Radius.group`, edged inside. One
    /// that waits on you is edged in amber. `clickThrough` leaves a click on its bare ground to what is behind it: a
    /// form's cards, whose ground closes an open list.
    func raisedCard(waits: Bool = false, clickThrough: Bool = false) -> some View {
        modifier(RaisedCard(waits: waits, clickThrough: clickThrough))
    }
}

/// | State | Look |
/// | --- | --- |
/// | At rest | `Palette.surfaceRaised` in `Radius.group`, a `Hairline` of `Palette.border` inside its edge |
/// | Waits on you | The edge in `Palette.statusChipAttentionStroke` |
///
/// What it holds stands on `Surface.raised`; the caller pads it.
private struct RaisedCard: ViewModifier {
    let waits: Bool
    let clickThrough: Bool
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: scale(Radius.group))
        content
            .surface(.raised)
            .background {
                shape.fill(Palette.surfaceRaised)
                    .overlay { shape.strokeBorder(waits ? Palette.statusChipAttentionStroke : Palette.border, lineWidth: Hairline.thickness) }
                    .allowsHitTesting(!clickThrough)
            }
    }
}
