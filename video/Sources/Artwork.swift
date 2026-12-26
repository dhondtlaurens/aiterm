import AppKit
import SwiftUI
import AiTermUI
import AiTermCore
@testable import AiTerm

/// Camera originals, measured in the app's points. The clock, model catalogue,
/// projects and terminals in this shoot are fixtures. No screen recording.
@MainActor
enum Artwork {
    // SwiftUI can rasterize a prompt's placeholder or a menu label at the
    // display scale of the host window. Give that window the camera's scale.
    private final class CaptureWindow: NSWindow {
        var density: CGFloat = 1
        override var backingScaleFactor: CGFloat { density }
    }

    static func render(_ view: some View, scale: CGFloat = 4) -> CGImage {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).environment(\.displayScale, scale)
            .environment(\.motionStill, .snapshot).environment(\.snapshotRendering, true)
            .environment(\.footerClock, Snapshots.clock))
        renderer.scale = scale
        return renderer.cgImage!
    }

    /// Lists, AppKit text fields and the prompt editor need a window to lay out.
    /// Draw into a larger bitmap for camera close-ups, at any display resolution.
    static func pane(_ view: some View, scale: CGFloat = 4, ready: () -> Bool = { true }) -> CGImage {
        let host = NSHostingView(rootView: view.environment(\.appearsActive, true)
            .environment(\.colorScheme, .dark).environment(\.displayScale, scale)
            .environment(\.motionStill, .snapshot).environment(\.footerClock, Snapshots.clock))
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let window = CaptureWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.density = scale
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // New Task reads the fixture catalogue and branches off the main
        // thread. Advance the view until those results have reached the form.
        let deadline = Date(timeIntervalSinceNow: 5)
        while !ready() {
            precondition(Date() < deadline, "The fixture failed to load")
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            host.layoutSubtreeIfNeeded()
        }

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.cgImage!
    }
}

extension CGImage {
    func writePNG(_ url: URL) throws {
        try NSBitmapImageRep(cgImage: self).representation(using: .png, properties: [:])!.write(to: url)
    }
}
