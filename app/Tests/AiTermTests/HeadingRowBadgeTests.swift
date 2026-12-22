import AppKit
import SwiftUI
import Foundation
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// What a project heading draws beside its name: right after it, the project's SSH connections (under Projects); on the
/// right, in order, the folded counts, the Jira badge, then the "+" under Projects or the status line's slot in the
/// Operator's section. The badge sits beside the "+" whatever the name, the counts directly left of it, and it holds its
/// place when the project folds. Where the parts land in points is the snapshots' proof: `FoldOnTap` combines
/// the row's children into one accessibility element, so they have no frames of their own to read.
@Suite struct HeadingRowBadgeTests {
    private static let site = URL(string: "https://example.atlassian.net")!
    private static let linked = [JiraProjectRef(id: "10001", key: "SHOP", name: "Storefront", siteURL: site),
                                 JiraProjectRef(id: "10002", key: "PAY", name: "Payments", siteURL: site)]
    private static let counts = [StatusCount(status: .working, count: 1), StatusCount(status: .needsInput, count: 1)]

    private static let tunnels = ["dev", "acc", "prd", "dr"].map { SSHConnection(id: UUID(), name: $0, host: "search-" + $0, auth: .config) }

    private func section(jira: [JiraProjectRef], ssh: [SSHConnection] = []) -> ProjectSection {
        ProjectSection(project: Project.make(name: "acme-storefront", jiraProjects: jira, sshConnections: ssh), tasks: [], terminals: [])
    }

    /// A heading as `HeadingValue` draws it: open, or folded with counts.
    private func heading(operator inOperator: Bool, jira: [JiraProjectRef], folded: Bool, finished: Int = 0,
                         ssh: [SSHConnection] = []) -> HeadingValue {
        let section = section(jira: jira, ssh: ssh)
        var value = inOperator ? HeadingValue(operatorSection: section) : HeadingValue(section)
        value.collapsed = folded
        value.counts = folded ? Self.counts : []
        value.finished = folded ? finished : 0
        return value
    }

    private func names(_ parts: [HeadingRow.Part]) -> [String] {
        parts.map {
            switch $0 {
            case .counts: "counts"
            case .connection(let connection): connection.name
            case .moreConnections(let rest): "+\(rest.count)"
            case .jira: "jira"
            case .add: "add"
            case .statusLineSlot: "slot"
            }
        }
    }

    @Test func aLinkedProjectUnderProjectsDrawsItsBadgeBesideThePlus() {
        let open = HeadingRow.trailingParts(of: heading(operator: false, jira: Self.linked, folded: false))
        #expect(names(open) == ["jira", "add"])
        let folded = HeadingRow.trailingParts(of: heading(operator: false, jira: Self.linked, folded: true))
        #expect(names(folded) == ["counts", "jira", "add"], "folding adds the counts left of the badge; the badge keeps its place")
    }

    @Test func theSameProjectInTheOperatorsSectionDrawsItsBadgeBeforeTheStatusLine() {
        let open = HeadingRow.trailingParts(of: heading(operator: true, jira: Self.linked, folded: false))
        #expect(names(open) == ["jira", "slot"])
        let folded = HeadingRow.trailingParts(of: heading(operator: true, jira: Self.linked, folded: true, finished: 1))
        #expect(names(folded) == ["counts", "jira", "slot"])
    }

    @Test func theBadgeIsTheProjectsOwnWithItsCountFollowingTheSetting() throws {
        let value = heading(operator: true, jira: Self.linked, folded: false)
        let shown = try #require(HeadingRow.trailingParts(of: value).first)
        #expect(shown == .jira(try #require(ProjectJiraBadge.badge(for: Project.make(jiraProjects: Self.linked)))))
        let bare = try #require(HeadingRow.trailingParts(of: value, showsJiraCount: false).first)
        guard case .jira(let badge) = bare else { Issue.record("expected the Jira badge first"); return }
        #expect(badge.label == nil)
        #expect(badge.items.count == 2)
    }

    @Test(arguments: [false, true]) func anUnlinkedProjectDrawsNoBadge(inOperator: Bool) {
        let end = inOperator ? "slot" : "add"
        #expect(names(HeadingRow.trailingParts(of: heading(operator: inOperator, jira: [], folded: false))) == [end])
        #expect(names(HeadingRow.trailingParts(of: heading(operator: inOperator, jira: [], folded: true))) == ["counts", end])
    }

    @Test func aFoldedHeadingWithNothingToCountDrawsNoCounts() {
        var value = heading(operator: false, jira: Self.linked, folded: true)
        value.counts = []
        #expect(names(HeadingRow.trailingParts(of: value)) == ["jira", "add"])
        value.finished = 2
        #expect(names(HeadingRow.trailingParts(of: value)) == ["counts", "jira", "add"], "finished tasks alone still draw their chip")
    }

    /// A project's tunnels follow its name, so the right holds only what reports on its work: the counts stand directly
    /// left of the Jira badge, open or folded, however many tunnels the project has.
    @Test func theTunnelsFollowTheNameAndTheCountsStandBesideTheBadge() {
        let folded = heading(operator: false, jira: Self.linked, folded: true, ssh: Array(Self.tunnels.prefix(2)))
        #expect(names(HeadingRow.connectionParts(of: folded)) == ["dev", "acc"])
        #expect(names(HeadingRow.trailingParts(of: folded)) == ["counts", "jira", "add"])
        let open = heading(operator: false, jira: Self.linked, folded: false, ssh: Array(Self.tunnels.prefix(2)))
        #expect(names(HeadingRow.trailingParts(of: open)) == ["jira", "add"])
    }

    /// Past three, the rest go behind one `+n`; a narrow heading shows fewer, down to none, and `+n` holds the rest. The
    /// connections keep their saved order.
    @Test func pastTheShownTunnelsTheRestGoBehindAPlusChip() {
        let value = heading(operator: false, jira: [], folded: false, ssh: Self.tunnels)
        #expect(names(HeadingRow.connectionParts(of: value)) == ["dev", "acc", "prd", "+1"])
        #expect(names(HeadingRow.connectionParts(of: value, shown: 1)) == ["dev", "+3"])
        #expect(names(HeadingRow.connectionParts(of: value, shown: 0)) == ["+4"])
        let three = heading(operator: false, jira: [], folded: false, ssh: Array(Self.tunnels.prefix(3)))
        #expect(names(HeadingRow.connectionParts(of: three)) == ["dev", "acc", "prd"])
        #expect(names(HeadingRow.connectionParts(of: three, shown: 2)) == ["dev", "acc", "+1"])
    }

    /// A narrow heading keeps enough of its name to tell it by before a tunnel goes behind `+n`: a short name whole, a
    /// long one down to `Size.headingNameMinimum`, at every size.
    @Test(arguments: InterfaceScale.all)
    @MainActor func theNameKeepsAFloorBeforeTheTunnelsFold(scale: InterfaceScale) {
        let floor = scale(Size.headingNameMinimum)
        #expect(HeaderTitle.minimumWidth(of: "acme-storefront", scale: scale) == floor)
        let short = HeaderTitle.minimumWidth(of: "ui", scale: scale)
        #expect(short < floor && short > 0, "a short name keeps its own width, \(short) pt")
        #expect(HeaderTitle.minimumWidth(of: "", scale: scale) == 0)
    }

    /// The Operator's section draws no tunnels: they are switched under Projects.
    @Test func theOperatorsSectionDrawsNoTunnels() {
        let value = heading(operator: true, jira: Self.linked, folded: true, ssh: Self.tunnels)
        #expect(HeadingRow.connectionParts(of: value).isEmpty)
        #expect(names(HeadingRow.trailingParts(of: value)) == ["counts", "jira", "slot"])
    }

    /// A failed connection behind `+n` keeps its reason in the chip's tooltip, its menu item and VoiceOver; the others
    /// are named as they are.
    @Test func aFailureBehindThePlusChipKeepsItsReason() {
        let rest = Array(Self.tunnels.suffix(2))
        let more = HeadingRow.moreConnections(rest, states: [rest[0].id: .failed("Permission denied (publickey)."), rest[1].id: .on])
        #expect(more.help == "More SSH connections\nprd failed: Permission denied (publickey).")
        #expect(more.spoken == "2 more SSH connections, 1 failed")
        #expect(more.items == ["prd (failed)", "dr"])
        let quiet = HeadingRow.moreConnections(rest, states: [:])
        #expect(quiet.help == "More SSH connections" && quiet.spoken == "2 more SSH connections" && quiet.items == ["prd", "dr"])
    }

    /// A tunnel's words sit on the name's baseline in every state: the 13 pt name and the 10 pt chip beside it, each
    /// centred on its own box, left the chip's words 1.5 pt high; and a connecting tunnel's turning ring is an AppKit
    /// view whose own baseline the chip took for its words' until the mark stopped offering one. The ring turns here as
    /// it does in the app, not held still as in the snapshots. Both words have no descenders and end in a round letter,
    /// so the lowest row of the name and of the chip's last letter, clear of its mark, is each one's baseline.
    @MainActor @Test(arguments: [TunnelState.off, .connecting, .on, .failed("Permission denied (publickey).")], InterfaceScale.all)
    func aTunnelsWordsSitOnTheNamesBaseline(state: TunnelState, scale: InterfaceScale) throws {
        let controller = AppController(preferences: InterfacePreferences.scratch())
        defer { controller.shutdown() }
        let connection = Self.tunnels[1]
        func drawn(_ ssh: [SSHConnection]) throws -> NSBitmapImageRep {
            var value = heading(operator: false, jira: [], folded: false, ssh: ssh)
            value.title = "acme"
            if case .project(let project, _, _) = value.kind { controller.tunnels.seedSnapshotState(state, of: connection.id, in: project.id) }
            let width: CGFloat = 320
            let view = HeadingRow(value: value, controller: controller).interfaceScale(scale)
                .frame(width: width).background(Palette.sidebar).surface(.sidebar)
            let host = testHost(view, size: CGSize(width: width, height: scale(Size.projectRow)),
                                appearance: NSAppearance(named: .darkAqua))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
        func ink(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) -> (max: CGFloat, min: CGFloat) {
            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return (0, 0) }
            return (max(c.redComponent, c.greenComponent, c.blueComponent), min(c.redComponent, c.greenComponent, c.blueComponent))
        }
        func points(_ bitmap: NSBitmapImageRep, _ xs: Range<Int>) -> [(Int, Int)] {
            xs.flatMap { x in (0..<bitmap.pixelsHigh).map { (x, $0) } }
        }
        // The name alone: its white ink, which the orange mark before it is not, bounds the chip's search.
        let alone = try drawn([])
        let named = points(alone, 0..<alone.pixelsWide).filter { ink(alone, $0.0, $0.1).min > 0.6 }
        let nameEnd = try #require(named.map(\.0).max())
        let bitmap = try drawn([connection])
        let nameBase = try #require(points(bitmap, 0..<nameEnd + 1).filter { ink(bitmap, $0.0, $0.1).min > 0.6 }.map(\.1).max())
        #expect(nameBase == named.map(\.1).max(), "at ×\(scale.factor) the name stays where it is with no tunnels")
        // The chip: the ink between the name and the row's last quarter, where nothing else is drawn, at half its peak over the
        // ground (above a boxed chip's wash), as the name's threshold is about half its own; then its last letter.
        let ground = ink(bitmap, 0, 0).max
        let region = points(bitmap, nameEnd + 2..<bitmap.pixelsWide * 3 / 4)
        let peak = try #require(region.map { ink(bitmap, $0.0, $0.1).max }.max())
        #expect(peak > ground + 0.1, "the tunnel is drawn after the name")
        let chip = region.filter { ink(bitmap, $0.0, $0.1).max > (ground + peak) / 2 }
        let chipEnd = try #require(chip.map(\.0).max())
        // About one 10 pt letter, in pixels.
        let letter = Int(ceil(scale(5) * CGFloat(bitmap.pixelsWide) / bitmap.size.width))
        let chipBase = try #require(chip.filter { $0.0 > chipEnd - letter }.map(\.1).max())
        #expect(abs(chipBase - nameBase) <= 1,
                "\(state) at ×\(scale.factor): the name's baseline is at \(nameBase) px, the tunnel's at \(chipBase)")
    }

    /// At the narrowest sidebar, a folded heading with a chip for every status, the Jira count on and a tunnel on has no
    /// room for the name's floor even with the tunnel behind `+1`: the name cuts past its floor and the heading still fits
    /// the List's row, at every size. Open with long tunnel names, it fits too. (Add the finished chip and at ×1.15 the
    /// `+1` alone takes the row 3.5 pt past its edge with an empty name; the full chip that stood there before went further.)
    @MainActor @Test(arguments: InterfaceScale.all)
    func aFullHeadingStillFitsTheNarrowestRow(scale: InterfaceScale) {
        let preferences = InterfacePreferences.scratch()
        preferences.badgeDetails.jiraProject = true
        let controller = AppController(preferences: preferences)
        defer { controller.shutdown() }
        let long = ["staging-eu-west", "production-eu-west", "disaster-recovery"]
            .map { SSHConnection(id: UUID(), name: $0, host: "search-" + $0, auth: .config) }
        var full = heading(operator: false, jira: Self.linked, folded: true, ssh: [Self.tunnels[0]])
        full.title = "acme-storefront-platform"
        full.counts = [TaskStatus.idle, .working, .needsInput, .waiting, .done].map { StatusCount(status: $0, count: 2) }
        let open = heading(operator: false, jira: Self.linked, folded: false, ssh: long)
        for (value, connection) in [(full, Self.tunnels[0]), (open, long[1])] {
            if case .project(let project, _, _) = value.kind {
                controller.tunnels.seedSnapshotState(.on, of: connection.id, in: project.id)
            }
        }
        let row = scale(Size.sidebarMinWidth) - 2 * scale(Space.inset)
        for value in [full, open] {
            let size = NSHostingController(rootView: HeadingRow(value: value, controller: controller).interfaceScale(scale))
                .sizeThatFits(in: CGSize(width: row, height: 200))
            #expect(size.width <= row + 0.5, "\(value.title) at ×\(scale.factor) is \(size.width) pt in a \(row) pt row")
        }
    }
}
