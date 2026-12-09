import AppKit
import SwiftUI
import AiTermUI
import Testing
@testable import AiTermTestSupport
@testable import AiTermCore
@testable import AiTerm

/// A failed SSH tunnel's reason, on the hover chip its heading's badge raises. The sidebar is a native list whose row
/// views clip 4 pt past each row's pill (`StatusLineSeamTests`), so a chip raised above a 28 pt heading lost its upper
/// half there. On the badge's own line it stays inside the pill, over the heading's later parts. Only a hosted list's
/// pixels say so: the stacked snapshots draw no row views and clip nothing.
@MainActor
struct TunnelHoverChipTests {
    private struct Capture {
        let bitmap: NSBitmapImageRep
        /// Pixels per point.
        let scale: CGFloat
        /// The heading's row, in the host's top-down points.
        let row: CGRect

        func differs(from other: Capture, _ x: Int, _ y: Int) -> Bool {
            guard let b = other.bitmap.colorAt(x: x, y: y) else { return false }
            return differs(from: b, x, y)
        }
        func differs(from color: NSColor, _ x: Int, _ y: Int) -> Bool {
            guard let a = bitmap.colorAt(x: x, y: y) else { return false }
            return abs(a.redComponent - color.redComponent) + abs(a.greenComponent - color.greenComponent)
                + abs(a.blueComponent - color.blueComponent) > 0.03
        }
        func color(_ x: Int, _ y: Int) -> NSColor? { bitmap.colorAt(x: x, y: y) }
        var band: Range<Int> { Int(row.minY * scale)..<Int(row.maxY * scale) }
    }

    private static let reason = "ssh ended without saying why it stopped, after the remote host closed the connection"

    /// The sidebar at `size`: a project, the "Frontend" divider, then frontend's heading, last, its `dev` tunnel off and
    /// `prd` failed with a reason too long for the heading; linked to Jira when `jira`, its `prd` hovered when `hovered`.
    private func capture(size: InterfaceSize, hovered: Bool, jira: Bool) throws -> (Capture, NSWindow) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        let dev = SSHConnection(id: UUID(), name: "Dev", host: "search-dev", auth: .config)
        let prd = SSHConnection(id: UUID(), name: "Prd", host: "search-prd", auth: .config)
        let site = URL(string: "https://example.atlassian.net")!
        let linked = jira ? [JiraProjectRef(id: "10001", key: "SHOP", name: "Storefront", siteURL: site)] : []
        let other = Project.make(name: "aiterm", path: "/aiterm", addedAt: Date())
        let frontend = Project.make(name: "frontend", path: "/frontend", jiraProjects: linked, sshConnections: [dev, prd])
        controller.workspace.mutate { state in
            state.items = [.project(other), .divider(SidebarDivider(id: UUID(), name: "Frontend")), .project(frontend)]
        }
        controller.tunnels.seedSnapshotState(.failed(Self.reason), of: prd.id, in: frontend.id)
        controller.focus.browse(nil)
        controller.preferences.interfaceSize = size

        let sidebar = SidebarView(controller: controller).environment(\.seededHover, hovered ? SeededHover(tunnel: prd.id) : nil)
        let host = testHost(sidebar, size: CGSize(width: size.scale(340), height: size.scale(400)))
        let window = testWindow(contentRect: host.frame, styleMask: [.titled])
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        settle(host) { host.firstDescendant(NSTableView.self)?.numberOfRows ?? 0 >= 4 }
        settle(host, for: 0.1)

        let table = try #require(host.firstDescendant(NSTableView.self))
        let row = host.convert(table.rect(ofRow: table.numberOfRows - 1), from: table)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return (Capture(bitmap: bitmap, scale: CGFloat(bitmap.pixelsWide) / host.bounds.width, row: row), window)
    }

    /// Hovered, the chip is whole: `Size.chip` tall, inside the heading's pill, centred on the failed badge, in a column
    /// where only the chip paints (past the badges, before the Jira badge).
    @Test(arguments: [InterfaceSize.standard, .large, .extraLarge])
    func theChipIsWholeOnTheBadgesLine(size: InterfaceSize) throws {
        let (rest, restWindow) = try capture(size: size, hovered: false, jira: true); defer { restWindow.orderOut(nil) }
        let (hover, hoverWindow) = try capture(size: size, hovered: true, jira: true); defer { hoverWindow.orderOut(nil) }
        let s = rest.scale, band = rest.band
        // The pill: the row less the list's 4 pt above and below it, which does not scale.
        let pill = rest.row.insetBy(dx: 0, dy: Space.tight)

        // The failed badge's ring, amber, at rest: its centre is the badge's.
        let amber = band.flatMap { y in (0..<rest.bitmap.pixelsWide).compactMap { x -> (Int, Int)? in
            guard let c = rest.color(x, y)?.usingColorSpace(.sRGB) else { return nil }
            return c.redComponent > 0.8 && (0.4...0.75).contains(c.greenComponent) && c.blueComponent < 0.4 ? (x, y) : nil
        } }
        let ringTop = try #require(amber.map(\.1).min(), "at \(size) no failed ring on the heading")
        let ringBottom = try #require(amber.map(\.1).max())
        let ringRight = try #require(amber.map(\.0).max())
        let badgeCentre = CGFloat(ringTop + ringBottom + 1) / 2 / s

        // Columns past the ring where the row is the sidebar's ground at rest and the hover paints: only the chip.
        let ground = try #require(rest.color(1, (band.lowerBound + band.upperBound) / 2))
        let columns = (ringRight..<rest.bitmap.pixelsWide).filter { x in
            band.allSatisfy { !rest.differs(from: ground, x, $0) } && band.contains { hover.differs(from: rest, x, $0) }
        }
        let x = try #require(columns.dropFirst(columns.count / 2).first, "at \(size) no column where only the chip paints")
        let painted = band.filter { hover.differs(from: rest, x, $0) }
        let top = CGFloat(try #require(painted.first)) / s, bottom = CGFloat(try #require(painted.last) + 1) / s

        let chip = size.scale(Size.chip)
        #expect(abs((bottom - top) - chip) <= 1, "at \(size) the chip paints \(bottom - top) pt of its \(chip) pt")
        #expect(top >= pill.minY - 0.5 && bottom <= pill.maxY + 0.5, "at \(size) the chip spans \(top)–\(bottom), the pill \(pill.minY)–\(pill.maxY)")
        #expect(abs((top + bottom) / 2 - badgeCentre) <= 1, "at \(size) the chip centres on \((top + bottom) / 2), the badge on \(badgeCentre)")
    }

    /// Hovered, the chip draws over the heading's later parts: with the Jira badge under it, the row is the row without
    /// one.
    @Test(arguments: [InterfaceSize.standard, .large, .extraLarge])
    func theChipCoversTheHeadingsLaterParts(size: InterfaceSize) throws {
        let (linked, linkedWindow) = try capture(size: size, hovered: true, jira: true); defer { linkedWindow.orderOut(nil) }
        let (bare, bareWindow) = try capture(size: size, hovered: true, jira: false); defer { bareWindow.orderOut(nil) }
        let band = linked.band
        let showing = (0..<linked.bitmap.pixelsWide).filter { x in band.contains { linked.differs(from: bare, x, $0) } }
        #expect(showing.isEmpty, "at \(size) the Jira badge shows through the chip in \(showing.count) pixel columns")
    }

}
