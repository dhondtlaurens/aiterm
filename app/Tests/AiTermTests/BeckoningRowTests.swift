import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTermTestSupport
@testable import AiTerm

/// Where a ring that waits on you glows (proposal "A pulse on the rings that wait on you", picked 3 Dec 2026: rows
/// only): on a task's and a terminal's row in the sidebar, and not on a folded project's count chip. Hosted in the
/// real sidebar, so the rows sit in the list's cells as they do in the app. The sidebar reads the system's Reduce
/// Motion, which SwiftUI does not let a test set, and under it no ring glows: on a Mac with Reduce Motion on the
/// suite is skipped, and `StatusMarkTests` proves that case.
@MainActor
@Suite(.serialized, .disabled(if: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                              "the system's Reduce Motion is on, so the sidebar draws no glow"))
struct BeckoningRowTests {
    @MainActor private struct Sidebar {
        let host: NSView
        let window: NSWindow
        let task: TaskItem
        let folded: Project
    }

    /// Two projects: "Open" with a done task and a terminal asking for input, "Folded" folded over a done task of
    /// its own, which only its count chip shows.
    private func hostedSidebar() throws -> Sidebar {
        let controller = AppController(preferences: .scratch())
        try controller.workspace.load()
        let open = Project.make(name: "Open", path: "/open", addedAt: Date())
        var folded = Project.make(name: "Folded", path: "/folded", addedAt: Date())
        folded.collapsed = true
        let task = TaskItem.make(project: open.id, title: "Read me", branch: "feat/read", worktreePath: "/wt-open",
                                 model: "sonnet", createdAt: Date())
        let hidden = TaskItem.make(project: folded.id, title: "Hidden", branch: "feat/hidden", worktreePath: "/wt-folded",
                                   model: "sonnet", createdAt: Date())
        let terminal = TerminalItem(id: UUID(), projectId: open.id, name: "Shell", windowId: "wT", createdAt: Date())
        controller.workspace.mutate { state in
            state.items = [.project(open), .project(folded)]
            state.tasks = [task, hidden]
            state.terminals = [terminal]
        }
        controller.live.sessions = [SessionInfo.make("a", window: "w1", task: task.id, state: .done),
                                    SessionInfo.make("b", window: "w2", task: hidden.id, state: .done),
                                    SessionInfo.make("c", window: "wT", project: open.id, state: .needsInput)]

        let host = testHost(SidebarView(controller: controller), size: CGSize(width: 340, height: 500))
        let window = testWindow(hosting: host, styleMask: [.titled])
        settle(host, describing: "the open project's two rows to glow") { host.descendants(GlowingRingView.self).count == 2 }
        settle(host, for: 0.2)
        return Sidebar(host: host, window: window, task: task, folded: folded)
    }

    /// The open project's done task and its terminal asking for input glow; the folded project's done chip does not:
    /// exactly two glowing rings, one in each ink.
    @Test func aRowsRingGlowsAndAFoldedProjectsChipDoesNot() throws {
        let sidebar = try hostedSidebar(); defer { sidebar.window.orderOut(nil) }
        settle(sidebar.host, for: 0.3)
        let glows = sidebar.host.descendants(GlowingRingView.self)
        #expect(glows.count == 2, "\(glows.count) glowing rings")
        let inks = Set(glows.compactMap { $0.ring.strokeColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB) }
            .map { $0.redComponent > $0.blueComponent ? "amber" : "blue" })
        #expect(inks == ["amber", "blue"])
    }

    /// The native glow is not clipped by the row it sits in: held at its peak (the animation removed and the model
    /// opacity whole, since a capture draws model values), the pixels just past the mark's box carry its ink.
    @Test func aRowsGlowReachesPastItsMarkUnclipped() throws {
        let sidebar = try hostedSidebar(); defer { sidebar.window.orderOut(nil) }
        let glows = sidebar.host.descendants(GlowingRingView.self)
        let blue = try #require(glows.first { view in
            view.ring.strokeColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB).map { $0.blueComponent > $0.redComponent } ?? false
        })
        CATransaction.begin(); CATransaction.setDisableActions(true)
        blue.ring.removeAnimation(forKey: GlowingRingView.glowKey)
        blue.ring.shadowOpacity = 1
        CATransaction.commit()
        settle(sidebar.host, for: 0.05)

        // A strip across the mark's middle, from a glow's reach before the box to a glow's reach after it.
        let box = blue.convert(blue.bounds, to: sidebar.host)
        let reach = RingGeometry.glowRadius(box.width)
        let strip = NSRect(x: box.minX - reach, y: box.midY - 1, width: box.width + 2 * reach, height: 2)
        let bitmap = try #require(sidebar.host.bitmapImageRepForCachingDisplay(in: strip))
        sidebar.host.cacheDisplay(in: strip, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / strip.width
        // Just past the box's edge on either side: half a point out, well inside the glow's reach.
        let before = Int((reach - 0.5) * scale), after = Int((reach + box.width + 0.5) * scale)
        for x in [before, after] {
            let pixel = try #require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            #expect(pixel.blueComponent - pixel.redComponent > 0.04,
                    "no blue glow \(x == before ? "before" : "after") the mark: \(pixel)")
        }
    }
}
