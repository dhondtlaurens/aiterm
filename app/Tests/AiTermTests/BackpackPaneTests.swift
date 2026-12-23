import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// Backpack Mode beside the sidebar: closing it cancels a connect, as long as there is one to cancel, and it is kept, and
/// closes on its own, whether it is shown or not.
@MainActor @Suite(.serialized, .blocking) struct BackpackPaneTests {
    @MainActor private struct Opened {
        let fixture: RaceFixture
        let fake: FakeBackpack
        let model: BackpackSheetModel
        let pane: PaneWindow
        let window: NSWindow
        var controller: AppController { fixture.controller }
        var panes: PaneCoordinator { fixture.controller.panes }

        func end() async {
            panes.close(.backpack)
            await controller.backpack.turnOff()
            window.orderOut(nil)
            controller.shutdown()
            fixture.cleanUp()
        }
    }

    private func open(_ fake: FakeBackpack = FakeBackpack()) async throws -> Opened {
        let fixture = try await RaceFixture(backpackPorts: fake.ports)
        let controller = fixture.controller
        controller.backpack.network = "Phone"
        let pane = PaneWindow(controller: controller) {
            testWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.titled])
        }
        controller.focus.pane = pane
        controller.toggleBackpack()
        let model = try #require(controller.panes.backpack), window = try #require(pane.window)
        settle(try #require(window.contentView))
        // The form's own load: a second one returns at once.
        await eventually(describing: "the first scan") { model.network == "Phone" }
        return Opened(fixture: fixture, fake: fake, model: model, pane: pane, window: window)
    }

    private func press(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        _ = window.performKeyEquivalent(with: try #require(keyDown(characters, code: code, modifiers: modifiers, in: window)))
    }

    /// The hotspot is out of range from here on: a connect waits and tries again.
    private func connectInVain(_ opened: Opened) async {
        opened.fake.wifi.inRange = ["Home"]; opened.fake.wifi.failingJoins = ["Phone"]
        opened.model.connect()
        await eventually { opened.controller.backpack.busy }
    }

    // -- closing it --------------------------------------------------------------------------
    @Test func escapeStopsTheRetriesAndClosesIt() async throws {
        let opened = try await open()
        await connectInVain(opened)
        try press("\u{1b}", 53, in: opened.window)
        await eventually(describing: "the pane to close") { opened.panes.backpack == nil }
        #expect(opened.controller.focus.selection != .list(.backpack))
        await eventually(describing: "the retries to stop") { !opened.controller.backpack.busy }
        #expect(!opened.controller.backpack.isOn)
        await opened.end()
    }

    /// Safe to close the lid: Done, and File › Close, leave the mode on.
    @Test(arguments: [false, true]) func closingItOnceSafeLeavesTheModeOn(done: Bool) async throws {
        let opened = try await open()
        opened.model.connect()
        await eventually { opened.model.isSafe && !opened.model.isConnecting }
        settle(try #require(opened.window.contentView))
        if done { try press("\r", 36, .command, in: opened.window) } else { opened.panes.close(.backpack) }
        await eventually(describing: "the pane to close") { opened.panes.backpack == nil }
        await Task.yield()
        #expect(opened.controller.backpack.isOn && !opened.controller.backpack.busy)
        await opened.end()
    }

    // -- behind another row ------------------------------------------------------------------
    /// Another row chosen: the connect goes on, and ⌘B brings the same form back rather than turning anything off.
    @Test func aConnectGoesOnBehindAnotherRowAndIsBroughtBack() async throws {
        let opened = try await open()
        await connectInVain(opened)
        let draft = try await opened.fixture.openDraft()
        #expect(opened.controller.focus.selection == .draft(draft.id))
        #expect(opened.controller.backpack.busy && opened.panes.backpack === opened.model)
        opened.controller.toggleBackpack()
        #expect(opened.controller.focus.selection == .list(.backpack))
        #expect(opened.panes.backpack === opened.model && opened.controller.backpack.busy)
        await opened.end()
    }

    /// Turned off by hand behind another row: the form goes, and the row in front stays there.
    @Test func turnedOffBehindAnotherRowItGoesAndLeavesTheRowInFront() async throws {
        let opened = try await open()
        opened.model.connect()
        await eventually { opened.model.isSafe && !opened.model.isConnecting }
        let draft = try await opened.fixture.openDraft()
        opened.controller.toggleBackpack()
        await eventually(describing: "the form to go") { opened.panes.backpack == nil }
        #expect(!opened.controller.backpack.isOn)
        #expect(opened.controller.focus.selection == .draft(draft.id))
        await opened.end()
    }

    /// The lid closes while another row is in front: watched all the same.
    @Test func theLidClosesItBehindAnotherRow() async throws {
        let opened = try await open()
        let draft = try await opened.fixture.openDraft()
        // The watch reads an open lid before it can close.
        try await Task.sleep(for: .milliseconds(50))
        opened.fake.lidSensor.closed = true
        await eventually(describing: "the form to go") { opened.panes.backpack == nil }
        #expect(opened.controller.focus.selection == .draft(draft.id))
        await opened.end()
    }

    /// Coming back reads nothing again: what was chosen and typed stands, and the first scan waits its turn.
    @Test func comingBackKeepsWhatWasEnteredAndScansNothing() async throws {
        let opened = try await open()
        opened.model.choose("Home")
        opened.model.password = "typed"
        _ = try await opened.fixture.openDraft()
        opened.fake.wifi.inRange = ["Phone"]
        opened.controller.toggleBackpack()
        settle(try #require(opened.window.contentView))
        await opened.model.load()
        #expect(opened.model.network == "Home" && opened.model.password == "typed")
        #expect(opened.model.choices == [nil, "Phone", "Home"], "as the first scan saw it")
        await opened.end()
    }

    /// Not behind a sheet, as Settings.
    @Test func itDoesNotOpenBehindASheet() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        fixture.controller.sheets.presentNewDivider()
        fixture.controller.toggleBackpack()
        #expect(fixture.controller.panes.backpack == nil)
    }
}
