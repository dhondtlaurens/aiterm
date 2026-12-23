import AppKit
import Observation
import SwiftUI
import AiTermCore
import AiTermUI

/// One native floating card per sidebar: the signal card of a signals disc. Source identity and geometry live here;
/// the card remains in the existing projection. A child window isolates the List's independent tracking/tooltips.
@MainActor final class SignalCardPresenter {
    private(set) var panel: FloatingCardPanel?
    private weak var controller: AppController?
    private weak var viewport: NSView?
    private weak var anchor: NSView?
    private var source: RowSelection?
    private var hover: SignalCardHover?
    private var observation = 0

    /// The open signal card, as the projection has it now.
    var signalCard: SignalCard? {
        guard let source, let controller, !RowActivity.leaving(source, controller: controller) else { return nil }
        return controller.rows.signalCard(for: source)
    }

    func connect(viewport: NSView, controller: AppController) {
        self.viewport = viewport; self.controller = controller
        refresh()
    }

    func present(source: RowSelection, anchor: NSView, hover: SignalCardHover) {
        guard self.source != source || self.anchor !== anchor || self.hover !== hover else { refresh(); return }
        close()
        self.source = source; self.anchor = anchor; self.hover = hover
        observeSource()
    }

    func dismiss(anchor: NSView) {
        if self.anchor === anchor { close() }
    }

    func close() {
        observation += 1
        let oldHover = hover
        hover = nil; source = nil; anchor = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
        oldHover?.close()
    }

    private func observeSource() {
        observation += 1
        let version = observation
        withObservationTracking { refresh() } onChange: { [weak self] in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    guard let self, self.observation == version else { return }
                    self.observeSource()
                }
            }
        }
    }

    /// Where the open card goes, in screen points, and what it draws, or nil when its source can show none: its source
    /// mark out of the viewport, no room, nothing to say.
    private func placement(row: NSRect, available: NSRect, scale: InterfaceScale) -> (frame: NSRect, content: AnyView)? {
        guard available.height > 0 else { return nil }
        guard let card = signalCard else { return nil }
        // The disc, on the avatar column's first mark, has to be in view; the card starts after the column, so it
        // stays so, and reaches the pill's trailing edge.
        let disc = AvatarGroupView.discCentre(scale)
        guard available.contains(NSPoint(x: row.minX + disc, y: row.midY)) else { return nil }
        let leading = Self.signalCardLeading(row: row, scale: scale)
        let width = min(available.maxX, row.maxX + SidebarRowLayout.trailingInset(scale)) - leading
        guard width > 0 else { return nil }
        let steps = SignalCardView.visibleSteps(total: card.steps.count, availableHeight: available.height, scale: scale)
        guard steps > 0 else { return nil }
        let height = SignalCardView.height(steps: steps, scale: scale)
        // Its top on the pill's, moved up to stay inside the viewport.
        let bottom = max(available.minY, min(row.maxY + scale(Space.base) - height, available.maxY - height))
        return (NSRect(x: leading, y: bottom, width: width, height: height), AnyView(SignalCardView(card: card, visibleSteps: steps)))
    }

    /// The signal card's leading edge, "after the avatar": the avatar column's trailing edge plus `Space.tight`, from
    /// the row content's leading edge (`row`, inside SelectableRow's padding).
    static func signalCardLeading(row: NSRect, scale: InterfaceScale) -> CGFloat {
        row.minX + AvatarGroupView.columnWidth(scale) + scale(Space.tight)
    }

    func refresh() {
        guard source != nil else { return }
        guard hover?.isOpen == true, let controller, let viewport, let anchor, let window = viewport.window,
              anchor.window === window, !viewport.isHiddenOrHasHiddenAncestor,
              !anchor.isHiddenOrHasHiddenAncestor, window.isVisible, !window.isMiniaturized else { close(); return }
        let scale = controller.preferences.interfaceSize.scale
        let available = window.convertToScreen(viewport.convert(viewport.bounds, to: nil))
        let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        guard let (frame, card) = placement(row: row, available: available, scale: scale) else { close(); return }
        let content = AnyView(card
            // The SwiftUI shadow would get cut off at the panel's rectangular bounds. Clip to
            // the card itself and let AppKit cast a shadow outside the window instead.
            .clipShape(RoundedRectangle(cornerRadius: scale(FloatingCardChrome.cornerRadius)))
            .onTapGesture { [weak anchor] in (anchor as? SignalCardAnchor.Probe)?.activate() }
            .allowsWindowActivationEvents()
            .modifier(RowCommandContextMenu(groups: (anchor as? SignalCardAnchor.Probe)?.commands ?? []))
            .interfaceScale(scale).preferredColorScheme(.dark))
        if let panel, let host = panel.contentView as? FloatingCardHostingView {
            host.rootView = content
            let resized = panel.frame.size != frame.size
            panel.setFrame(frame, display: true)
            if resized { panel.invalidateShadow() }
        } else {
            let host = FloatingCardHostingView(rootView: content)
            host.safeAreaRegions = []; host.sizingOptions = []
            host.hover = { [weak self, weak host] inside in
                guard let self, self.panel?.contentView === host else { return }
                self.hover?.card(inside)
            }
            let panel = FloatingCardPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                            backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.isFloatingPanel = false; panel.hidesOnDeactivate = false
            panel.isOpaque = false; panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.level = window.level
            panel.contentView = host
            self.panel = panel
            window.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
            // Attaching the hosting view may adjust the initial content size to its backing
            // grid; finish with the same explicit frame used for every later update.
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
    }

    isolated deinit { close() }
}

/// A sidebar card's window: the signal card's never takes the keyboard.
final class FloatingCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FloatingCardHostingView: NSHostingView<AnyView> {
    var hover: (Bool) -> Void = { _ in }
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area); self.area = area
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
}

private struct SignalCardPresenterKey: EnvironmentKey {
    static let defaultValue: SignalCardPresenter? = nil
}

extension EnvironmentValues {
    var signalCardPresenter: SignalCardPresenter? {
        get { self[SignalCardPresenterKey.self] }
        set { self[SignalCardPresenterKey.self] = newValue }
    }
}

/// The row's bounds cross a native hosting boundary. This transparent, non-hit-testing probe
/// supplies an AppKit anchor without retaining a second copy of the card.
struct SignalCardAnchor: NSViewRepresentable {
    let source: RowSelection
    let presenter: SignalCardPresenter
    let hover: SignalCardHover
    let activate: () -> Void
    let commands: [[RowCommand]]

    final class Probe: NSView {
        var source: RowSelection = .operatorChat
        private(set) weak var presenter: SignalCardPresenter?
        private(set) var hover: SignalCardHover?
        var activate: () -> Void = {}
        var commands: [[RowCommand]] = []
        private var observation = 0

        func configure(source: RowSelection, presenter: SignalCardPresenter, hover: SignalCardHover,
                       activate: @escaping () -> Void, commands: [[RowCommand]]) {
            self.activate = activate; self.commands = commands
            defer { if hover.isOpen { presenter.refresh() } }
            guard self.source != source || self.presenter !== presenter || self.hover !== hover else { return }
            self.presenter?.dismiss(anchor: self)
            self.source = source; self.presenter = presenter; self.hover = hover
            observeHover()
        }

        private func observeHover() {
            guard let hover else { return }
            observation += 1
            let version = observation
            let opened = withObservationTracking { hover.isOpen } onChange: { [weak self] in
                RunLoop.main.perform {
                    MainActor.assumeIsolated {
                        guard let self, self.observation == version else { return }
                        self.observeHover()
                    }
                }
            }
            if opened, window != nil { presenter?.present(source: source, anchor: self, hover: hover) }
            else { presenter?.dismiss(anchor: self) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { presenter?.dismiss(anchor: self) } else { observeHover() }
        }
        override func layout() { super.layout(); presenter?.refresh() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        isolated deinit { presenter?.dismiss(anchor: self) }
    }

    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateNSView(_ view: Probe, context: Context) {
        view.configure(source: source, presenter: presenter, hover: hover, activate: activate, commands: commands)
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.presenter?.dismiss(anchor: view) }
}

/// The available list viewport, excluding titlebar, banners and footer. It also owns native-list
/// scroll notifications, and tells the open row how tall the list is.
struct SidebarListProbe: NSViewRepresentable {
    let presenter: SignalCardPresenter
    let controller: AppController

    final class Probe: NSView {
        var presenter: SignalCardPresenter?
        weak var controller: AppController?
        private weak var clip: NSClipView?
        private var scrollObserver: (any NSObjectProtocol)?
        private var windowObservers: [any NSObjectProtocol] = []

        func configure() {
            guard let presenter, let controller else { return }
            presenter.connect(viewport: self, controller: controller)
            if clip?.window !== window || clip == nil, let new = NativeRowHighlight.table(near: self)?.enclosingScrollView?.contentView {
                if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
                clip = new
                new.postsBoundsChangedNotifications = true
                scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                    object: new, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        // Bounds also change during resize and interface scaling. Follow the
                        // anchor while its mark remains visible; refresh dismisses it otherwise.
                        self?.presenter?.refresh()
                    }
                }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { presenter?.close(); return }
            for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                         NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window,
                    queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if closing { self.presenter?.close() }
                        else { self.presenter?.refresh() }
                    }
                })
            }
            configure()
        }

        private func stop() {
            for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
            windowObservers = []
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
            scrollObserver = nil; clip = nil
        }
        override func layout() {
            super.layout()
            configure()
            if let activity = controller?.activity, bounds.height > 0, activity.listHeight != bounds.height { activity.listHeight = bounds.height }
        }
        override func viewDidHide() { super.viewDidHide(); presenter?.close() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        isolated deinit { stop(); presenter?.close() }
    }

    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateNSView(_ view: Probe, context: Context) {
        view.presenter = presenter; view.controller = controller; view.configure()
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.presenter?.close() }
}
