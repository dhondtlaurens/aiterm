import AppKit
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The reset card's keyboard: it opens key, so Tab reaches its button, and Escape, a second click or a click
/// elsewhere closes it and hands the keyboard back to the window that had it. Windows here are the test hook's:
/// laid out and keyable, never seen.
@MainActor
struct UsageResetsCardPresenterTests {
    private func sidebar() -> (window: NSWindow, anchor: NSView) {
        let window = testWindow(contentRect: NSRect(x: 200, y: 200, width: 420, height: 300), styleMask: [.titled])
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        let anchor = NSView(frame: NSRect(x: 18, y: 20, width: 384, height: 24))
        content.addSubview(anchor)
        window.contentView = content
        window.makeKeyAndOrderFront(nil)
        return (window, anchor)
    }

    @Test func theCardOpensKeyAndEscapeGivesTheKeyboardBack() throws {
        let (window, anchor) = sidebar()
        defer { window.orderOut(nil) }
        let controller = AppController(preferences: .scratch())
        let presenter = UsageResetsCardPresenter()
        let wasKey = NSApp.keyWindow
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller)
        let panel = try #require(presenter.panel)
        #expect(panel.isKeyWindow)
        #expect(panel.parent === window)
        // Above the row, on its leading edge, at its full height — still so once SwiftUI has laid it out: in 3.2.0
        // the hosting controller grew it downward, over the row and off the screen.
        let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        #expect(abs(panel.frame.minY - (row.maxY + Space.tight)) < 0.5)
        #expect(abs(panel.frame.minX - row.minX) < 0.5)
        #expect(panel.frame.height > 60)

        panel.cancelOperation(nil)
        #expect(presenter.panel == nil)
        #expect(!panel.isVisible)
        #expect(NSApp.keyWindow === wasKey)
        #expect(window.childWindows?.isEmpty ?? true)
    }

    @Test func aSecondClickOnTheSameCountClosesIt() {
        let (window, anchor) = sidebar()
        defer { window.orderOut(nil) }
        let controller = AppController(preferences: .scratch())
        let presenter = UsageResetsCardPresenter()
        let wasKey = NSApp.keyWindow
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller)
        #expect(presenter.isOpen)
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller)
        #expect(!presenter.isOpen)
        #expect(NSApp.keyWindow === wasKey)
    }

    private func mouse(_ type: NSEvent.EventType, click: Int, at point: NSPoint = NSPoint(x: 40, y: 30),
                       in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: click, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
    }
    private func press(at point: NSPoint, in window: NSWindow, click: Int = 7) throws -> NSEvent {
        try mouse(.leftMouseDown, click: click, at: point, in: window)
    }

    /// AiTerm losing the front — a click in iTerm2, which its event monitor never sees — closes the card.
    @Test func goingToAnotherAppClosesIt() {
        let (window, anchor) = sidebar()
        defer { window.orderOut(nil) }
        let presenter = UsageResetsCardPresenter()
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: AppController(preferences: .scratch()))
        #expect(presenter.isOpen)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        #expect(!presenter.isOpen)
    }

    /// The open card's row measured again where it was leaves the card; moved or resized — the sidebar dragged, or
    /// ⌘+ with the window held at the screen's edge — closes it. Another vendor's row does nothing.
    @Test func itsRowMovingClosesIt() {
        let (window, anchor) = sidebar()
        defer { window.orderOut(nil) }
        let presenter = UsageResetsCardPresenter()
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: AppController(preferences: .scratch()))
        presenter.rowChanged(.codex, to: anchor.frame)
        presenter.rowChanged(.claude, to: anchor.frame.insetBy(dx: 0, dy: -4))
        #expect(presenter.isOpen)
        presenter.rowChanged(.codex, to: CGRect(x: anchor.frame.minX, y: anchor.frame.minY + 2, width: anchor.frame.width, height: 31))
        #expect(!presenter.isOpen)
    }

    /// A press on the open card's row closes it, and the count's action on that click's release does not open it
    /// again; the next click does.
    @Test func aPressOnTheRowClosesItAndItsReleaseDoesNotReopen() throws {
        let (window, anchor) = sidebar()
        defer { window.orderOut(nil) }
        let controller = AppController(preferences: .scratch())
        let presenter = UsageResetsCardPresenter()
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller, event: nil)
        presenter.closeUnlessInside(try press(at: NSPoint(x: 40, y: 30), in: window, click: 7))
        #expect(!presenter.isOpen)
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller, event: try mouse(.leftMouseUp, click: 7, in: window))
        #expect(!presenter.isOpen)
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller, event: try mouse(.leftMouseUp, click: 8, in: window))
        #expect(presenter.isOpen)
        presenter.close()
    }

    /// A press on a reading beside the count closes the card; a click on the count straight after — another click —
    /// opens it, however soon.
    @Test func aCountClickAfterClosingFromAReadingOpensIt() throws {
        let (window, anchor) = sidebar()
        defer { window.orderOut(nil) }
        let controller = AppController(preferences: .scratch())
        let presenter = UsageResetsCardPresenter()
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller, event: nil)
        presenter.closeUnlessInside(try press(at: NSPoint(x: 40, y: 30), in: window, click: 7))
        #expect(!presenter.isOpen)
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller, event: try mouse(.leftMouseUp, click: 9, in: window))
        #expect(presenter.isOpen)
        presenter.close()
    }

    /// A press anywhere else in the sidebar's window closes it, and nothing holds back the next open.
    @Test func aPressElsewhereClosesIt() throws {
        let (window, anchor) = sidebar()
        defer { window.orderOut(nil) }
        let controller = AppController(preferences: .scratch())
        let presenter = UsageResetsCardPresenter()
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller)
        presenter.closeUnlessInside(try press(at: NSPoint(x: 40, y: 200), in: window))
        #expect(!presenter.isOpen)
        presenter.toggle(.codex, row: anchor.frame, in: window, controller: controller)
        #expect(presenter.isOpen)
        presenter.close()
    }
}
