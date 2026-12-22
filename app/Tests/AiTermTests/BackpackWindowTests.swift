import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// Backpack Mode in its own window: closing it cancels a connect, as long as there is one to cancel.
@MainActor @Suite(.serialized, .blocking) struct BackpackWindowTests {
    private struct Opened {
        let controller: AppController
        let backpack: BackpackWindow
        let model: BackpackSheetModel
        let window: NSWindow
    }

    private func open(_ fake: FakeBackpack) async throws -> Opened {
        let dir = try ScratchFolder.make()
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch(), backpackPorts: fake.ports)
        controller.backpack.network = "Phone"
        let backpack = BackpackWindow(controller: controller) { testWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView]) }
        controller.toggleBackpack()
        let model = try #require(controller.sheets.backpack), window = try #require(backpack.form.window)
        await model.load()
        settle(try #require(window.contentView))
        return Opened(controller: controller, backpack: backpack, model: model, window: window)
    }

    /// The hotspot never shows, so the connect waits and tries again until the window closes.
    @Test func closingItStopsTheRetries() async throws {
        let fake = FakeBackpack()
        let opened = try await open(fake)
        defer { opened.controller.shutdown() }
        fake.wifi.inRange = ["Home"]; fake.wifi.joinSucceeds = false
        opened.model.connect()
        await eventually { opened.controller.backpack.busy }
        opened.window.performClose(nil)
        #expect(opened.controller.sheets.backpack == nil && !opened.window.isVisible)
        await eventually(describing: "the retries to stop") { !opened.controller.backpack.busy }
        #expect(!opened.controller.backpack.busy && !opened.controller.backpack.isOn)
    }

    /// Safe to close the lid: the window's close is its Done.
    @Test func closingItOnceSafeLeavesTheModeOn() async throws {
        let opened = try await open(FakeBackpack())
        defer { opened.controller.shutdown() }
        opened.model.connect()
        await eventually { opened.model.isSafe && !opened.model.isConnecting }
        opened.window.performClose(nil)
        #expect(opened.controller.sheets.backpack == nil)
        await Task.yield()
        #expect(opened.controller.backpack.isOn && !opened.controller.backpack.busy)
        await opened.controller.backpack.turnOff()
    }

    /// As tall as what it shows, its top edge where it was.
    @Test func itFollowsItsContentFromTheTop() async throws {
        let opened = try await open(FakeBackpack())
        defer { opened.controller.shutdown() }
        let before = opened.window.frame
        #expect(before.width == Sheet.width)
        let scroll = try #require(opened.window.contentView?.firstDescendant(NSScrollView.self))
        #expect((scroll.documentView?.frame.height ?? .infinity) <= scroll.contentView.bounds.height || before.height == Sheet.fittingHeight(Sheet.windowHeight),
                "every field and step shows, unless the screen is too short")
        opened.model.connect()
        await eventually { opened.model.isSafe && !opened.model.isConnecting }
        await eventually(describing: "the window to follow") {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            return opened.window.frame.height != before.height
        }
        #expect(opened.window.frame.height < before.height && opened.window.frame.maxY == before.maxY)
        opened.backpack.form.close()
        await opened.controller.backpack.turnOff()
    }
}
