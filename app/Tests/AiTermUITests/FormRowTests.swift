@testable import AiTermTestSupport
import AppKit
import SwiftUI
import Testing
@testable import AiTermUI

/// The one labelled row: where its parts stand beside each other and in a narrow column, and the size its explanations
/// are read at.
@MainActor @Suite(.serialized) struct FormRowTests {
    @MainActor private final class Found { var frames: [String: CGRect] = [:], style: TypeStyle? }

    /// Says where it stands in the row, and which face an explanation there takes.
    private struct Probe: View {
        let name: String, found: Found
        @Environment(\.helpStyle) private var style

        var body: some View {
            GeometryReader { room in
                Color.clear.onAppear { found.frames[name] = room.frame(in: .named("row")); if name == "control" { found.style = style } }
            }
        }
    }

    private func laidOut(_ labels: FormLabels, button: Bool = false, width: CGFloat = 700) -> (found: Found, height: CGFloat) {
        let found = Found()
        let control = Probe(name: "control", found: found).frame(height: Size.control)
        let accessory = Probe(name: "button", found: found).frame(width: 80, height: Size.menuRow)
        let row = Group {
            if button { FormRow("Name", accessory: { accessory }, content: { control }) } else { FormRow("Name") { control } }
        }
        .environment(\.formLabels, labels).frame(width: width).coordinateSpace(.named("row"))
        let host = testHost(row)
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host) { found.frames["control"] != nil && (!button || found.frames["button"] != nil) }
        return (found, host.fittingSize.height)
    }

    /// The label takes one control's height, so it stands on its control's own line and makes the row no taller.
    @Test func besideItsControlTheRowIsAsTallAsTheControl() {
        let row = laidOut(.beside)
        #expect(row.height == Size.control)
        #expect(row.found.frames["control"] == CGRect(x: Pane.label + Space.margin, y: 0, width: 700 - Pane.label - Space.margin, height: Size.control))
    }

    @Test func itsButtonStandsUnderTheLabelInTheLabelsColumn() {
        let row = laidOut(.beside, button: true)
        #expect(row.found.frames["button"] == CGRect(x: 0, y: Size.control + Space.tight, width: 80, height: Size.menuRow))
        #expect(row.found.frames["control"]?.minY == 0)
    }

    @Test func inANarrowColumnTheLabelAndItsButtonGoAboveTheWholeWidth() throws {
        let row = laidOut(.above, button: true, width: 400)
        let control = try #require(row.found.frames["control"]), button = try #require(row.found.frames["button"])
        #expect(control.minX == 0 && control.width == 400 && control.minY == Size.menuRow + Space.snug)
        #expect(button.maxX == 400 && button.maxY <= control.minY)
    }

    @Test func labelsFollowTheColumnsWidth() {
        #expect(FormLabels(columnWidth: Pane.labelsBeside) == .beside && FormLabels(columnWidth: Pane.labelsBeside - 1) == .above)
    }

    /// 12 pt in a form, 11 elsewhere.
    @Test func explanationsAreReadAtAFormsOwnSize() {
        #expect(laidOut(.beside).found.style == Typography.caption)
        #expect(EnvironmentValues().helpStyle == Typography.help)
    }

    /// Rows are a hairline apart with a block's room on both sides of it, and the first adds nothing above it.
    @Test func aHairlineStandsBetweenRows() {
        let rows = FormRows { Color.clear.frame(height: 10); Color.clear.frame(height: 10) }.environment(\.formLabels, .beside).frame(width: 200)
        #expect(NSHostingView(rootView: rows).fittingSize.height == 20 + 2 * Space.block + Hairline.thickness)
    }
}
