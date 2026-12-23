import AppKit
import SwiftUI
import AiTermUI

/// Behind the open row's header: keeps the row where it stood and lets it go. Opening, a tab or a fold leaves the header
/// at its height in the list, also when another row closes above it; only a pane that would reach past the list's foot
/// stands on that foot instead, its header as much higher. Closed again, the header is back where it stood. Once the
/// person scrolls none of this moves the list, and once the header has left it the row closes.
struct OpenRowFollower: NSViewRepresentable {
    let activity: RowActivity
    let asked: Int

    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateNSView(_ view: Probe, context: Context) { view.follow(activity, asked: asked) }

    final class Probe: NSView {
        private weak var activity: RowActivity?
        private var asked: Int?
        /// The row is kept in place: until the person scrolls, and again once they ask something of the pane.
        private var holds = false
        /// How far under the list's top the row stood.
        private var home: CGFloat = 0
        /// Where the list was last scrolled to, by anyone.
        private var origin: CGFloat = 0
        private var scrolling = false
        private weak var clip: NSClipView?
        private weak var row: NSView?
        private var observers: [any NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func follow(_ activity: RowActivity, asked: Int) {
            self.activity = activity
            guard self.asked != asked else { return }
            self.asked = asked
            // Scrolled since, it stays where the person put it.
            if !holds, let clip, let row { home = top(of: row, in: clip) }
            holds = true
            later { $0.place() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { putBack() }
            stop()
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            var ancestor = superview
            while let view = ancestor, !(view is NSTableRowView) { ancestor = view.superview }
            guard let row = ancestor else { return }
            self.clip = clip; self.row = row
            // The table has not laid its rows out again yet: this is where the row stood when it was opened.
            home = top(of: row, in: clip); origin = clip.bounds.minY
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            row.postsFrameChangedNotifications = true
            observe(NSView.boundsDidChangeNotification, of: clip) { $0.scrolled() }
            // The footer took some of the list's height, or gave it back.
            observe(NSView.frameDidChangeNotification, of: clip) { $0.place() }
            observe(NSView.frameDidChangeNotification, of: row) { $0.place() }
            later { $0.place() }
        }

        private func observe(_ name: Notification.Name, of view: NSView, _ then: @escaping @MainActor (Probe) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { then(self) } }
            })
        }

        /// A turn later: the table gives a row its new height after SwiftUI has laid it out.
        private func later(_ then: @escaping @MainActor (Probe) -> Void) {
            RunLoop.main.perform { [weak self] in MainActor.assumeIsolated { if let self { then(self) } } }
        }

        private func top(of row: NSView, in clip: NSClipView) -> CGFloat { Self.frame(of: row, in: clip).minY - clip.bounds.minY }

        private static func frame(of row: NSView, in clip: NSClipView) -> CGRect { row.convert(row.bounds, to: clip.documentView) }

        private func place() {
            guard holds, !scrolling, let row, let clip, row.window != nil else { return }
            scrolling = true
            defer { scrolling = false }
            let frame = Self.frame(of: row, in: clip)
            // A little under it too, so its edge is seen; its header first when both cannot be.
            let foot = frame.maxY + Space.base - clip.bounds.height
            Self.scroll(clip, to: min(max(frame.minY - home, foot), frame.minY))
            origin = clip.bounds.minY
        }

        /// The row closed: the list goes back to where the row stood, unless the person scrolled or another row opened.
        private func putBack() {
            guard holds, let row, let clip, let activity else { return }
            RunLoop.main.perform { [weak row, weak clip, weak activity, home] in
                MainActor.assumeIsolated {
                    guard let row, let clip, row.window != nil, activity?.open == nil else { return }
                    Self.scroll(clip, to: Self.frame(of: row, in: clip).minY - home)
                }
            }
        }

        private static func scroll(_ clip: NSClipView, to y: CGFloat) {
            let bounds = clip.constrainBoundsRect(CGRect(origin: CGPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size))
            guard abs(bounds.minY - clip.bounds.minY) > 0.5 else { return }
            clip.scroll(to: bounds.origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        private func scrolled() {
            // The list's own height changing is no scroll.
            guard !scrolling, let clip, let row, clip.bounds.minY != origin else { return }
            origin = clip.bounds.minY
            holds = false
            // A row taller than a very low list is read by scrolling past its header, and closes once all of it is gone.
            let kept = row.frame.height > clip.bounds.height ? Self.frame(of: row, in: clip) : convert(bounds, to: clip.documentView)
            guard kept.intersects(clip.bounds) else {
                // Not inside the scroll's own notification, which a row changing its height would run into.
                later { $0.activity?.close() }
                return
            }
        }

        private func stop() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []; clip = nil; row = nil
        }

        isolated deinit { stop() }
    }
}
