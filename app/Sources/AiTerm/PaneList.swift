import Foundation

/// A list the pane window shows: the Archive, or a section's signals. It is selected as a row is, but has no row in the
/// sidebar: View › Show Archive and the headings' signals icons bring it back.
enum PaneList: Hashable {
    case archive, signals(SidebarSection)

    /// Its place among the rows' ids and the pane window's forms.
    var id: UUID {
        switch self {
        case .archive: Self.archiveID
        case .signals(.operator): Self.operatorSignalsID
        case .signals(.projects): Self.projectSignalsID
        }
    }

    private static let archiveID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E01")!
    private static let operatorSignalsID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E02")!
    private static let projectSignalsID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E03")!
}
