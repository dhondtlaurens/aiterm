import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

/// The card a vendor's reset count opens (proposal 3A, 1 Dec 2026): `Codex usage resets` with `Available 3`
/// trailing, a line per reset — its type in `Palette.text`, `expires Wed 17:45` trailing in `Palette.muted`, amber
/// within a day (2A) — then, under a hairline, `Open usage page`, a secondary push button that opens the vendor's
/// page in the browser, where a reset is used. AiTerm never uses one.
///
/// Drawn as the other floating cards are (`FloatingCardChrome`'s padding and radius on `menuChrome`), but read
/// out: it is interactive, so unlike them it is not hidden from VoiceOver. Five lines, then it scrolls. The
/// vendor's thank-you `description` is left out. With nothing left to say — the last reset expired while it was
/// open, or a read found none — it says so, and keeps the button.
struct UsageResetsCardView: View {
    let summary: UsageResetsSummary?
    let vendor: AgentKind
    let width: CGFloat
    let openUsagePage: () -> Void
    @Environment(\.interfaceScale) private var scale

    static let maximumVisibleLines = 5

    var body: some View {
        VStack(alignment: .leading, spacing: scale(Space.base)) {
            HStack(spacing: scale(Space.tight)) {
                Text(summary?.heading ?? "\(SidebarModel.agentName(vendor)) usage resets")
                    .font(Typography.card).foregroundStyle(Palette.text)
                Spacer(minLength: scale(Space.gap))
                if let summary {
                    Text(summary.availability).font(Typography.help.tabular).foregroundStyle(Palette.muted)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content
            Hairline()
            Button("Open usage page", action: openUsagePage)
                .buttonStyle(PushButtonStyle(.secondary))
                .accessibilityHint("Opens the page in your browser")
        }
        .padding(.vertical, scale(Space.base)).padding(.horizontal, scale(Space.gap))
        .frame(width: width, alignment: .topLeading)
        .menuChrome(cornerRadius: scale(Self.cornerRadius))
        .surface(.menu)
        .fixedSize(horizontal: false, vertical: true)
    }

    static let cornerRadius = BackgroundCardView.cornerRadius

    @ViewBuilder private var content: some View {
        if let summary {
            let lines = summary.lines
            if !lines.isEmpty {
                let rows = min(lines.count, Self.maximumVisibleLines)
                let list = VStack(alignment: .leading, spacing: scale(Space.tight)) { ForEach(lines, id: \.id, content: line) }
                if lines.count > rows {
                    ScrollView(.vertical) { list }
                        .frame(height: CGFloat(rows) * scale(Size.chip) + CGFloat(rows - 1) * scale(Space.tight))
                } else {
                    list
                }
            }
            if let note = summary.note { words(note) }
        } else {
            words("No resets available")
        }
    }

    private func line(_ line: UsageResetsSummary.Line) -> some View {
        HStack(spacing: scale(Space.gap)) {
            Text(line.title).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text(line.expiry).foregroundStyle(line.soon ? Palette.amber : Palette.muted).fixedSize()
        }
        .font(Typography.help.tabular)
        .frame(height: scale(Size.chip))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spoken)
    }

    private func words(_ text: String) -> some View {
        Text(text).font(Typography.help).foregroundStyle(Palette.muted)
            .frame(minHeight: scale(Size.chip), alignment: .leading)
    }
}

/// A child panel that, unlike the hover cards', can become key, so Tab reaches the card's button and Escape
/// reaches the panel — without activating the app or taking main from the sidebar.
final class UsageResetsPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// Opens and closes the reset card above the vendor row whose count was clicked; one at a time. A click on the
/// count opens it, and a second closes it; so do Escape, a click anywhere else in AiTerm, and AiTerm losing the
/// front — a click in iTerm2, which AiTerm never sees. Opening reads the vendor again (at most once in 30 s), and the
/// card follows the reading while it is open. Closing gives the keyboard back to the window that had it.
@MainActor
final class UsageResetsCardPresenter {
    private(set) var panel: UsageResetsPanel?
    private(set) var vendor: AgentKind?
    /// The open card's row, in its window's coordinates: a press there is its count's, or the row's.
    private var rowInWindow: NSRect?
    private weak var parent: NSWindow?
    /// The window that had the keyboard before the card took it: the sidebar's, when its count was clicked.
    private weak var previousKey: NSWindow?
    private var clicks: Any?
    private var resigned: (any NSObjectProtocol)?
    /// The open card's row as the footer measured it when it opened, in SwiftUI's global space.
    private var openedRow: CGRect?
    /// The vendor whose card a press on its own row just closed, and that press's event number, which AppKit gives
    /// its release too: the count's action comes on that release, and must not open the card again. Any other
    /// click, or Space on the count, opens it as usual.
    private var justClosed: (vendor: AgentKind, click: Int)?

    var isOpen: Bool { panel != nil }

    /// Opens `vendor`'s card above its row, or closes it when it is the one open. `row` is the row's frame in the
    /// sidebar's SwiftUI global space — its window's content view, top-left origin — as the footer measured it;
    /// `window` the sidebar's. `event` is what asked: the count's release, or a key.
    ///
    /// The row is measured by SwiftUI, not found through an `NSView` behind it: in 3.2.1 such a view, kept weakly by
    /// vendor, was never there to find in the release build, so a click on the count opened nothing.
    func toggle(_ vendor: AgentKind, row frame: CGRect, in window: NSWindow?, controller: AppController,
                event: NSEvent? = NSApp.currentEvent) {
        let closedByThisClick = justClosed.map { $0.vendor == vendor && Self.isRelease(event, of: $0.click) } ?? false
        justClosed = nil
        if closedByThisClick { return }
        if self.vendor == vendor, panel != nil { close(); return }
        close()
        guard let window, let content = window.contentView, frame.width > 0 else {
            Log.ui.notice("reset card: no sidebar window or row to open above"); return
        }
        controller.resets.refresh()
        let scale = controller.preferences.interfaceSize.scale
        let inWindow = content.convert(frame, to: nil)
        let row = window.convertToScreen(inWindow)
        let host = NSHostingController(rootView: AnyView(
            UsageResetsCardHost(controller: controller, vendor: vendor, width: row.width, openUsagePage: { [weak self] in
                if let page = UsageResetsSummary.usagePage(vendor) { NSWorkspace.shared.open(page) }
                self?.close()
            }, resized: { [weak self] height in self?.fit(height: height) })
            .interfaceScale(scale).preferredColorScheme(.dark)))
        // Sized here, not by the hosting controller: a window it grows keeps its top edge, and the card went down over
        // the row and off the screen below it (3.2.0). Its foot stays `Space.tight` above the row whatever it holds.
        host.sizingOptions = []
        let panel = UsageResetsPanel(contentRect: NSRect(origin: .zero, size: CGSize(width: row.width, height: 1)),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.level = window.level
        panel.contentViewController = host
        panel.onCancel = { [weak self] in self?.close() }
        foot = NSPoint(x: row.minX, y: row.maxY + scale(Space.tight))
        place(panel, size: CGSize(width: row.width,
                                  height: host.sizeThatFits(in: CGSize(width: row.width, height: .greatestFiniteMagnitude)).height))
        previousKey = NSApp.keyWindow
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        self.panel = panel; self.vendor = vendor; self.rowInWindow = inWindow; self.parent = window; openedRow = frame
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.closeUnlessInside(event) }
            return event
        }
        resigned = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// Where the card's bottom-left corner goes: `Space.tight` above the row's top, on its leading edge.
    private var foot: NSPoint = .zero

    /// The card at `size`, its foot on `foot`, kept on the screen.
    private func place(_ panel: NSPanel, size: CGSize) {
        var frame = NSRect(origin: foot, size: CGSize(width: size.width, height: max(1, size.height)))
        if let visible = (panel.parent?.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.y = min(frame.origin.y, visible.maxY - frame.height)
            frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
        }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// The footer measured `vendor`'s row again. When it is the open card's row and it moved or changed size — the
    /// sidebar dragged, ⌘+ or ⌘−, with the window resized or held at the screen's edge — the card closes rather than
    /// float over the wrong place, with stale bounds for the press that would close it.
    func rowChanged(_ vendor: AgentKind, to frame: CGRect) {
        guard panel != nil, self.vendor == vendor, let openedRow else { return }
        let moved = abs(frame.minX - openedRow.minX) > 0.5 || abs(frame.minY - openedRow.minY) > 0.5
            || abs(frame.width - openedRow.width) > 0.5 || abs(frame.height - openedRow.height) > 0.5
        if moved { close() }
    }

    /// The card's content changed height — a read landed, a reset expired: grow or shrink it upward from its foot.
    func fit(height: CGFloat) {
        guard let panel, abs(panel.frame.height - height) > 0.5 else { return }
        place(panel, size: CGSize(width: panel.frame.width, height: height))
    }

    func close() {
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        if let resigned { NotificationCenter.default.removeObserver(resigned) }
        resigned = nil
        openedRow = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentViewController = nil
        }
        let previousKey = self.previousKey
        panel = nil; vendor = nil; rowInWindow = nil; parent = nil; self.previousKey = nil
        if let previousKey, previousKey.isVisible { previousKey.makeKey() }
    }

    /// A click in the card is the card's; anywhere else closes it. One on the open card's own row — its count among
    /// it — marks the vendor, so the count's action, on the release of the same click, does not open it again.
    func closeUnlessInside(_ event: NSEvent) {
        guard let panel else { return }
        if event.window === panel { return }
        if let rowInWindow, let vendor, event.window === parent, rowInWindow.contains(event.locationInWindow) {
            justClosed = (vendor, event.eventNumber)
        }
        close()
    }

    /// Whether `event` lets go of the press numbered `click`.
    static func isRelease(_ event: NSEvent?, of click: Int) -> Bool {
        guard let event, event.type == .leftMouseUp else { return false }
        return event.eventNumber == click
    }

    isolated deinit { close() }
}

/// The open card's content, following the monitor's reading and the clock while it is open.
private struct UsageResetsCardHost: View {
    let controller: AppController
    let vendor: AgentKind
    let width: CGFloat
    let openUsagePage: () -> Void
    let resized: (CGFloat) -> Void
    @Environment(\.footerClock) private var footerClock

    var body: some View {
        TimelineView(.everyMinute) { context in
            let now = footerClock?.now ?? context.date
            let summary = controller.resets.byVendor[vendor].flatMap {
                SidebarModel.resetsSummary($0, vendor: vendor, now: now, calendar: footerClock?.calendar ?? .current)
            }
            // Measured on the card, which takes its own height, not on what holds it, which takes the panel's.
            UsageResetsCardView(summary: summary, vendor: vendor, width: width, openUsagePage: openUsagePage)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
        }
    }
}
