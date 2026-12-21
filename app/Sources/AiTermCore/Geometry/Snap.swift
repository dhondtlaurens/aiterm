import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum Snap {
    public static func taskFrame(sidebar: CGRect, screenVisible: CGRect, gap: CGFloat = 12) -> CGRect {
        guard screenVisible.intersects(sidebar) else { return screenVisible }
        let x = sidebar.maxX + gap
        let w = screenVisible.maxX - x
        guard w >= 400 else { return screenVisible }
        return CGRect(x: x, y: screenVisible.minY, width: w, height: screenVisible.height)
    }

    /// Where AiTerm's own pane window stands: in the terminals' frame, but never over the sidebar. Where the terminals
    /// would take the whole screen — the sidebar too wide for 400 pt beside it — the pane takes the side before the
    /// sidebar when that has the room, and otherwise the screen's trailing `card` points (no wider than the screen),
    /// overlapping the sidebar only as far as the form's card needs. A sidebar on another screen leaves this one whole.
    public static func paneFrame(sidebar: CGRect, screenVisible: CGRect, card: CGFloat, gap: CGFloat = 12) -> CGRect {
        guard screenVisible.intersects(sidebar) else { return screenVisible }
        let tiled = taskFrame(sidebar: sidebar, screenVisible: screenVisible, gap: gap)
        guard tiled == screenVisible else { return tiled }
        let before = sidebar.minX - gap - screenVisible.minX
        if before >= 400 { return CGRect(x: screenVisible.minX, y: screenVisible.minY, width: before, height: screenVisible.height) }
        let width = min(card, screenVisible.width)
        return CGRect(x: screenVisible.maxX - width, y: screenVisible.minY, width: width, height: screenVisible.height)
    }
}

public extension Frame {
    /// iTerm2 frames are in Cocoa coordinates — "0,0 is the bottom left coordinate" (iTerm2 Python
    /// API docs, `iterm2.util.Frame`, checked live 2026-09-17) — so an AppKit rect passes through
    /// unflipped, on every screen.
    init(_ rect: CGRect) {
        self.init(x: Double(rect.minX), y: Double(rect.minY), w: Double(rect.width), h: Double(rect.height))
    }
}
