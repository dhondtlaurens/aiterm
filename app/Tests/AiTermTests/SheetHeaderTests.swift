import AppKit
import SwiftUI
import AiTermUI
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The sheet's height: as tall as its content, up to its most.
@MainActor
@Suite(.serialized) struct SheetHeaderTests {
    // -- heights ---------------------------------------------------------------------------

    /// The height a sheet takes, as its window would size it.
    private func height(of view: some View) -> CGFloat { NSHostingView(rootView: view).fittingSize.height }

    /// A sheet of one field is as tall as that field, its title and its footer: well short of
    /// `Sheet.height`, and taller by exactly the line its help adds.
    @Test func aSingleStepSheetFollowsItsContent() {
        let plain = NameSheet(title: "Rename task", subtitle: "The branch and worktree keep their names.", fieldLabel: "Task name",
                              placeholder: "Name", confirmLabel: "Rename", initialName: "Checkout", canSubmit: true, submit: { _ in })
        let helped = NameSheet(title: "Rename task", subtitle: "The branch and worktree keep their names.", fieldLabel: "Task name",
                               placeholder: "Name", help: "Leave it empty for a plain rule.", confirmLabel: "Rename",
                               initialName: "Checkout", canSubmit: true, submit: { _ in })
        let short = height(of: plain), tall = height(of: helped)
        #expect(short < Sheet.fittingHeight(Sheet.height) / 2)
        #expect(tall > short)
        #expect(NSHostingView(rootView: plain).fittingSize.width == Sheet.width)
    }

    /// Content taller than the most stops there: the sheet is `Sheet.height` and its content scrolls.
    @Test func aSingleStepSheetNeverPassesItsMost() throws {
        let sheet = SheetLayout(title: "Tall", height: .fitting(upTo: Sheet.height)) {
            SheetSubtitle("More than fits.")
        } content: {
            Color.clear.frame(height: 2 * Sheet.height)
        } footer: {
            EmptyView()
        }
        #expect(height(of: sheet) == Sheet.fittingHeight(Sheet.height))
        let host = testHost(sheet, size: CGSize(width: Sheet.width, height: Sheet.fittingHeight(Sheet.height)))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host) { (host.firstDescendant(NSScrollView.self)?.documentView?.frame.height ?? 0) > 0 }
        let scroll = try #require(host.firstDescendant(NSScrollView.self))
        #expect((scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height, "the content scrolls")
    }
}
