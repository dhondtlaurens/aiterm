import AppKit
import SwiftUI
import Testing
@testable import AiTermUI

/// A form's cards: how far apart their rows stand, what a group changes, and a field under its own heading.
@MainActor struct FormCardTests {
    private func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view.environment(\.formLabels, .beside).frame(width: 400)).fittingSize.height
    }
    private var row: some View { Color.clear.frame(height: 10) }

    /// Space parts them, no line: a block in a form of single rows, less in a group that says one thing.
    @Test func rowsStandApartOnOneCard() {
        let edge = Space.block + Hairline.thickness
        #expect(height(FormCard { row; row }) == 20 + Space.block + 2 * edge)
        #expect(height(FormCard(grouped: true) { row; row }) == 20 + Space.gap + edge + Space.block)
        #expect(height(FormCards { row; row }) == 20 + Space.block)
    }

    @Test func aGroupTellsItsRows() {
        final class Found { var grouped: [Bool] = [] }
        struct Probe: View {
            let found: Found
            @Environment(\.formGrouped) private var grouped
            var body: some View { let _ = found.grouped.append(grouped); Color.clear.frame(height: 10) }
        }
        let plain = Found(), group = Found()
        _ = height(FormCard { Probe(found: plain) }); _ = height(FormCard(grouped: true) { Probe(found: group) })
        #expect(!plain.grouped.isEmpty && plain.grouped.allSatisfy { !$0 } && !group.grouped.isEmpty && group.grouped.allSatisfy { $0 })
    }

    /// The field takes the card's whole width under its label, its button at the end of the label's line.
    @Test func aHeadedFieldStandsUnderItsLabelAndButton() throws {
        final class Frames { var field = CGRect.zero, button = CGRect.zero }
        let frames = Frames()
        let view = HeadedField("Describe it") {
            Color.clear.frame(width: 60, height: Size.menuRow).onGeometryChange(for: CGRect.self) { $0.frame(in: .named("form")) } action: { frames.button = $0 }
        } content: {
            Color.clear.frame(height: 52).onGeometryChange(for: CGRect.self) { $0.frame(in: .named("form")) } action: { frames.field = $0 }
            Color.clear.frame(height: 16)
        }
        .frame(width: 400, height: 200, alignment: .top).coordinateSpace(.named("form"))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.05)
        #expect(frames.button.maxX == 400)
        #expect(frames.field.width == 400 && frames.field.minY == frames.button.maxY + Space.tight)
        #expect(height(HeadedField("Describe it") { Color.clear.frame(height: 52); Color.clear.frame(height: 16) }) == Size.slot + Space.tight + 52 + Space.snug + 16)
    }
}
