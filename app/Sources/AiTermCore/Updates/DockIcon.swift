import Foundation

/// The Dock keeps its own copy of a pinned app's icon and never looks at a new version's: not for a
/// new icon file, date, name or registration (measured on macOS 27.2). Only clearing its copies and
/// starting it again shows the new one, so an update that changes the icon does that, once.
public enum DockIcon {
    /// Updates to 3.22.2 and 3.22.3 changed the icon without this, so the first update from an older
    /// version than this one refreshes the Dock even when the two icons are the same.
    static let firstRefreshing = ReleaseVersion(major: 3, minor: 22, patch: 4)

    /// Whether the Dock still shows the icon of `previous`, the app the last update moved aside.
    /// `pinned` is the Dock's own list of the apps kept in it.
    public static func isStale(previous: URL, installed: URL, pinned: [[String: Any]]) -> Bool {
        guard let old = Bundle.info(of: previous), let new = Bundle.info(of: installed),
              let identifier = new["CFBundleIdentifier"] as? String,
              pinned.contains(where: { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String == identifier })
        else { return false }
        if let version = (old["CFBundleShortVersionString"] as? String).flatMap(ReleaseVersion.init), version < firstRefreshing { return true }
        guard let before = icon(of: previous, old), let now = icon(of: installed, new) else { return false }
        return before != now
    }

    /// The apps kept in the Dock, as its preferences list them.
    public static var pinned: [[String: Any]] {
        CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] ?? []
    }

    /// Clears the Dock's copies in `caches` and ends the Dock, which macOS starts again at once.
    /// Every app's copy goes: they share one file, which the Dock rebuilds.
    public static func refresh(caches: URL? = userCaches, restart: () throws -> Void = restartDock) throws {
        guard let caches else { return }
        let copies = caches.appendingPathComponent("com.apple.dock.iconcache")
        guard FileManager.default.fileExists(atPath: copies.path) else { return }
        try FileManager.default.removeItem(at: copies)
        try restart()
    }

    /// The person's own cache folder under `/var/folders`, where the Dock keeps them.
    public static var userCaches: URL? {
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, &path, path.count)
        guard length > 1, length <= path.count else { return nil }
        return URL(fileURLWithPath: String(decoding: path.prefix(length - 1).map(UInt8.init(bitPattern:)), as: UTF8.self))
    }

    public static func restartDock() throws {
        _ = try ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/killall"), ["Dock"], timeout: 5)
    }

    private static func icon(of app: URL, _ info: [String: Any]) -> Data? {
        guard let name = info["CFBundleIconFile"] as? String else { return nil }
        return try? Data(contentsOf: app.appendingPathComponent("Contents/Resources").appendingPathComponent(name))
    }
}

private extension Bundle {
    /// Read from the file: `Bundle` keeps what it read of a path, and an update changes what is there.
    static func info(of app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
