import AppKit
import Testing

/// The icon file as it ships: a missing size would only show as a soft icon, on some screens.
@Suite struct AppIconTests {
    @Test func theAppIconHasAPictureForEverySizeAndScreen() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/AiTerm/Resources/AiTerm.icns").standardizedFileURL
        let icon = try #require(NSImage(contentsOf: file))
        let sizes = Set(icon.representations.map { "\(Int($0.size.width)) at \($0.pixelsWide)" })
        #expect(sizes == ["16 at 16", "16 at 32", "32 at 32", "32 at 64", "128 at 128", "128 at 256",
                          "256 at 256", "256 at 512", "512 at 512", "512 at 1024"])
    }
}
