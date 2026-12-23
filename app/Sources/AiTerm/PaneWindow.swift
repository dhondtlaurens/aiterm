import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

/// The one window the drafts, the lists and Settings stand in, where a task's terminal would stand beside the sidebar (`SidebarTiling.paneFrame`).
/// Made on first use and never released: choosing another row orders it out, and the next draft chosen brings it back.
/// A list stands in it as a draft does.
///
/// Each draft has a hosting view of its own, kept while the draft lives and swapped in as the selection moves, so a form
/// keeps its SwiftUI state — its step, its open lists, its scroll — while another is shown. The control that had the
/// keyboard is noted as a draft is swapped out or the window ordered out, and given the keyboard again when the draft
/// comes back with it: neither the prompt editor nor a search field takes it back on its own. A single-line field
/// edits through the window's shared field editor, so the field it edits for is what is noted, not the editor.
///
/// It has no close button: the drafts' rows are how a form is left, ⎋ hands the keyboard back to the sidebar, and
/// File › Discard Draft (⌘W) discards the form in front, or closes the list. Settings is a list while it says what is
/// saved, and is left as a draft is while it does not.
@MainActor
final class PaneWindow: PanePresenting {
    private let controller: AppController
    private let makeWindow: @MainActor () -> NSWindow
    /// Made on first show.
    private(set) var window: NSWindow?
    private var hosts: [UUID: NSView] = [:]
    private var focused: [UUID: WeakResponder] = [:]
    /// Whether the pane window had the keyboard when a sheet put it away; `nil` while no sheet did.
    private var keyBeforeSheet: Bool?
    /// The app's window with the keyboard; a test, never the active app, sets its own.
    var keyWindow: @MainActor () -> NSWindow? = { NSApp.keyWindow }
    /// The draft or list the window holds, shown or not.
    private(set) var front: UUID?

    init(controller: AppController, makeWindow: @escaping @MainActor () -> NSWindow = PaneWindow.standardWindow) {
        self.controller = controller
        self.makeWindow = makeWindow
        controller.panes.onClosed { [weak self] in self?.closed($0) }
        controller.tiling.paneMoved = { [weak self] in self?.retile() }
    }

    /// Titled, for its name in the Window list and Mission Control, with its title and buttons hidden as the sidebar's
    /// are; not movable or resizable, since the tiling places it; the sidebar's ground behind it.
    static func standardWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
        window.isMovable = false
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(Palette.sidebar)
        return window
    }

    /// Whether the window is the one with the keyboard: what File › Discard Draft acts on.
    var isKey: Bool { window?.isKeyWindow == true }

    // -- PanePresenting ---------------------------------------------------------------
    func show(_ id: UUID, key: Bool) {
        guard let content = controller.panes.content(id) else { return }
        let window = self.window ?? made()
        // Where the keyboard is in the form in front, whichever draft comes: the same one chosen again restores it.
        noteFocus()
        if front != id {
            window.contentView = host(for: id, content)
            front = id
        }
        window.title = content.title
        window.setFrame(controller.tiling.paneFrame(), display: true)
        if key {
            window.makeKeyAndOrderFront(nil)
            restoreFocus(of: id, in: window)
        } else if let form = keyWindow(), form !== window, form !== controller.tiling.sidebarWindow {
            // Another window of the app is being typed in: beside it, never over it.
            window.order(.below, relativeTo: form.windowNumber)
        } else {
            window.orderFront(nil)
        }
    }

    func hide() {
        guard let window, window.isVisible else { return }
        let wasKey = window.isKeyWindow
        noteFocus()
        window.orderOut(nil)
        // The keyboard goes back to the sidebar, not to whichever window AppKit would pick.
        if wasKey { controller.tiling.sidebarWindow?.makeKey() }
    }

    /// A sheet opening on the sidebar: the pane window steps out of its way, the draft still chosen, so no form is
    /// worked on beside a modal one.
    func sheetWillBegin() {
        guard let window, window.isVisible else { return }
        keyBeforeSheet = window.isKeyWindow
        hide()
    }

    /// The sheet gone: the chosen draft or list, if one still is, comes back as it was, with the keyboard only if it had it
    /// (a draft the arrows rest on is shown without it).
    func sheetDidEnd() {
        defer { keyBeforeSheet = nil }
        guard let key = keyBeforeSheet, let id = controller.focus.selection?.pane else { return }
        show(id, key: key)
    }

    /// ⎋ with no list open: the sidebar takes the keyboard, the form stays where it is.
    func leave() {
        noteFocus()
        controller.tiling.sidebarWindow?.makeKeyAndOrderFront(nil)
    }

    // -- the forms ----------------------------------------------------------------------
    private func made() -> NSWindow {
        let window = makeWindow()
        self.window = window
        return window
    }

    /// ⌘W: the draft in front is discarded, after asking when something was typed; the list in front closes.
    func closeFront() {
        guard let front else { return }
        if case .list(let list)? = controller.focus.paneRow(front) { ask(toClose: list) } else { Task { await controller.panes.discard(front) } }
    }

    /// The keyboard goes back to the sidebar before the row the list was opened from is shown, as an arrow key shows it.
    private func close(_ list: PaneList) {
        leave()
        controller.panes.close(list)
    }

    /// Closes `list` once it may: Settings with something unsaved is asked about first.
    private func ask(toClose list: PaneList) {
        guard list == .settings else { return close(list) }
        Task { if await controller.panes.mayClose(list) { close(list) } }
    }

    private func host(for id: UUID, _ content: PaneCoordinator.Content) -> NSView {
        if let host = hosts[id] { return host }
        let panes = controller.panes, close: FormClose
        if case .list(let list)? = controller.focus.paneRow(id) {
            // A turn later: the key or click that asked is still being handled in the view that goes.
            let end: @MainActor () -> Void = { [weak self] in Task { self?.close(list) } }
            // Asked as the key is pressed: Settings can have been clean when this was made.
            close = FormClose(cancel: { [weak self] in Task { self?.ask(toClose: list) } }, done: end,
                              leave: { [weak self] in if list == .settings, panes.settings?.differs == true { self?.leave() } else { end() } })
        } else {
            close = FormClose(cancel: { Task { await panes.discard(id) } }, done: { panes.close(id) }, leave: { [weak self] in self?.leave() })
        }
        let host = NSHostingView(rootView: PaneView(content: content, close: close))
        hosts[id] = host
        return host
    }

    private func closed(_ id: UUID) {
        hosts[id] = nil
        focused[id] = nil
        guard front == id else { return }
        front = nil
        window?.orderOut(nil)
        window?.contentView = nil
    }

    private func retile() {
        guard let window, front != nil else { return }
        window.setFrame(controller.tiling.paneFrame(), display: window.isVisible)
    }

    // -- the keyboard's place in each form ------------------------------------------------
    /// Notes the control with the keyboard in the form in front, if it is in that form.
    private func noteFocus() {
        guard let window, let front, let host = hosts[front] else { return }
        var responder = window.firstResponder
        // A single-line field's keys go to the window's field editor, standing in for the field.
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder { responder = field }
        guard let view = responder as? NSView, view.isDescendant(of: host) else { return }
        focused[front] = WeakResponder(view)
    }

    private func restoreFocus(of id: UUID, in window: NSWindow) {
        guard let view = focused[id]?.view, let host = hosts[id], view.isDescendant(of: host), view.window === window else { return }
        window.makeFirstResponder(view)
    }
}

/// A control noted for the keyboard, not kept alive for it.
private struct WeakResponder {
    weak var view: NSView?
    init(_ view: NSView) { self.view = view }
}
