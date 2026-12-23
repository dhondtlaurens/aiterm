import AiTermTestSupport
import AppKit
import SwiftUI
import Testing
@testable import AiTermUI

/// The card content stands on, and what stands there when there is nothing.
@MainActor struct RaisedCardTests {
    private func bitmap(_ view: some View) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    }

    private func channels(_ colour: NSColor?) throws -> [Double] {
        let c = try #require(colour?.usingColorSpace(.sRGB))
        return [c.redComponent, c.greenComponent, c.blueComponent].map(Double.init)
    }

    /// Its ground, its edge just inside it, and its cut corner; only one that waits on you is edged in amber.
    @Test(arguments: [false, true]) func itIsRaisedAndEdged(waits: Bool) throws {
        let drawn = try bitmap(Color.clear.frame(width: 80, height: 60).raisedCard(waits: waits).background(Palette.surface))
        // Drawn the same way, so both went through the renderer's colours.
        func flat(_ colour: Color) throws -> [Double] { try channels(bitmap(colour.frame(width: 4, height: 4)).colorAt(x: 4, y: 4)) }
        let ground = try flat(Palette.surfaceRaised), middle = try channels(drawn.colorAt(x: 80, y: 60))
        let edge = try channels(drawn.colorAt(x: 80, y: 0)), corner = try channels(drawn.colorAt(x: 0, y: 0))
        let around = try flat(Palette.surface)
        #expect(zip(ground, middle).allSatisfy { abs($0 - $1) < 0.02 })
        #expect(zip(around, corner).allSatisfy { abs($0 - $1) < 0.02 }, "the corner is cut")
        #expect(zip(ground, edge).contains { abs($0 - $1) > 0.02 }, "the edge is drawn")
        #expect((edge[0] - edge[2] > 0.1) == waits, "amber only when it waits: \(edge)")
        #expect(try channels(drawn.colorAt(x: 80, y: 1 + 2)) == middle, "and one hairline wide")
    }

    @Test(arguments: InterfaceScale.all) func anEmptyStateSaysItsTitleOverItsLine(scale: InterfaceScale) {
        func height(_ view: some View, width: CGFloat = 300) -> CGFloat {
            NSHostingController(rootView: view.frame(width: width).interfaceScale(scale)).sizeThatFits(in: CGSize(width: width, height: 1000)).height
        }
        let line = height(EmptyState("Nothing runs in the background.")), both = height(EmptyState(title: "No signals yet", "Nothing runs in the background."))
        #expect(both > line + scale(Space.tight) + scale(10))
        #expect(height(EmptyState("Nothing runs in the background."), width: 90) > line, "it wraps")
    }
}
