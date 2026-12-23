import SwiftUI

/// The one 1 pt rule: the soft `Palette.border`, the same stroke as a card's edge. The
/// sidebar's rules (either side of a `DividerRow`'s name, the sidebar footer's scroll edge) and a
/// form's — its header's and footer's edges, under a card's heading, between a list's rows — all draw it.
///
/// A rectangle, not SwiftUI's `Divider`, so it stays horizontal inside an `HStack`, where `Divider`
/// turns vertical. The forms used to lay `Divider` under the border, which read a third brighter
/// than this; that second weight was folded into this one. A stroke, so it does not scale.
public struct Hairline: View {
    /// How thick it is at every size: a border does not scale.
    public nonisolated static let thickness: CGFloat = 1

    public init() {}

    public var body: some View {
        Rectangle().fill(Palette.border).frame(height: Self.thickness)
    }
}
