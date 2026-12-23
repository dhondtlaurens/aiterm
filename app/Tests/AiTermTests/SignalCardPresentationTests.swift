import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// The signals disc's card: a native panel over the sidebar, never part of its layout.
@MainActor struct SignalCardPresentationTests {
    /// Tasks a signal started, `count` of them, in a hosted sidebar.
    private func sidebar(tasks count: Int = 2, size: InterfaceSize = .standard, frame: CGSize = CGSize(width: 500, height: 600)) throws
        -> (controller: AppController, tasks: [TaskItem], host: NSView, window: NSWindow) {
        let controller = AppController(preferences: .scratch(), activateIterm: {})
        try controller.workspace.load()
        controller.preferences.interfaceSize = size
        let project = Project.make(name: "Repo"), signal = Signal.project(name: "Reviews for me")
        let tasks = (0..<count).map { index in
            var task = TaskItem.make(project: project.id, title: "Task \(index)", windowId: "w\(index)")
            task.signalOrigin = SignalOrigin(signal: signal.id, name: signal.name,
                                             item: .request(remote: "git.example/shop/web", number: index), startedAt: Date())
            return task
        }
        controller.workspace.mutate { state in state.append(project: project); state.signals = [signal]; state.tasks = tasks }
        let (host, window) = HostedSidebar.make(controller, size: frame)
        settle(host) { !host.descendants(SignalCardAnchor.Probe.self).isEmpty }
        return (controller, tasks, host, window)
    }

    private func anchor(_ task: TaskItem, in host: NSView) throws -> SignalCardAnchor.Probe {
        try #require(host.descendants(SignalCardAnchor.Probe.self).first { $0.source == .task(task.id) })
    }

    /// Through the state the real row installs, its production delay included.
    @discardableResult private func open(_ anchor: SignalCardAnchor.Probe, in host: NSView) async throws -> SignalCardHover {
        let hover = try #require(anchor.hover), previous = anchor.presenter?.panel
        hover.mark(true)
        await eventually(describing: "the disc's hover opening its native card") {
            hover.isOpen && anchor.presenter?.panel != nil && anchor.presenter?.panel !== previous
        }
        settle(host)
        return hover
    }

    private func crossing(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

    /// It opens after the avatar: its leading edge at the avatar column's trailing edge plus `Space.tight`, so the disc
    /// stays in view, its top on the pill's, at every interface size.
    @Test(arguments: InterfaceSize.allCases)
    func theSignalCardOpensAfterTheAvatar(size: InterfaceSize) async throws {
        let (controller, tasks, host, window) = try sidebar(size: size)
        defer { window.close(); controller.shutdown() }
        let disc = try anchor(tasks[0], in: host)
        try await open(disc, in: host)
        let presenter = try #require(disc.presenter), panel = try #require(presenter.panel), scale = size.scale
        #expect(presenter.signalCard?.steps.last?.name == "Reviews for me")
        let row = window.convertToScreen(disc.convert(disc.bounds, to: nil))
        // Within a point: the row's frame lands on half points at the large size.
        #expect(abs(panel.frame.minX - (row.minX + AvatarGroupView.columnWidth(scale) + scale(Space.tight))) <= 1,
                "after the avatar: \(panel.frame.minX) for a row at \(row.minX)")
        #expect(panel.frame.minX > row.minX + AvatarGroupView.discCentre(scale) + scale(Size.cornerBadge) / 2, "the disc stays in view")
        let viewport = try #require(host.firstDescendant(SidebarListProbe.Probe.self))
        let available = window.convertToScreen(viewport.convert(viewport.bounds, to: nil))
        #expect(abs(panel.frame.maxY - min(row.maxY + scale(Space.base), available.maxY)) <= 1,
                "its top on the pill's, inside the viewport: \(panel.frame) for \(row) in \(available)")
        #expect(abs(panel.frame.maxX - (row.maxX + SidebarRowLayout.trailingInset(scale))) <= 1, "to the pill's trailing edge")
        #expect(abs(panel.frame.height - SignalCardView.height(steps: 1, scale: scale)) <= 1)
        window.close()
        #expect(presenter.panel == nil)
    }

    @Test func itIsANonactivatingChildWindowThatThePointerHoldsOpen() async throws {
        let (controller, tasks, host, window) = try sidebar()
        defer { window.close(); controller.shutdown() }
        let disc = try anchor(tasks[0], in: host), hover = try await open(disc, in: host)
        let presenter = try #require(disc.presenter), panel = try #require(presenter.panel)
        #expect(panel.parent === window && panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isOpaque && panel.hasShadow)
        let content = try #require(panel.contentView as? FloatingCardHostingView)
        content.updateTrackingAreas()
        #expect(content.trackingAreas.contains { $0.options.contains(.activeAlways) })
        content.mouseEntered(with: try crossing(.mouseEntered))
        hover.mark(false)
        try await Task.sleep(for: SignalCardHover.closeDelay + .milliseconds(50))
        #expect(hover.isOpen)
        content.mouseExited(with: try crossing(.mouseExited))
        await eventually { !hover.isOpen }
        settle(host) { presenter.panel == nil }
        #expect(presenter.panel == nil)
    }

    /// One at a time, and an event the retired panel had queued cannot close the new one's.
    @Test func anotherDiscsCardReplacesIt() async throws {
        let (controller, tasks, host, window) = try sidebar()
        defer { window.close(); controller.shutdown() }
        let first = try anchor(tasks[0], in: host), second = try anchor(tasks[1], in: host)
        let old = try await open(first, in: host), presenter = try #require(first.presenter)
        let oldPanel = try #require(presenter.panel), oldContent = try #require(oldPanel.contentView as? FloatingCardHostingView)
        let next = try await open(second, in: host)
        #expect(!old.isOpen && oldPanel.parent == nil && oldPanel.contentView == nil)
        oldContent.mouseExited(with: try crossing(.mouseExited))
        try await Task.sleep(for: SignalCardHover.closeDelay + .milliseconds(50))
        #expect(next.isOpen)
        controller.workspace.mutate { $0.tasks.removeAll { $0.id == tasks[1].id } }
        settle(host) { presenter.panel == nil }
        #expect(presenter.panel == nil)
    }

    @Test func scrollingTheListClosesIt() async throws {
        let (controller, tasks, host, window) = try sidebar(tasks: 14, frame: CGSize(width: 400, height: 420))
        defer { window.close(); controller.shutdown() }
        let disc = try anchor(tasks[0], in: host)
        try await open(disc, in: host)
        let presenter = try #require(disc.presenter), table = try #require(host.firstDescendant(NSTableView.self))
        table.scrollRowToVisible(table.numberOfRows - 1)
        settle(host) { presenter.panel == nil }
        #expect(presenter.panel == nil)
    }
}
