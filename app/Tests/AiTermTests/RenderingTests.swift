import AppKit
@testable import AiTermTestSupport
import AiTermUI
import SwiftUI
import Testing
@testable import AiTermCore
@testable import AiTerm

/// The app draws its text at the weight the design is drawn at: macOS thickens light text on a dark ground, and
/// `Appearance` turns that off for the app. The setting is read once in a process, so the app is started to see it,
/// drawing one snapshot and nothing else.
@Suite(.blocking) struct RenderingTests {
    /// The app as this build made it, beside the test bundle.
    private static let app = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("AiTerm")
    private final class Marker {}

    /// How much light ink the sidebar's snapshot holds, drawn with `arguments`.
    private func ink(_ arguments: [String]) throws -> Double {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let process = Process()
        process.executableURL = Self.app
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["AITERM_SNAPSHOT_DIR": directory.path, "AITERM_SNAPSHOT_ONLY": "sidebar.png", "AITERM_SNAPSHOT_HOSTED": "1"]) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let data = try Data(contentsOf: directory.appendingPathComponent("sidebar.png"))
        let bitmap = try #require(NSBitmapImageRep(data: data))
        var sum = 0.0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in 0..<bitmap.pixelsWide {
                guard let colour = bitmap.colorAt(x: x, y: y) else { continue }
                sum += max(0, Double(colour.greenComponent) - 0.12)
            }
        }
        return sum
    }

    /// The person's own setting outranks the app's, so asking for macOS's thickest text shows what the app turned off.
    @Test(.disabled(if: CFPreferencesCopyAppValue("AppleFontSmoothing" as CFString, kCFPreferencesAnyApplication) != nil,
                    "the thickness is set for the whole Mac, which the app leaves alone"))
    func textIsNotThickened() throws {
        let app = try ink([]), thick = try ink(["-AppleFontSmoothing", "3"])
        #expect(app < thick * 0.92, "the app's ink \(app) against macOS's thickened \(thick)")
    }
}

/// The monospaced face is set a little tighter than its own advance, at every size of the sidebar.
@MainActor struct MonoTrackingTests {
    @Test(arguments: InterfaceScale.all) func aBranchIsSetTighter(scale: InterfaceScale) {
        let text = "refactor/session-tracker"
        let own = (text as NSString).size(withAttributes: [.font: Typography.mono.scaled(by: scale).nsFont]).width
        let natural = NSFont.monospacedSystemFont(ofSize: Typography.mono.size * scale.factor, weight: .regular).maximumAdvancement.width * CGFloat(text.count)
        let drawn = testHost(Text(text).font(Typography.mono).fixedSize().interfaceScale(scale)).fittingSize.width
        let expected = natural + CGFloat(text.count) * Typography.mono.tracking * scale.factor
        #expect(Typography.mono.tracking < 0)
        #expect(abs(drawn - expected) <= 1, "drawn \(drawn), expected \(expected)")
        #expect(abs(own - expected) <= 1, "an AppKit view's font sets it as tight: \(own)")
    }
}
