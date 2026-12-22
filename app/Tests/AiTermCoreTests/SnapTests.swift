import Testing
import Foundation
@testable import AiTermCore

@Suite struct SnapTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)   // visibleFrame: menu bar already excluded

    @Test func testTaskFrameFillsRightOfSidebar() {
        let sidebar = CGRect(x: 12, y: 0, width: 300, height: 875)
        #expect(Snap.taskFrame(sidebar: sidebar, screenVisible: screen) == CGRect(x: 324, y: 0, width: 1116, height: 875))
    }

    @Test func testSidebarOnOtherScreenOrTooWideFallsBackToFullScreen() {
        #expect(Snap.taskFrame(sidebar: CGRect(x: 2000, y: 0, width: 300, height: 875), screenVisible: screen) == screen)
        #expect(Snap.taskFrame(sidebar: CGRect(x: 0, y: 0, width: 1200, height: 875), screenVisible: screen) == screen)
    }

    @Test func paneStandsWhereTheTerminalsDo() {
        let sidebar = CGRect(x: 12, y: 0, width: 300, height: 875)
        #expect(Snap.paneFrame(sidebar: sidebar, screenVisible: screen, card: 608) == Snap.taskFrame(sidebar: sidebar, screenVisible: screen))
    }

    @Test func paneNeverCoversTheSidebarWhileASideHasRoom() {
        // Too wide for 400 pt after it, with 500 pt before it: the pane takes the side before.
        let sidebar = CGRect(x: 512, y: 0, width: 700, height: 875)
        #expect(Snap.paneFrame(sidebar: sidebar, screenVisible: screen, card: 608) == CGRect(x: 0, y: 0, width: 500, height: 875))
    }

    @Test func aMaximisedSidebarIsOverlappedOnlyByTheCard() {
        let sidebar = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let pane = Snap.paneFrame(sidebar: sidebar, screenVisible: screen, card: 608)
        #expect(pane == CGRect(x: 832, y: 0, width: 608, height: 875))
        // The rest of the sidebar stays clear, and clickable.
        #expect(pane.minX - sidebar.minX == 832)
        // A screen narrower than the pane is the pane's whole width.
        let narrow = CGRect(x: 0, y: 0, width: 500, height: 875)
        #expect(Snap.paneFrame(sidebar: narrow, screenVisible: narrow, card: 608) == narrow)
    }

    @Test func testCoordinateConversion() {
        let r = CGRect(x: 324, y: 0, width: 1116, height: 875)
        #expect(Frame(r) == Frame(x: 324, y: 0, w: 1116, h: 875))
    }
}
