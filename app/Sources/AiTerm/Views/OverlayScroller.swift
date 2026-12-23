import AppKit
import SwiftUI

/// Keeps a scroll view on the thin overlay scroller, whatever System Settings › Appearance ›
/// Show scroll bars says.
///
/// With "Always", or a mouse attached under "Automatically", AppKit gives the list a legacy scroller,
/// which takes 15 pt off every row of a column that is narrow already, and moves a pane's cards off their edge as they
/// start to scroll. AppKit puts that style back
/// whenever the preference changes, so the scroll view's style is observed rather than set once.
///
/// The probe rides in the list's background and finds the table as ``NativeRowHighlight`` does; with `enclosing`, in a
/// scroll's own content, whose scroll view is the one around it.
///
/// The list reaches `overhang` past the sidebar at its trailing edge (`SidebarRowLayout.listOverhang`), so the scroller is
/// inset by as much to stay at the sidebar's edge.
struct OverlayScroller: NSViewRepresentable {
    var overhang: CGFloat = 0
    var enclosing = false

    final class Probe: NSView {
        private weak var scroll: NSScrollView?
        private var observations: [NSKeyValueObservation] = []
        var enclosing = false
        var overhang: CGFloat = 0 { didSet { if overhang != oldValue { inset() } } }

        /// Behind a scroll's content it would take the clicks meant for the ground.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        override func layout() { super.layout(); apply() }

        private func inset() {
            guard let scroll, scroll.scrollerInsets.right != overhang else { return }
            scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: overhang)
        }

        /// `layout()` runs on every sidebar render, so the search is made once per scroll view.
        func apply() {
            if let scroll, scroll.window != nil, scroll.window === window { return }
            guard let new = enclosing ? enclosingScrollView : NativeRowHighlight.table(near: self)?.enclosingScrollView else { return }
            scroll = new
            // SwiftUI puts its own insets back as the rows change, as AppKit does its style.
            observations = [
                new.observe(\.scrollerStyle, options: .initial) { scroll, _ in
                    MainActor.assumeIsolated {
                        if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
                    }
                },
                new.observe(\.scrollerInsets, options: .initial) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.inset() }
                },
            ]
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe(frame: .zero)
        probe.enclosing = enclosing
        probe.overhang = overhang
        return probe
    }
    // SwiftUI can rebuild the list's scroll view as the workspace changes.
    func updateNSView(_ view: Probe, context: Context) {
        view.overhang = overhang
        view.apply()
    }
}
