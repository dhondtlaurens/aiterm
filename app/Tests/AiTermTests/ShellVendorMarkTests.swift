import AiTermTestSupport
import AppKit
import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm

/// The shell mark is iTerm2's own prompt: a bright green `$` beside a darker green block cursor, on
/// the family's black disc.
@MainActor
@Suite struct ShellVendorMarkTests {
    private static let size: CGFloat = 40

    @Test func theShellMarkIsITermsPromptOnBlack() throws {
        let host = testHost(VendorMark(agent: .shell, size: Self.size), size: CGSize(width: Self.size, height: Self.size))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width

        // Where `VendorMark` places the prompt: its box, `LogoFit.iterm` of the disc, centred and offset.
        let fit = LogoFit.iterm, box = Self.size * fit.scale
        let rect = CGRect(x: (Self.size - box) / 2 + Self.size * fit.dx, y: (Self.size - box) / 2 + Self.size * fit.dy,
                          width: box, height: box)
        let layout = try #require(ShellPrompt.layout(in: rect))

        // The `$`'s spine crosses its ink's centre; the cursor is solid; above the glyphs is the disc.
        let dollar = try #require(pixel(bitmap, at: CGPoint(x: layout.dollar.boundingRect.midX, y: layout.dollar.boundingRect.midY), scale: scale))
        let cursor = try #require(pixel(bitmap, at: CGPoint(x: layout.cursor.midX, y: layout.cursor.midY), scale: scale))
        let disc = try #require(pixel(bitmap, at: CGPoint(x: Self.size / 2, y: rect.minY / 2 + Self.size * 0.05), scale: scale))

        #expect(dollar.greenComponent > 0.65 && dollar.redComponent < 0.3 && dollar.blueComponent < 0.3, "\(dollar)")
        #expect(cursor.greenComponent > 0.35 && cursor.greenComponent < 0.6 && cursor.redComponent < 0.15, "\(cursor)")
        #expect(cursor.greenComponent < dollar.greenComponent - 0.2, "the cursor is the darker green")
        #expect(disc.redComponent < 0.1 && disc.greenComponent < 0.1 && disc.blueComponent < 0.1, "\(disc)")
    }

    /// The `$` sits left of the cursor, both as tall as the box, and the pair is centred in it.
    @Test func thePromptFillsItsBoxHeightAndIsCentred() throws {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let layout = try #require(ShellPrompt.layout(in: rect))
        let ink = layout.dollar.boundingRect
        #expect(abs(ink.height - 100) < 0.5)
        #expect(abs(layout.cursor.height - 100) < 0.001)
        #expect(ink.maxX < layout.cursor.minX)
        #expect(abs((ink.minX + layout.cursor.maxX) / 2 - 50) < 0.5, "centred: \(ink.minX)…\(layout.cursor.maxX)")
    }

    private func pixel(_ bitmap: NSBitmapImageRep, at point: CGPoint, scale: CGFloat) -> NSColor? {
        let x = min(bitmap.pixelsWide - 1, max(0, Int((point.x * scale).rounded(.down))))
        let y = min(bitmap.pixelsHigh - 1, max(0, Int((point.y * scale).rounded(.down))))
        return bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
    }
}
