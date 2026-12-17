import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor struct BackgroundCardPresentationTests {
    private func fixture(jobs: Int = 3) throws -> (AppController, TaskItem, SessionInfo) {
        let controller = AppController(preferences: .scratch(), activateIterm: {})
        try controller.workspace.load()
        let project = Project.make(name: "Repo")
        let task = TaskItem.make(project: project.id, title: "Source", windowId: "w")
        controller.workspace.mutate { state in
            state.append(project: project)
            state.tasks = [task] + (0..<6).map { TaskItem.make(project: project.id, title: "Neighbour \($0)") }
        }
        var tab = SessionInfo.make("worker", window: "w", task: task.id, state: .working)
        tab.work = (0..<jobs).map { WorkItem(kind: .shell, text: "command-\($0)", holdsTurn: false,
                                           displayLabel: "Validate checkout \($0)") }
        controller.live.handle(.sessionOpened(tab))
        return (controller, task, tab)
    }

    /// Use the state installed by the real row modifier, including its production open delay
    /// and the NSViewRepresentable observation that hands it to the sidebar presenter.
    @discardableResult private func open(_ anchor: BackgroundCardAnchor.Probe, in host: NSView) async throws -> BackgroundCardHover {
        let hover = try #require(anchor.hover)
        let previous = anchor.presenter?.panel, alreadyOpen = hover.isOpen
        hover.mark(true)
        await eventually(describing: "the row hover opening its native card") {
            anchor.presenter?.panel != nil && hover.isOpen
                && (alreadyOpen || anchor.presenter?.panel !== previous)
        }
        settle(host)
        return hover
    }

    private func isSeparateChild(_ card: NSView, above anchor: NSView) -> Bool {
        guard let cardWindow = card.window, let sourceWindow = anchor.window else { return false }
        return cardWindow !== sourceWindow && cardWindow.parent === sourceWindow
            && sourceWindow.childWindows?.contains { $0 === cardWindow } == true
    }

    @Test func theSamePanelTracksAWaitJobsAndConnectionLoss() async throws {
        let (controller, task, original) = try fixture(jobs: 0)
        defer { controller.shutdown() }
        controller.helper.itermConnection = .connected(version: nil)
        var tab = original
        tab.state = .needsInput; tab.statusDetail = "Sign in"
        controller.live.handle(.sessionChanged(tab))
        let (host, window) = HostedSidebar.make(controller)
        defer { window.close() }
        settle(host) { !host.descendants(BackgroundCardAnchor.Probe.self).isEmpty }
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let presenter = try #require(anchor.presenter)
        try await open(anchor, in: host)
        let panel = try #require(presenter.panel)
        let height = panel.frame.height
        #expect(presenter.card?.reason?.text == "Sign in")
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        tab.statusDetail = "Allow access?"
        tab.work = [WorkItem(kind: .shell, text: "make test", holdsTurn: false)]
        controller.live.handle(.sessionChanged(tab))
        settle(host) { panel.frame.height > height }
        #expect(panel.frame.height > height && presenter.panel === panel)
        #expect(presenter.card?.reason?.text == "Allow access?")
        controller.helper.itermConnection = .helperUnreachable
        settle(host) { panel.frame.height == height }
        #expect(presenter.panel === panel && presenter.card?.reason == nil)
        #expect(presenter.card?.jobs.count == 1)
        tab.work = []
        controller.live.handle(.sessionChanged(tab))
        settle(host) { presenter.panel == nil }
        #expect(presenter.panel == nil)
    }

    @Test func aSameWindowSwiftUIOverlayFailsTheArchitectureControl() throws {
        let host = testHost(Text("Row").overlay { Text("Card") }, size: CGSize(width: 300, height: 100))
        let window = testWindow(hosting: host, orderFront: false)
        window.orderFront(nil)
        defer { window.close() }
        settle(host)
        let overlay = try #require(host.subviews.first)
        #expect(overlay.window === host.window)
        #expect(!isSeparateChild(overlay, above: host), "a plain same-window overlay must fail the same predicate as the real card")
    }

    @Test func aRealListUsesANonactivatingChildWindowAndTracksLiveLabels() async throws {
        let (controller, task, original) = try fixture()
        defer { controller.shutdown() }
        let (host, window) = HostedSidebar.make(controller)
        defer { window.close() }
        settle(host) { !host.descendants(BackgroundCardAnchor.Probe.self).isEmpty }
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let presenter = try #require(anchor.presenter)
        let hover = try await open(anchor, in: host)
        let panel = try #require(presenter.panel)
        #expect(panel.parent === window)
        #expect(window.childWindows?.contains { $0 === panel } == true)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.frame.height > Size.row, "three jobs grow below their source row")
        let content = try #require(panel.contentView as? BackgroundCardHostingView)
        content.layoutSubtreeIfNeeded()
        #expect(isSeparateChild(content, above: anchor))
        #expect(!panel.isOpaque && panel.backgroundColor == .clear && panel.hasShadow)
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        for x in [0, bitmap.pixelsWide - 1] {
            for y in [0, bitmap.pixelsHigh - 1] {
                let corner = try #require(bitmap.colorAt(x: x, y: y))
                #expect(corner.alphaComponent == 0, "the rounded corner must reveal the sidebar")
            }
        }
        let fill = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        #expect(fill.alphaComponent == 1, "the card itself must remain opaque")
        let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let covered = NSPoint(x: panel.frame.midX, y: row.midY)
        let uncovered = NSPoint(x: row.maxX - SidebarRowLayout.trailingSlot(.standard) / 2, y: row.midY)
        #expect(panel.frame.contains(covered))
        #expect(!panel.frame.contains(uncovered))
        let coveredContent = content.superview?.convert(panel.convertPoint(fromScreen: covered), from: nil)
            ?? panel.convertPoint(fromScreen: covered)
        #expect(content.hitTest(coveredContent) != nil)
        #expect(content.hitTest(NSPoint(x: content.bounds.midX, y: content.bounds.midY)) != nil)
        content.updateTrackingAreas()
        #expect(content.trackingAreas.contains { $0.options.contains(.activeAlways) })
        var changed = original
        changed.work[0].displayLabel = "Review the validation results"
        controller.live.handle(.sessionChanged(changed))
        settle(host) { presenter.card?.jobs.first?.label == "Review the validation results" }
        #expect(presenter.panel === panel, "a label refresh keeps the open native card")
        let table = try #require(host.firstDescendant(NSTableView.self))
        let sourceIndex = table.row(for: anchor)
        hover.mark(false)
        await eventually { !hover.isOpen }
        settle(host) { presenter.panel == nil }
        let root = try #require(window.contentView)
        // NSView.hitTest takes a point in its superview's coordinates, even when the
        // receiver is a flipped hosting view. Feeding it root-local coordinates flips twice.
        let contentPoint = root.superview?.convert(window.convertPoint(fromScreen: covered), from: nil)
            ?? window.convertPoint(fromScreen: covered)
        let underlying = try #require(root.hitTest(contentPoint))
        #expect(table.row(for: underlying) == sourceIndex, "closing restores the covered coordinates to the original row")
        try await open(anchor, in: host)
        let reopened = try #require(presenter.panel?.contentView as? BackgroundCardHostingView)
        let entered = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        reopened.mouseEntered(with: entered)
        hover.mark(false)
        controller.teardown.seedSnapshotState(.removing, of: task.id)
        settle(host) { presenter.panel == nil }
        #expect(!hover.isOpen, "teardown closes even while the pointer is on the card")
        #expect(controller.rows.sections.flatMap(\.tasks).first { $0.id == task.id }?.background.isEmpty == false)
        settle(host, timeout: 1) { !host.descendants(BackgroundCardAnchor.Probe.self).contains { $0.source == .task(task.id) } }
    }

    @Test(arguments: [false, true], [false, true])
    func aClickOnTheCardChoosesItsSourceOnTheFirstClick(terminal: Bool, waiting: Bool) async throws {
        let (controller, task, original) = try fixture()
        defer { controller.shutdown() }
        var tab = original
        if waiting {
            controller.helper.itermConnection = .connected(version: nil)
            tab.work = []; tab.state = .needsInput; tab.statusDetail = "Allow access?"
        }
        let source: RowSelection
        if terminal {
            let item = TerminalItem(id: UUID(), projectId: task.projectId, name: "Terminal", windowId: "w", createdAt: Date())
            controller.workspace.mutate { $0.terminals = [item] }
            tab.taskId = nil; tab.terminalId = item.id.uuidString
            source = .terminal(item.id)
        } else { source = .task(task.id) }
        let server = RecordingDaemon()
        controller.helper.setDaemonClient(server)
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true,
            sessions: [tab], usage: .empty)))
        let (host, window) = HostedSidebar.make(controller)
        defer { window.close() }
        settle(host) { !host.descendants(BackgroundCardAnchor.Probe.self).isEmpty }
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == source })
        try await open(anchor, in: host)
        let panel = try #require(anchor.presenter?.panel)
        let content = try #require(panel.contentView)
        let point = content.convert(NSPoint(x: content.bounds.midX, y: content.bounds.midY), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        settle(host, timeout: 1) { controller.focus.selection == source }
        #expect(controller.focus.selection == source)
    }

    /// A click on a fold unfolds its group in the same panel and does not choose the row.
    @Test func aClickOnAFoldUnfoldsItWithoutChoosingTheRow() async throws {
        let (controller, task, original) = try fixture(jobs: 0)
        defer { controller.shutdown() }
        var tab = original
        tab.work = [3000, 3001, 3002].map { WorkItem(kind: .shell, text: "serve \($0)", holdsTurn: false, port: $0) }
        controller.live.handle(.sessionChanged(tab))
        let (host, window) = HostedSidebar.make(controller)
        defer { window.close() }
        settle(host) { !host.descendants(BackgroundCardAnchor.Probe.self).isEmpty }
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let selected = controller.focus.selection
        let hover = try await open(anchor, in: host)
        let panel = try #require(anchor.presenter?.panel), content = try #require(panel.contentView)
        let folded = BackgroundCardView.height(rows: 2, scale: .standard), unfolded = BackgroundCardView.height(rows: 4, scale: .standard)
        #expect(panel.frame.height == folded)
        // The second row, under "Left running".
        let y = Space.base + Size.chip * 1.5 + Space.tight
        let point = content.convert(NSPoint(x: content.bounds.midX, y: content.isFlipped ? y : content.bounds.maxY - y), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        settle(host, timeout: 1) { panel.frame.height == unfolded }
        #expect(hover.unfolded == [.servers] && panel.frame.height == unfolded)
        #expect(anchor.presenter?.panel === panel && controller.focus.selection == selected && controller.focus.selection != .task(task.id))
    }

    /// An idle task's ring opens on its history; a click on a tab switches it, keeps the top edge and chooses no row.
    @Test func aTabSwitchesInPlaceWithoutChoosingTheRow() async throws {
        let (controller, task, original) = try fixture(jobs: 0)
        defer { controller.shutdown() }
        controller.history.start()
        await controller.history.settled()
        var tab = original
        tab.state = .idle
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [tab], usage: .empty)))
        for turn in 0..<4 {
            tab.state = .working; tab.turn = TurnInfo(id: "\(turn)", at: Date().timeIntervalSince1970, by: .prompt, text: "Prompt \(turn)")
            controller.live.handle(.sessionChanged(tab))
            tab.state = .idle
            controller.live.handle(.sessionChanged(tab))
        }
        let (host, window) = HostedSidebar.make(controller)
        defer { window.close() }
        settle(host) { !host.descendants(BackgroundCardAnchor.Probe.self).isEmpty }
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let selected = controller.focus.selection
        let hover = try await open(anchor, in: host)
        let panel = try #require(anchor.presenter?.panel), content = try #require(panel.contentView)
        let card = try #require(anchor.presenter?.card), frame = panel.frame
        #expect(card.firstTab == .history && card.timeline?.stops.count == 5 && hover.tab == nil)
        #expect(frame.height == BackgroundCardView.height(card, tab: .history, hover: hover, availableHeight: .infinity, scale: .standard))
        let y = Space.base + Size.chip / 2
        let point = content.convert(NSPoint(x: Space.gap + 8, y: content.isFlipped ? y : content.bounds.maxY - y), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        let short = BackgroundCardView.height(card, tab: .now, hover: hover, availableHeight: .infinity, scale: .standard)
        settle(host, timeout: 1) { hover.tab == .now && panel.frame.height == short }
        #expect(hover.tab == .now && panel.frame.maxY == frame.maxY && panel.frame.height == short)
        #expect(panel.frame.height < frame.height)
        hover.card(true)
        hover.mark(false)
        hover.select(.history)
        settle(host) { panel.frame == frame }
        #expect(panel.frame == frame)
        hover.select(.now)
        settle(host) { panel.frame.height == short }
        try await Task.sleep(for: BackgroundCardHover.closeDelay + .milliseconds(50))
        #expect(hover.isOpen && panel.frame.height == short)
        #expect(anchor.presenter?.panel === panel && controller.focus.selection == selected && controller.focus.selection != .task(task.id))
    }

    @Test(arguments: [false, true])
    func innerTrackingHoldsTheCardAndListScrollingClosesIt(waiting: Bool) async throws {
        let (controller, task, original) = try fixture(jobs: 7)
        if waiting {
            controller.helper.itermConnection = .connected(version: nil)
            var tab = original
            tab.state = .needsInput; tab.statusDetail = "Check permissions"
            controller.live.handle(.sessionChanged(tab))
        }
        defer { controller.shutdown() }
        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 400, height: 320))
        defer { window.close() }
        settle(host) { !host.descendants(BackgroundCardAnchor.Probe.self).isEmpty }
        let table = try #require(host.firstDescendant(NSTableView.self))
        let initialAnchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let index = table.row(for: initialAnchor)
        #expect(index >= 0)
        let viewport = try #require(host.firstDescendant(BackgroundCardViewport.Probe.self))
        let target = BackgroundCardView.height(rows: 3, scale: .standard)
        let contentHeight = try #require(window.contentView).bounds.height
        window.setContentSize(NSSize(width: 400, height: contentHeight - viewport.bounds.height + target))
        settle(host)
        let listScroll = try #require(table.enclosingScrollView)
        // This deliberately short viewport initially clips the source mark. Scroll the actual
        // row into view before asking for a card; a clipped mark must not open a floating card.
        listScroll.contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: index).minY))
        listScroll.reflectScrolledClipView(listScroll.contentView)
        settle(host)
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let presenter = try #require(anchor.presenter)
        let hover = try await open(anchor, in: host)
        let content = try #require(presenter.panel?.contentView as? BackgroundCardHostingView)
        #expect(try #require(presenter.panel).frame.height < BackgroundCardView.height(rows: 6, scale: .standard))
        let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        // Direct native tracking delivery is meaningful even though the test hook hides windows.
        content.mouseEntered(with: event)
        hover.mark(false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(hover.isOpen)
        content.mouseExited(with: event)
        await eventually { !hover.isOpen }
        settle(host) { presenter.panel == nil }
        #expect(!hover.isOpen, "positive native exit control: the handler must reach the hover owner")
        try await open(anchor, in: host)
        table.scrollRowToVisible(table.numberOfRows - 1)
        settle(host) { presenter.panel == nil }
    }

    @Test func switchingSourcesEmptyJobsAndRemovalReleaseTheOldCard() async throws {
        let (controller, task, tab) = try fixture()
        defer { controller.shutdown() }
        let other = try #require(controller.state.tasks.dropFirst().first)
        controller.workspace.mutate { state in state.tasks[1].windowId = "other-window" }
        var otherTab = SessionInfo.make("other", window: "other-window", task: other.id, state: .working)
        otherTab.work = tab.work
        controller.live.handle(.sessionOpened(otherTab))
        let (host, window) = HostedSidebar.make(controller)
        defer { window.close() }
        settle(host) { host.descendants(BackgroundCardAnchor.Probe.self).count >= 2 }
        let anchors = host.descendants(BackgroundCardAnchor.Probe.self)
        let first = try #require(anchors.first { $0.source == .task(task.id) })
        let second = try #require(anchors.first { $0.source == .task(other.id) })
        let presenter = try #require(first.presenter)
        let oldHover = try await open(first, in: host)
        let oldPanel = try #require(presenter.panel)
        let oldContent = try #require(oldPanel.contentView as? BackgroundCardHostingView)
        let nextHover = try await open(second, in: host)
        #expect(!oldHover.isOpen && oldPanel.parent == nil && oldPanel.contentView == nil)
        #expect(presenter.panel !== oldPanel)
        let exit = try #require(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        let nextContent = try #require(presenter.panel?.contentView as? BackgroundCardHostingView)
        nextContent.mouseEntered(with: exit)
        nextHover.mark(false)
        oldContent.mouseExited(with: exit)
        try await Task.sleep(for: .milliseconds(200))
        #expect(nextHover.isOpen, "a queued event from the retired panel cannot close the new card")
        otherTab.work = []
        controller.live.handle(.sessionChanged(otherTab))
        settle(host) { presenter.panel == nil }
        try await open(first, in: host)
        controller.workspace.mutate { $0.tasks.removeAll { $0.id == task.id } }
        settle(host) { presenter.panel == nil }
    }

    @Test(arguments: InterfaceSize.allCases, [false, true])
    func thePanelFitsItsViewportAndOnlyItsJobsScroll(size: InterfaceSize, waiting: Bool) async throws {
        let (controller, task, original) = try fixture(jobs: 14)
        if waiting {
            controller.helper.itermConnection = .connected(version: nil)
            var tab = original
            tab.state = .needsInput; tab.statusDetail = String(repeating: "Confirm ", count: 30)
            controller.live.handle(.sessionChanged(tab))
        }
        defer { controller.shutdown() }
        controller.preferences.interfaceSize = size
        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 500, height: 600))
        defer { window.close() }
        settle(host) { !host.descendants(BackgroundCardAnchor.Probe.self).isEmpty }
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let presenter = try #require(anchor.presenter)
        try await open(anchor, in: host)
        let panel = try #require(presenter.panel)
        let viewport = try #require(host.firstDescendant(BackgroundCardViewport.Probe.self))
        func available() -> NSRect { window.convertToScreen(viewport.convert(viewport.bounds, to: nil)) }
        #expect(available().contains(panel.frame))
        let scale = size.scale
        #expect(panel.frame.height <= BackgroundCardView.height(rows: 12, scale: scale))
        let content = try #require(panel.contentView)
        settle(content) { content.firstDescendant(NSScrollView.self)?.documentView != nil }
        let scroll = try #require(content.firstDescendant(NSScrollView.self))
        let document = try #require(scroll.documentView)
        #expect(document.bounds.height > scroll.contentView.bounds.height)
        if let directory = ProcessInfo.processInfo.environment["AITERM_UI_EVIDENCE_DIR"] {
            let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            let output = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try bitmap.representation(using: .png, properties: [:])?
                .write(to: output.appendingPathComponent("background-card-\(size.rawValue)\(waiting ? "-waiting" : "").png"))
        }
        // The native scrolling area starts below the fixed heading. Geometry is in the panel's
        // own views; no window-server lookup or real cursor is involved.
        let scrollRect = content.convert(scroll.bounds, from: scroll)
        let header = content.isFlipped ? content.bounds.minY : content.bounds.maxY
        let edge = content.isFlipped ? scrollRect.minY : scrollRect.maxY
        #expect(abs(header - edge) >= scale(Space.base) + scale(Size.chip))
        let beforeScroll = scroll.contentView.bounds.origin
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.origin != beforeScroll, "the native clip view must actually scroll")
        #expect(presenter.panel === panel, "inner scrolling leaves the source card open")
        // Keep the source itself eligible across scales; the short-viewport test above scrolls
        // its source into view separately before testing the reduced visible-job count.
        window.setContentSize(NSSize(width: 500, height: 480))
        settle(host)
        let smaller = try #require(presenter.panel)
        #expect(available().contains(smaller.frame))
        controller.preferences.interfaceSize = .extraLarge
        settle(host)
        #expect(presenter.panel != nil, "changing interface size repositions an eligible open card")
        window.close()
        #expect(presenter.panel == nil)
    }

    @Test(arguments: InterfaceScale.all)
    func timelineTracksTheVisiblePlotWithoutTakingClicks(scale: InterfaceScale) throws {
        var server = TaskEvent(.jobStarted, at: 0, tab: "s", id: "server", text: "Preview")
        server.job = .shell; server.port = 3000
        var prompt = TaskEvent(.turnBegan, at: 0, tab: "s", id: "1", text: "Start the server")
        prompt.by = .prompt
        let events = [prompt, server, TaskEvent(.turnEnded, at: 60, tab: "s", id: "1"),
                      TaskEvent(.inputAsked, at: 60, tab: "s", id: "wait", text: "Continue?")]
        let hover = BackgroundCardHover(isOpen: true, tab: .timeline)
        let height = BackgroundCardView.height(rows: 2, scale: scale) + BackgroundCardView.tabsHeight(scale: scale)
        let panel = BackgroundCardPanel(contentRect: NSRect(x: 0, y: 0, width: scale(Size.sidebarMinWidth), height: height),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        func content(_ story: [TaskEvent]) -> AnyView {
            let card = BackgroundCard(jobs: [], hasHistory: true, timeline: TaskTimeline(story))
            return AnyView(BackgroundCardView(card: card, hover: hover, height: height)
                .environment(\.footerClock, FooterClock(now: Date(timeIntervalSince1970: 7200), calendar: .current)).interfaceScale(scale))
        }
        let host = BackgroundCardHostingView(rootView: content(events))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFront(nil)
        settle(host) { host.firstDescendant(TimelineTrackingView.self) != nil }
        let tracker = try #require(host.firstDescendant(TimelineTrackingView.self))
        let scroll = try #require(tracker.enclosingScrollView)
        tracker.updateTrackingAreas()
        #expect(tracker.trackingAreas.contains { $0.options.contains([.activeAlways, .mouseMoved, .mouseEnteredAndExited]) })
        #expect(tracker.hitTest(.zero) == nil && !panel.canBecomeKey)
        #expect(abs(scroll.contentView.bounds.height - scale(Size.chip)) < 1)
        let plot = try #require(tracker.plot)
        let gap = try #require(plot.breaks.first)
        let frame = panel.frame
        func move(_ x: CGFloat, _ y: CGFloat) throws -> TimelineChart.Hit? {
            let point = tracker.convert(NSPoint(x: x, y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
            tracker.mouseMoved(with: event)
            return tracker.selection?.wrappedValue
        }
        let middle = scale(Size.chip) / 2
        #expect(try move(0, middle) == .name(.input))
        let tick = try #require(plot.rows.first?.bars.first)
        #expect(try move(plot.leading + tick.x + tick.width / 2, middle) == .mark(tick))
        #expect(try move(plot.leading + scale(Space.base), middle) == nil)
        // Between bars the hit stays nil while the line follows the pointer.
        #expect(tracker.scrub?.wrappedValue?.x == plot.leading + scale(Space.base))
        #expect(try move(plot.leading + scale(Space.base) + 1, middle) == nil)
        #expect(tracker.scrub?.wrappedValue?.x == plot.leading + scale(Space.base) + 1)
        _ = try move(0, middle)
        #expect(tracker.scrub?.wrappedValue == nil, "no line over the names")
        #expect(try move(gap.rect.midX, middle) == .gap(gap.stretch))
        #expect(tracker.scrub?.wrappedValue == .init(x: gap.rect.midX, reading: .quiet(gap.stretch)))
        // A gap's left edge is the gap's for the line as for the hover.
        #expect(try move(gap.rect.minX, middle) == .gap(gap.stretch))
        #expect(tracker.scrub?.wrappedValue == .init(x: gap.rect.midX, reading: .quiet(gap.stretch)))
        let pitch = scale(Size.chip) + scale(Space.tight)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 3 * pitch))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(host)
        #expect(scroll.contentView.bounds.minY > 0 && tracker.selection?.wrappedValue == nil && tracker.scrub?.wrappedValue == nil)
        let y = 3 * pitch + middle
        let bar = try #require(plot.rows.last?.bars.first)
        #expect(try move(gap.rect.midX, y) == .mark(bar))
        #expect(try move(gap.rect.midX, y - middle + Hairline.thickness) == .gap(gap.stretch))
        let exit = try #require(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        tracker.mouseExited(with: exit)
        #expect(tracker.selection?.wrappedValue == nil && tracker.scrub?.wrappedValue == nil)
        #expect(try move(0, y) == .name(.servers))
        // A line held over the lanes goes with the data it was read from.
        _ = try move(plot.leading + scale(Space.base), y)
        #expect(tracker.scrub?.wrappedValue != nil)
        var ended = TaskEvent(.jobChanged, at: 7200, tab: "s", id: "server"); ended.state = .done
        host.rootView = content(events + [ended])
        settle(host)
        #expect(host.firstDescendant(TimelineTrackingView.self)?.selection?.wrappedValue == nil)
        #expect(host.firstDescendant(TimelineTrackingView.self)?.scrub?.wrappedValue == nil)
        // A line held over the lanes goes with the tab.
        let current = try #require(host.firstDescendant(TimelineTrackingView.self))
        let held = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: current.convert(NSPoint(x: plot.leading + scale(Space.base), y: y), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 2, clickCount: 0, pressure: 0))
        current.mouseMoved(with: held)
        #expect(current.scrub?.wrappedValue != nil)
        hover.select(.now)
        settle(host) { host.firstDescendant(TimelineTrackingView.self) == nil }
        hover.select(.timeline)
        settle(host) { host.firstDescendant(TimelineTrackingView.self) != nil }
        let reopened = try #require(host.firstDescendant(TimelineTrackingView.self))
        #expect(reopened.selection?.wrappedValue == nil && reopened.scrub?.wrappedValue == nil && panel.frame == frame)
    }

    /// From three rows only the lanes scroll: the axis and the bottom line stand under them, the footer's room apart.
    @Test(arguments: InterfaceScale.all)
    func aThreeRowTimelineScrollsOnlyItsLanes(scale: InterfaceScale) throws {
        var prompt = TaskEvent(.turnBegan, at: 0, tab: "s", id: "1", text: "Start the server")
        prompt.by = .prompt
        var server = TaskEvent(.jobStarted, at: 0, tab: "s", id: "server", text: "Preview")
        server.job = .shell; server.port = 3000
        let card = BackgroundCard(jobs: [], hasHistory: true, timeline: TaskTimeline([prompt, server]))
        let hover = BackgroundCardHover(isOpen: true, tab: .timeline)
        let height = BackgroundCardView.height(rows: 3, scale: scale) + BackgroundCardView.tabsHeight(scale: scale)
            + TaskTimelineView.footer(scale)
        #expect(BackgroundCardView.height(card, tab: .timeline, hover: hover, availableHeight: height, scale: scale) == height)
        let panel = BackgroundCardPanel(contentRect: NSRect(x: 0, y: 0, width: scale(Size.sidebarMinWidth), height: height),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let host = BackgroundCardHostingView(rootView: AnyView(BackgroundCardView(card: card, hover: hover, height: height)
            .environment(\.footerClock, FooterClock(now: Date(timeIntervalSince1970: 7200), calendar: .current)).interfaceScale(scale)))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFront(nil)
        settle(host) { host.firstDescendant(TimelineTrackingView.self) != nil }
        let tracker = try #require(host.firstDescendant(TimelineTrackingView.self))
        let scroll = try #require(tracker.enclosingScrollView)
        let plot = try #require(tracker.plot)
        #expect(abs(scroll.contentView.bounds.height - scale(Size.chip)) < 1, "one lane in view")
        #expect(abs(scroll.documentView!.frame.height - plot.height) < 1, "the axis is not in the scroll view")
        // The plot is as wide as the lanes inside the scroll view, whatever a legacy scroller ("Show scroll bars:
        // Always") takes from them: as the system draws it, and as a legacy one where the system overlays its scrollers.
        func right() -> CGFloat? { host.firstDescendant(TimelineTrackingView.self)?.plot.map { $0.leading + $0.width } }
        let edge = try #require(right())
        #expect(abs(edge - scroll.contentView.bounds.width) < 1)
        if scroll.scrollerStyle == .overlay {
            let overlay = scroll.contentView.bounds.width
            scroll.scrollerStyle = .legacy
            scroll.tile()
            settle(host) { right().map { abs($0 - scroll.contentView.bounds.width) < 1 } ?? false }
            let narrowed = try #require(right())
            #expect(scroll.contentView.bounds.width < overlay && abs(narrowed - scroll.contentView.bounds.width) < 1)
        }
    }

    @Test func oneRowHistoryLeavesRoomForLiveWorkAtTheBottom() async throws {
        let (controller, _, original) = try fixture(jobs: 0)
        defer { controller.shutdown() }
        let task = try #require(controller.state.tasks.last)
        controller.workspace.mutate { $0.tasks[$0.tasks.count - 1].windowId = "bottom" }
        var tab = SessionInfo.make("bottom-worker", window: "bottom", task: task.id, state: .idle)
        controller.history.start()
        await controller.history.settled()
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [original, tab], usage: .empty)))
        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 400, height: 360))
        defer { window.close() }
        settle(host) { host.firstDescendant(NSTableView.self) != nil }
        let table = try #require(host.firstDescendant(NSTableView.self))
        let list = try #require(table.enclosingScrollView)
        let viewport = try #require(host.firstDescendant(BackgroundCardViewport.Probe.self))
        table.scrollRowToVisible(table.numberOfRows - 1)
        settle(host)
        func anchor() throws -> BackgroundCardAnchor.Probe {
            try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        }
        let row = try anchor()
        let bottom = window.convertToScreen(viewport.convert(viewport.bounds, to: nil)).minY
        let mark = window.convertToScreen(row.convert(row.bounds, to: nil)).midY
        list.contentView.scroll(to: NSPoint(x: 0, y: list.contentView.bounds.minY - (mark - bottom) + Space.tight))
        list.reflectScrolledClipView(list.contentView)
        settle(host)
        let source = try anchor()
        let hover = try await open(source, in: host)
        let panel = try #require(source.presenter?.panel)
        let frame = panel.frame
        let one = BackgroundCardView.height(rows: 1, scale: .standard) + BackgroundCardView.tabsHeight(scale: .standard)
        let two = BackgroundCardView.height(rows: 2, scale: .standard) + BackgroundCardView.tabsHeight(scale: .standard)
        #expect(frame.height == one && hover.crossingGap != nil)
        hover.mark(false)
        hover.card(true)
        tab.work = [WorkItem(kind: .shell, text: "sleep 60", holdsTurn: false)]
        controller.live.handle(.sessionChanged(tab))
        settle(host) { source.presenter?.card?.jobs.count == 1 }
        #expect(panel.frame == frame)
        hover.select(.now)
        settle(host) { panel.frame.height == two }
        #expect(panel.frame.maxY == frame.maxY && panel.frame.height == two && panel.frame.minY >= bottom)
        hover.select(.history)
        settle(host) { panel.frame == frame }
        try await Task.sleep(for: BackgroundCardHover.closeDelay + .milliseconds(50))
        #expect(hover.isOpen && panel.frame == frame && source.presenter?.panel === panel)
    }

    @Test func aBottomSourceMovesTheCardUpWithoutCoveringItsMark() async throws {
        let (controller, _, original) = try fixture(jobs: 7)
        defer { controller.shutdown() }
        let task = try #require(controller.state.tasks.last)
        controller.workspace.mutate { $0.tasks[$0.tasks.count - 1].windowId = "bottom" }
        var tab = SessionInfo.make("bottom-worker", window: "bottom", task: task.id, state: .working)
        tab.work = original.work
        controller.live.handle(.sessionOpened(tab))
        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 400, height: 420))
        defer { window.close() }
        settle(host) { host.firstDescendant(NSTableView.self) != nil }
        let table = try #require(host.firstDescendant(NSTableView.self))
        table.scrollRowToVisible(table.numberOfRows - 1)
        settle(host) { host.descendants(BackgroundCardAnchor.Probe.self).contains { $0.source == .task(task.id) } }
        let anchor = try #require(host.descendants(BackgroundCardAnchor.Probe.self).first { $0.source == .task(task.id) })
        let presenter = try #require(anchor.presenter)
        try await open(anchor, in: host)
        let panel = try #require(presenter.panel)
        let viewport = try #require(host.firstDescendant(BackgroundCardViewport.Probe.self))
        let available = window.convertToScreen(viewport.convert(viewport.bounds, to: nil))
        let row = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        #expect(available.contains(panel.frame))
        #expect(panel.frame.maxX <= row.maxX - SidebarRowLayout.trailingSlot(.standard) - Space.tight)
        #expect(panel.frame.maxY > row.maxY)
        window.setContentSize(NSSize(width: 400, height: 450))
        settle(host)
        let resized = try #require(presenter.panel, "layout-induced clip movement must not dismiss the card")
        let resizedAvailable = window.convertToScreen(viewport.convert(viewport.bounds, to: nil))
        #expect(resizedAvailable.contains(resized.frame))
    }

    /// The disc's card opens "after the avatar": its leading edge at the avatar column's trailing edge plus
    /// `Space.tight`, so the disc stays in view, its top on the pill's as the work card's is, at every interface size.
    /// One card at a time: opening the disc's closes the trailing mark's, and the other way round.
    @Test(arguments: InterfaceSize.allCases)
    func theSignalCardOpensAfterTheAvatarAndReplacesTheWorkCard(size: InterfaceSize) async throws {
        let (controller, task, _) = try fixture()
        defer { controller.shutdown() }
        controller.preferences.interfaceSize = size
        let signal = Signal.project(name: "Reviews for me")
        controller.workspace.mutate { state in
            state.signals = [signal]
            state.tasks[0].signalOrigin = SignalOrigin(signal: signal.id, name: signal.name,
                                                       item: .request(remote: "git.example/shop/web", number: 7), startedAt: Date())
        }
        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 500, height: 600))
        defer { window.close() }
        settle(host) { host.descendants(BackgroundCardAnchor.Probe.self).contains { $0.kind == .signal } }
        let anchors = host.descendants(BackgroundCardAnchor.Probe.self).filter { $0.source == .task(task.id) }
        let jobs = try #require(anchors.first { $0.kind == .jobs }), disc = try #require(anchors.first { $0.kind == .signal })
        let presenter = try #require(disc.presenter)

        let jobsHover = try await open(jobs, in: host)
        let jobsPanel = try #require(presenter.panel)
        let discHover = try await open(disc, in: host)
        #expect(!jobsHover.isOpen && jobsPanel.parent == nil, "the disc's card replaces the work card")
        #expect(presenter.kind == .signal && presenter.card == nil)
        #expect(presenter.signalCard?.steps.last?.name == "Reviews for me")
        let panel = try #require(presenter.panel)
        let scale = size.scale
        let row = window.convertToScreen(disc.convert(disc.bounds, to: nil))
        // Within a point: the row's frame lands on half points at the large size.
        #expect(abs(panel.frame.minX - (row.minX + AvatarGroupView.columnWidth(scale) + scale(Space.tight))) <= 1,
                "after the avatar: \(panel.frame.minX) for a row at \(row.minX)")
        #expect(panel.frame.minX > row.minX + AvatarGroupView.discCentre(scale) + scale(Size.cornerBadge) / 2, "the disc stays in view")
        let viewport = try #require(host.firstDescendant(BackgroundCardViewport.Probe.self))
        let available = window.convertToScreen(viewport.convert(viewport.bounds, to: nil))
        #expect(abs(panel.frame.maxY - min(row.maxY + scale(Space.base), available.maxY)) <= 1,
                "its top on the pill's, inside the viewport: \(panel.frame) for \(row) in \(available)")
        #expect(abs(panel.frame.maxX - (row.maxX + SidebarRowLayout.trailingInset(scale))) <= 1, "to the pill's trailing edge")
        #expect(abs(panel.frame.height - SignalCardView.height(steps: 1, scale: scale)) <= 1)

        try await open(jobs, in: host)
        #expect(!discHover.isOpen && presenter.kind == .jobs, "the work card replaces the disc's")
        #expect(presenter.card != nil && presenter.signalCard == nil)
    }
}
