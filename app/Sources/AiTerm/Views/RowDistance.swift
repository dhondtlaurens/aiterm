import SwiftUI
import AiTermUI

/// How far a sidebar row stands from the one before it. What belongs together stands `Space.tight` apart, a heading and
/// its tasks, one task and the next; space alone says where a group and where a section begins.
///
/// It is the row's own room, above what it draws, so the Operator's status line can cross it. The projection knows the
/// row before each (`SidebarProjection.distance(of:)`); a row view does not.
enum RowDistance: Equatable {
    /// In a group with the row before it.
    case within
    /// A project after another's rows, or a divider: a new group.
    case group
    /// A section's heading after rows.
    case section
    /// A section's heading right after another's, with nothing open between them.
    case headings

    var points: CGFloat {
        switch self {
        case .within: Space.tight
        case .group: Space.section
        case .section: Space.part
        case .headings: Space.block
        }
    }

    /// Half the least distance, which every row leaves under itself.
    static func below(_ scale: InterfaceScale) -> CGFloat { scale(Space.tight) / 2 }
    /// The rest of the distance, which the row takes above itself.
    func above(_ scale: InterfaceScale) -> CGFloat { scale(points) - Self.below(scale) }
}

private struct RowDistanceKey: EnvironmentKey { static let defaultValue = RowDistance.within }

extension EnvironmentValues {
    /// The distance the row was given, which its status line crosses.
    var rowDistance: RowDistance {
        get { self[RowDistanceKey.self] }
        set { self[RowDistanceKey.self] = newValue }
    }
}

extension View {
    /// Stands this row of the sidebar's list `distance` from the one before it, in place of the list's own gap.
    func standing(_ distance: RowDistance) -> some View { modifier(StandingRow(distance: distance)) }
}

private struct StandingRow: ViewModifier {
    let distance: RowDistance
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        let half = SidebarRowLayout.listGap / 2
        content
            .environment(\.rowDistance, distance)
            .padding(.top, distance.above(scale) - half)
            .padding(.bottom, RowDistance.below(scale) - half)
    }
}
