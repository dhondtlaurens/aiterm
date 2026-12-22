import AppKit
import SwiftUI

/// Keeps the sidebar list on the thin overlay scroller, whatever System Settings › Appearance ›
/// Show scroll bars says.
///
/// With "Always", or a mouse attached under "Automatically", AppKit gives the list a legacy scroller,
/// which takes 15 pt off every row of a column that is narrow already. AppKit puts that style back
/// whenever the preference changes, so the scroll view's style is observed rather than set once.
///
/// The probe rides in the list's background and finds the table as ``NativeRowHighlight`` does.
struct OverlayScroller: NSViewRepresentable {
    final class Probe: NSView {
        private weak var scroll: NSScrollView?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        override func layout() { super.layout(); apply() }

        /// `layout()` runs on every sidebar render, so the search is made once per scroll view.
        func apply() {
            if let scroll, scroll.window != nil, scroll.window === window { return }
            guard let new = NativeRowHighlight.table(near: self)?.enclosingScrollView else { return }
            scroll = new
            observation = new.observe(\.scrollerStyle, options: .initial) { scroll, _ in
                MainActor.assumeIsolated {
                    if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
                }
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    // SwiftUI can rebuild the list's scroll view as the workspace changes.
    func updateNSView(_ view: Probe, context: Context) { view.apply() }
}
