import AiTermTestSupport
import AppKit
import SwiftUI
import Testing
@testable import AiTermUI

/// The one scale (22 Dec 2026): controls that stand on one line are one height and one corner, whatever kind they
/// are, measured on what they draw. A segmented track once stood at the box's 10 pt corner beside a field's 7.
@MainActor
@Suite(.serialized) struct ControlScaleTests {
    private nonisolated static let radii = [Radius.chip, Radius.control, Radius.group, Radius.panel]
    private static let width: CGFloat = 120

    enum Control: String, CaseIterable {
        case input, search, select, segments, primary, secondary, small

        /// Small buttons go with a label, not beside a field.
        var height: CGFloat { self == .small ? Size.menuRow : Size.control }

        @MainActor @ViewBuilder var view: some View {
            switch self {
            case .input: Input(placeholder: "", text: .constant(""))
            case .search: SearchField(placeholder: "", text: .constant(""), focused: .constant(false), onCommand: { _ in false }).fieldChrome()
            case .select: Select(values: [0, 1], selection: .constant(0), label: { "\($0)" })
            case .segments: ControlScaleTests.segments
            case .primary: Button("Continue") {}.buttonStyle(.push(.primary))
            case .secondary: Button("Cancel") {}.buttonStyle(.push(.secondary))
            case .small: Button("Write") {}.buttonStyle(.push(.secondary)).controlSize(.small)
            }
        }
    }

    fileprivate static var segments: some View {
        SegmentedControl(values: [0, 1], selection: .constant(0)) { _, _ in Text("") }
    }

    @Test(arguments: Control.allCases) func aControlIsOneHeightAndOneCorner(_ control: Control) {
        let fitting = NSHostingView(rootView: control.view).fittingSize
        #expect(fitting.height == control.height)
        let isButton = [.primary, .secondary, .small].contains(control)
        let size = CGSize(width: isButton ? fitting.width : Self.width, height: control.height)
        #expect(drawnCorner(of: control.view, size: size, among: Self.radii) == Radius.control)
    }

    /// The selected segment is a chip inside the track, `Space.hairline` in from its edge.
    @Test func theSelectedSegmentIsAChipInItsTrack() throws {
        let field = try #require(NSColor(Palette.field).usingColorSpace(.sRGB)?.redComponent)
        let active = try #require(NSColor(Palette.controlActive).usingColorSpace(.sRGB)?.redComponent)
        let one = SegmentedControl(values: [0], selection: .constant(0)) { _, _ in Text("") }
        let corner = drawnCorner(of: one, size: CGSize(width: Self.width, height: Size.control), inset: Space.hairline,
                                 among: Self.radii) { $0.redComponent > (field + active) / 2 }
        #expect(corner == Radius.chip)
    }

    /// The measure itself: it tells every house radius from the others, so a wrong corner cannot pass.
    @Test(arguments: radii) func theMeasureTellsTheRadiiApart(_ radius: CGFloat) {
        let shape = RoundedRectangle(cornerRadius: radius).fill(Palette.button)
        #expect(drawnCorner(of: shape, size: CGSize(width: Self.width, height: Size.control), among: Self.radii) == radius)
    }
}
