import AppKit
import SwiftUI
import AiTermUI
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The real sidebar, clicked where a person clicks: the Codex row's reset count opens its card.
@MainActor
struct UsageResetsClickTests {
    @Test(arguments: [true, false], [false, true])
    func clickingTheCountOpensTheCard(sidebarKey: Bool, codexReports: Bool) throws {
        let controller = AppController(preferences: .scratch())
        let now = Int(Date().timeIntervalSince1970)
        // As on the owner's Mac: Codex reports its weekly window, so the row draws readings, not a note.
        if codexReports {
            controller.live.usage[.codex] = Usage(fiveHour: nil, sevenDay: UsageWindow(usedPercent: 1, resetsAt: now + 6 * 86_400),
                                                  spend: nil, updatedAt: now)
        }
        controller.resets.seedSnapshot(UsageResets(available: 3, items: [
            UsageReset(id: "a", title: "Full reset", expiresAt: now + 3600)], detailsKnown: true, readAt: now), for: .codex)
        // The app's own window: its style mask lays the sidebar out under a transparent titlebar (`AiTermApp`).
        let host = NSHostingView(rootView: SidebarView(controller: controller))
        let window = testWindow(contentRect: NSRect(x: 100, y: 100, width: 360, height: 500),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        window.contentView = host
        if sidebarKey { window.makeKeyAndOrderFront(nil) } else { window.orderFront(nil) }
        controller.tiling.sidebarWindow = window  // as the app does at launch
        // As when the person is typing in iTerm2: another window has the keyboard.
        let other = testWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled])
        if !sidebarKey { other.makeKeyAndOrderFront(nil) }
        defer { window.orderOut(nil); other.orderOut(nil) }
        settle(host)
        // The Codex row is the footer's second to last, above Antigravity's: its centre `Space.base` + a row and a half
        // above the window's foot, its ink
        // `Space.inset` + `Space.base` in from either side; its third column after the mark, `Space.inset`, and two
        // columns and their gaps.
        let edge = Space.inset + Space.base
        let row = NSRect(x: edge, y: Space.base + Size.menuRow, width: host.bounds.width - 2 * edge, height: Size.menuRow)
        let column = (row.width - Size.vendorMark - Space.inset - 2 * Space.gap) / 3
        let point = NSPoint(x: row.minX + Size.vendorMark + Space.inset + 2 * (column + Space.gap) + 12, y: row.midY)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 41,
                                                             clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let card = window.childWindows?.first { $0 is UsageResetsPanel }
        // Above the row it was opened from.
        if let card { #expect(card.frame.minY >= window.convertToScreen(row).maxY) }
        #expect(card != nil, "no card after one click at \(point), sidebar key before: \(sidebarKey), Codex reports: \(codexReports), key now: \(window.isKeyWindow)")
        card?.orderOut(nil)
    }
}
