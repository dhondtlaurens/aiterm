import AppKit
import SwiftUI
import AiTermUI
import Testing
@testable import AiTermTestSupport
import AiTermCore
@testable import AiTerm

/// Settings › Interface › Sidebar badges: every description reads whole on one line in the column Settings gives it.
@MainActor
struct BadgeHelpLayoutTests {
    /// Hosted through `SettingsView` at the sheet's size, so `SheetLayout`'s margins apply. The column is the width the
    /// grid really gives each description; a legacy scroller ("Show scroll bars: Always", or a mouse attached) takes
    /// its width from the cards, so on an overlay machine that width is taken here, and each description is checked
    /// against the narrower of the two.
    @Test func everyBadgeDescriptionFitsOneLineWhole() {
        let widths = BadgeHelpWidths()
        let settings = SettingsView(jiraConfig: nil, gitLabConfig: nil, harnessModel: HarnessSettingsModel.preview(),
                                    itermConnection: { .connected(version: "3.7.2") },
                                    checkIterm: { ItermEnvironment(installed: true, pythonAPIEnabled: true) },
                                    preferences: InterfacePreferences.scratch(), setMatchItermBackground: { _ in },
                                    setInterfaceSize: { _ in }, initialTab: .interface)
            .environment(\.badgeHelpWidths, widths)
        let host = testHost(settings, size: CGSize(width: Sheet.settingsWidth, height: Sheet.windowHeight),
                            appearance: NSAppearance(named: .darkAqua))
        let rows = InterfaceSettingsPane.badgeDescriptions
        settle(host) { rows.allSatisfy { widths.columns[$0.title] ?? 0 > 0 } }

        let legacy = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let scroller = NSScroller.preferredScrollerStyle == .legacy ? 0 : legacy
        #expect(rows.count == 5)
        for row in rows {
            let column = (widths.columns[row.title] ?? 0) - scroller
            let line = testHost(Text(row.help).font(Typography.caption).fixedSize()).fittingSize.width
            #expect(line <= column, "“\(row.title)”: \(line) pt of copy in a \(column) pt column")
        }
    }
}
