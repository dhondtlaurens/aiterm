import AppKit
import SwiftUI
import AiTermUI

/// A form in a window of its own, beside the sidebar and the pane instead of over them: Settings and Backpack Mode. The
/// window is as large as the form asks to be and keeps its top edge as the form grows or shrinks.
///
/// Its close button, ⌘W and the form's own Cancel are one thing: `cancel` runs and the window goes. Save and Done close
/// it without (`FormClose.done`). The keyboard goes back to the window that had it when this one opened.
@MainActor
final class FormWindow: NSObject, NSWindowDelegate {
    private let title: String
    private let makeWindow: @MainActor () -> NSWindow
    private let closed: @MainActor () -> Void
    private(set) var window: NSWindow?
    private var cancel: @MainActor () -> Void = {}
    private weak var keyBefore: NSWindow?

    /// `closed` hears of every close, whichever way it came.
    init(title: String, makeWindow: @escaping @MainActor () -> NSWindow = FormWindow.standardWindow, closed: @escaping @MainActor () -> Void) {
        self.title = title; self.makeWindow = makeWindow; self.closed = closed
    }

    /// Titled, for its name in Mission Control, with the title hidden, since the form says it; only a close button, since
    /// the form decides the size.
    static func standardWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(Palette.surface)
        return window
    }

    var isOpen: Bool { window != nil }
    /// Whether it has the keyboard: what ⌘W acts on.
    var isKey: Bool { window?.isKeyWindow == true }

    func open(_ form: some View, cancel: @escaping @MainActor () -> Void) {
        guard window == nil else { return bringForward() }
        let window = makeWindow()
        self.window = window; self.cancel = cancel
        keyBefore = NSApp.keyWindow
        let end: @MainActor () -> Void = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: form
            // A form keeps the standard scale, as a sheet does: its switches and checkboxes are AppKit's own.
            .interfaceScale(.standard).surface(.sheet)
            .environment(\.formClose, FormClose(cancel: end, done: { [weak self] in self?.close(cancelling: false) }, leave: end))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                // A turn later: the window is not resized from inside its own layout.
                Task { self?.fit(size) }
            }
            .ignoresSafeArea())
        // The window's size is set here, from the form's; the host does not also constrain it.
        host.sizingOptions = [.intrinsicContentSize]
        window.title = title
        window.contentView = host
        window.delegate = self
        window.setFrame(window.frameRect(forContentRect: CGRect(origin: .zero, size: host.fittingSize)), display: false)
        window.center()
        bringForward()
    }

    func bringForward() { window?.makeKeyAndOrderFront(nil) }

    func close(cancelling: Bool = true) {
        guard let window else { return }
        let wasKey = window.isKeyWindow, cancel = self.cancel
        self.window = nil; self.cancel = {}
        window.delegate = nil
        if cancelling { cancel() }
        window.orderOut(nil)
        if wasKey, let keyBefore, keyBefore.isVisible { keyBefore.makeKey() }
        closed()
        // The key or click that asked is still being handled in the view that goes.
        Task { window.contentView = nil }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }

    private func fit(_ size: CGSize) {
        guard let window, size.width > 0, size.height > 0 else { return }
        let wanted = window.frameRect(forContentRect: CGRect(origin: .zero, size: size)).size, frame = window.frame
        guard wanted != frame.size else { return }
        window.setFrame(CGRect(x: frame.minX, y: frame.maxY - wanted.height, width: wanted.width, height: wanted.height), display: true)
    }
}
