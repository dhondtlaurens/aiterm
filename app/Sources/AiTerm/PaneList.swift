import Foundation

/// What the pane window shows that is no draft: the Archive, a section's signals, Settings, Backpack Mode. There is one of each. It is
/// selected as a row is, but has no row in the sidebar: a menu item, or a heading's signals icon, brings it back.
/// Settings alone has a row while something in it is not saved, under this same id.
enum PaneList: Hashable {
    case archive, signals(SidebarSection), settings, backpack

    /// Its place among the rows' ids and the pane window's forms.
    var id: UUID {
        switch self {
        case .archive: Self.archiveID
        case .signals(.operator): Self.operatorSignalsID
        case .signals(.projects): Self.projectSignalsID
        case .settings: Self.settingsID
        case .backpack: Self.backpackID
        }
    }

    private static let archiveID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E01")!
    private static let operatorSignalsID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E02")!
    private static let projectSignalsID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E03")!
    private static let settingsID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E04")!
    private static let backpackID = UUID(uuidString: "0B6E9C52-3E0F-4B7B-9A55-6D1C3A7F2E05")!
}
