import AppKit
import SwiftUI
import AiTermUI

/// Behind the open row's header: keeps the row in view and lets it go. After an opening, a tab or a fold the list
/// scrolls as little as it takes to show the whole row, and again as the row grows, until the person scrolls. Once the
/// header has left the list the row closes, and the list stays where it stands.
struct OpenRowFollower: NSViewRepresentable {
    let activity: RowActivity
    let asked: Int

    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateNSView(_ view: Probe, context: Context) { view.follow(activity, asked: asked) }

    final class Probe: NSView {
        private weak var activity: RowActivity?
        private var asked: Int?
        /// The row is to be shown whole: until the person scrolls.
        private var shows = false
        private var scrolling = false
        private weak var clip: NSClipView?
        private weak var row: NSView?
        private var observers: [any NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func follow(_ activity: RowActivity, asked: Int) {
            self.activity = activity
            guard self.asked != asked else { return }
            self.asked = asked
            shows = true
            later { $0.show() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            var ancestor = superview
            while let view = ancestor, !(view is NSTableRowView) { ancestor = view.superview }
            guard let row = ancestor else { return }
            self.clip = clip; self.row = row
            clip.postsBoundsChangedNotifications = true
            row.postsFrameChangedNotifications = true
            observe(NSView.boundsDidChangeNotification, of: clip) { $0.scrolled() }
            observe(NSView.frameDidChangeNotification, of: row) { $0.show() }
            later { $0.show() }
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

        private func show() {
            guard shows, !scrolling, let row, let clip, row.window != nil else { return }
            scrolling = true
            defer { scrolling = false }
            // A little under it too, so its edge is seen; its header first when both cannot be.
            var whole = row.frame
            whole.size.height = min(whole.height + Space.base, clip.bounds.height)
            row.superview?.scrollToVisible(whole)
        }

        private func scrolled() {
            guard !scrolling, let clip, let row, let document = clip.documentView else { return }
            shows = false
            // A row taller than a very low list is read by scrolling past its header, and closes once all of it is gone.
            let kept = row.frame.height > clip.bounds.height ? row.convert(row.bounds, to: document) : convert(bounds, to: document)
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
