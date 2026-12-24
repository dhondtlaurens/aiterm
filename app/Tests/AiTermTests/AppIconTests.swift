import AppKit
import Testing

/// The icon file as it ships: a missing size would only show as a soft icon, on some screens.
@Suite struct AppIconTests {
    /// No 16 or 32 px picture: macOS 27 sets those in a grey frame, and scales a larger one down without.
    @Test func theAppIconHasEverySizeMacOSDrawsWithoutAFrame() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/AiTerm/Resources/AiTerm.icns").standardizedFileURL
        let icon = try #require(NSImage(contentsOf: file))
        let sizes = Set(icon.representations.map { "\(Int($0.size.width)) at \($0.pixelsWide)" })
        #expect(sizes == ["32 at 64", "128 at 128", "128 at 256", "256 at 256", "256 at 512", "512 at 512", "512 at 1024"])
    }
}
