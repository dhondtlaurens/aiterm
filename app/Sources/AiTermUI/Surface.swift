import SwiftUI

/// The ground a component is drawn on. A component reads this from the environment instead of
/// taking a `selected` flag, so a badge inside a selected sidebar row strengthens its wash by itself.
///
/// This replaces the `onSelection: Bool` that `EditorBadge`, `JiraChip`, `BranchLabelView` and
/// `StatusMark` each took and each re-derived the same colours from.
public enum Surface: Equatable, Sendable {
    /// The sidebar's own background, and any row at rest.
    case sidebar
    /// A hovered row: the sidebar plus a white wash.
    case hover
    /// A hovered row of a list's card: the card plus `Palette.rowHover`. Its inks and washes are `hover`'s; only the
    /// ground beneath, and so `occludingBackground`, differs.
    case hoverOnCard
    /// A row washed at rest, the Operator's: the sidebar plus `Palette.operatorRow`.
    case washed
    /// That row hovered: the sidebar plus `Palette.badgeHovered`, in the wash's place.
    case washedHover
    /// A selected sidebar row: `Palette.selected` over the sidebar. Neutral, not the accent: the
    /// title lifts to white, the secondary ink stays `muted`, and every mark keeps its own colour —
    /// amber, green, the spinner, the done ring, a brand.
    case selected
    /// A selected row of a list's card, the Archive's: `Palette.controlActive`, edge to edge. Inked as `selected`.
    case selectedOnCard
    /// The accent: a primary button's label.
    /// Everything on it turns white.
    case accent
    /// A sheet or any other surface away from the sidebar. The default.
    case sheet
    /// The dark header a pane or an open sidebar row wears: `Palette.sidebarFooter`. Inked as `sheet`.
    case header
    /// A card lying on a surface (`raisedCard`). Inked as `sheet`.
    case raised
    /// A popover's ground (`menuChrome`): the signal card. Inked as `sheet`; only the ground beneath, and so
    /// `occludingBackground`, differs.
    case menu

    public var isOnAccent: Bool { self == .accent }
    /// A selected row, in the sidebar or on a list's card.
    public var isSelected: Bool { self == .selected || self == .selectedOnCard }

    public var ink: Color { isOnAccent || isSelected ? Palette.onAccent : Palette.text }
    public var secondaryInk: Color { isOnAccent ? Palette.onAccentSecondary : Palette.muted }
    /// What sits furthest back: `tertiary`, a faint badge's label (a project heading's tunnel that is off). On the
    /// accent it is the secondary ink, since nothing there recedes further.
    public var tertiaryInk: Color { isOnAccent ? Palette.onAccentSecondary : Palette.tertiary }
    public var badgeWash: Color { isOnAccent || isSelected ? Palette.badgeSelected : Palette.badge }
    public var badgeWashHovered: Color { isOnAccent || isSelected ? Palette.badgeSelectedHovered : Palette.badgeHovered }

    /// What a group of choices lies in: sunk into a card, raised from anything else.
    public var wellFill: Color { self == .raised ? Palette.field : Palette.surfaceRaised }

    /// The surface's own colour, opaque. A ring or divider painted *over* content needs this rather
    /// than a wash: `AvatarGroupView`'s ring has to occlude the avatar behind it, and a translucent
    /// colour lets the stacked marks show through.
    public var occludingBackground: Color {
        switch self {
        case .sidebar: Palette.sidebar
        case .hover: Palette.rowHoverSolid
        case .hoverOnCard: Palette.rowHoverOnCardSolid
        case .washed: Palette.operatorRowSolid
        case .washedHover: Palette.operatorRowHoveredSolid
        case .selected: Palette.selectedSolid
        case .selectedOnCard: Palette.controlActive
        case .accent: Palette.accent
        case .sheet: Palette.surface
        case .header: Palette.sidebarFooter
        case .raised: Palette.surfaceRaised
        case .menu: Palette.menu
        }
    }
}

private struct SurfaceKey: EnvironmentKey {
    static let defaultValue: Surface = .sheet
}

public extension EnvironmentValues {
    var surface: Surface {
        get { self[SurfaceKey.self] }
        set { self[SurfaceKey.self] = newValue }
    }
}

public extension View {
    /// Declares the ground everything inside is drawn on.
    func surface(_ surface: Surface) -> some View {
        environment(\.surface, surface)
    }
}
