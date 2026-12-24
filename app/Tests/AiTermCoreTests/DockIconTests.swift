import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct DockIconTests {
    private let pinned: [[String: Any]] = [["tile-data": ["bundle-identifier": "test.other"]], ["tile-data": ["bundle-identifier": "test.app"]]]

    private func app(_ name: String, in dir: URL, version: String, icon: String, file: String = "App.icns") throws -> URL {
        let app = dir.appendingPathComponent(name), resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data(icon.utf8).write(to: resources.appendingPathComponent(file))
        let info = ["CFBundleIdentifier": "test.app", "CFBundleShortVersionString": version, "CFBundleIconFile": file]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    @Test(arguments: [
        ("3.22.4", "same", false), // nothing changed
        ("3.22.4", "old", true),   // a new icon
        ("3.22.3", "same", true),  // the icon changed in an update that did not refresh the Dock
    ]) func aPinnedAppsIconIsStaleAfterAnUpdateThatChangedIt(from version: String, icon: String, stale: Bool) throws {
        let dir = try ScratchFolder.make("dock-icon "); defer { try? FileManager.default.removeItem(at: dir) }
        let previous = try app("previous.app", in: dir, version: version, icon: icon)
        let installed = try app("installed.app", in: dir, version: "3.23.0", icon: "same")
        #expect(DockIcon.isStale(previous: previous, installed: installed, pinned: pinned) == stale)
        #expect(!DockIcon.isStale(previous: previous, installed: installed, pinned: [pinned[0]]), "not kept in the Dock, it is drawn anew")
    }

    /// Someone who installs by hand, or whose last update was cleared, has no replaced app to compare.
    @Test func withoutTheReplacedAppNothingIsStale() throws {
        let dir = try ScratchFolder.make("dock-icon "); defer { try? FileManager.default.removeItem(at: dir) }
        let installed = try app("installed.app", in: dir, version: "3.23.0", icon: "same")
        #expect(!DockIcon.isStale(previous: dir.appendingPathComponent("previous.app"), installed: installed, pinned: pinned))
    }

    @Test func refreshingClearsOnlyTheDocksCopiesBeforeItRestarts() throws {
        let caches = try ScratchFolder.make("dock-icon "); defer { try? FileManager.default.removeItem(at: caches) }
        let copies = caches.appendingPathComponent("com.apple.dock.iconcache"), other = caches.appendingPathComponent("other")
        try Data("icons".utf8).write(to: copies); try Data("kept".utf8).write(to: other)
        var restarts = 0
        try DockIcon.refresh(caches: caches) { restarts += 1; #expect(!FileManager.default.fileExists(atPath: copies.path)) }
        #expect(restarts == 1)
        #expect(FileManager.default.fileExists(atPath: other.path))
        // Without copies a restart would change nothing, so the Dock is left alone.
        try DockIcon.refresh(caches: caches) { restarts += 1 }
        #expect(restarts == 1)
    }

    @Test func theCacheFolderIsThePersonsOwn() throws {
        let caches = try #require(DockIcon.userCaches)
        #expect(caches.path.hasPrefix("/var/folders/") && caches.lastPathComponent == "C")
    }
}
