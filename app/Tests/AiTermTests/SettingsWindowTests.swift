import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// Settings in its own window: closed by any way but Save it is a Cancel, and it stands beside the other windows.
@MainActor @Suite(.serialized, .blocking) struct SettingsWindowTests {
    private struct Opened {
        let controller: AppController
        let settings: SettingsWindow
        let window: NSWindow
    }

    private func open(_ tab: SettingsTab = .interface) async throws -> Opened {
        let dir = try ScratchFolder.make()
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch(),
                                       harnessHome: dir, bundledResourcesURL: nil, jiraSettings: { nil }, gitLabSettings: { nil }, gitHubSettings: { nil })
        try controller.workspace.load()
        controller.preferences.interfaceSize = .standard
        // Built first, so that no agent of this Mac is launched.
        _ = controller.agents.harnessSettingsModel(service: StillHarness())
        let settings = SettingsWindow(controller: controller) { testWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView]) }
        controller.sheets.presentSettings(tab: tab)
        await controller.sheets.preparingSheet?.value
        let window = try #require(settings.form.window)
        settle(try #require(window.contentView))
        return Opened(controller: controller, settings: settings, window: window)
    }

    @Test func itIsAsLargeAsSettingsAsksToBe() async throws {
        let opened = try await open()
        defer { opened.settings.form.close(); opened.controller.shutdown() }
        #expect(opened.window.frame.size == CGSize(width: Sheet.settingsWidth, height: Sheet.fittingHeight(Sheet.windowHeight)))
        #expect(opened.window.title == "Settings")
    }

    enum Leaving: CaseIterable { case closeButton, menu, escape }

    /// The close button, ⌘W and ⎋ each put back the size it opened on and drop what was picked.
    @Test(arguments: Leaving.allCases) func leavingItIsCancel(_ leaving: Leaving) async throws {
        let opened = try await open()
        defer { opened.controller.shutdown() }
        let controller = opened.controller, harness = controller.agents.harnessSettingsModel()
        await harness.load([.claude])
        harness.select(StillHarness.models[1], for: .claude)
        controller.tiling.setInterfaceSize(.large)
        switch leaving {
        case .closeButton: opened.window.performClose(nil)
        case .menu: opened.settings.form.close()
        case .escape: _ = opened.window.performKeyEquivalent(with: keyDown("\u{1b}", code: 53, in: opened.window)!)
        }
        await eventually { controller.sheets.settings == nil }
        #expect(!opened.settings.form.isOpen && !opened.window.isVisible)
        #expect(controller.preferences.interfaceSize == .standard)
        #expect(harness.picks.isEmpty && harness.preferences[.claude]?.model == StillHarness.models[0].id)

        controller.sheets.presentSettings()
        await controller.sheets.preparingSheet?.value
        #expect(opened.settings.form.isOpen, "and it opens again")
        opened.settings.form.close()
    }

    /// ⌘↩ saves what was picked and closes without putting anything back.
    @Test func saveKeepsWhatItSaved() async throws {
        let opened = try await open()
        defer { opened.controller.shutdown() }
        let controller = opened.controller, harness = controller.agents.harnessSettingsModel()
        await harness.load([.claude])
        harness.select(StillHarness.models[1], for: .claude)
        _ = opened.window.performKeyEquivalent(with: keyDown("\r", code: 36, modifiers: [.command], in: opened.window)!)
        await eventually { controller.sheets.settings == nil }
        #expect(!opened.settings.form.isOpen)
        #expect(harness.saved[.claude]?.model == StillHarness.models[1].id && harness.picks.isEmpty)
    }

    /// The picker opens inside the window, over the cards; ⎋ closes it first, and only then Settings.
    @Test func escapeClosesAnOpenPickerFirst() async throws {
        let opened = try await open(.agents)
        defer { opened.settings.form.close(); opened.controller.shutdown() }
        await opened.controller.agents.harnessSettingsModel().load([.claude])
        let host = try #require(opened.window.contentView)
        func labelled(_ label: String) -> [NSObject] { AccessibilityTree.with { AccessibilityTree.elements(host).filter { AccessibilityTree.label(of: $0) == label } } }
        settle(host) { !labelled("Default").isEmpty }
        let field = try #require(labelled("Default").first)
        AccessibilityTree.with { AccessibilityTree.press(field) }
        settle(host) { !labelled("Model").isEmpty }
        #expect(!labelled("Model").isEmpty)
        let escape = keyDown("\u{1b}", code: 53, in: opened.window)!
        _ = opened.window.performKeyEquivalent(with: escape)
        settle(host)
        #expect(labelled("Model").isEmpty && opened.settings.form.isOpen)
        _ = opened.window.performKeyEquivalent(with: escape)
        await eventually { !opened.settings.form.isOpen }
        #expect(!opened.settings.form.isOpen)
    }

    /// Asked for again while it is open, it comes forward on the tab asked for.
    @Test func askedForAgainItGoesToThatTab() async throws {
        let opened = try await open(.interface)
        defer { opened.settings.form.close(); opened.controller.shutdown() }
        let host = try #require(opened.window.contentView)
        #expect(host.firstDescendant(NSSwitch.self) != nil)
        opened.controller.sheets.presentSettings(tab: .integrations)
        func hasFields() -> Bool { host.descendants(NSTextField.self).contains { $0.isEditable } }
        settle(host) { hasFields() }
        #expect(opened.settings.form.window === opened.window)
        #expect(hasFields(), "the services' fields")
    }
}

/// Claude, installed, with two models to pick between; nothing is launched.
struct StillHarness: HarnessServicing {
    static let models = ["opus", "sonnet"].map { AgentModel(id: $0, label: $0.capitalized, detail: nil, efforts: ["low", "high"], defaultEffort: "high") }
    func probe(_ agent: AgentKind) async -> HarnessSnapshot {
        .reduce(agent: agent, cliAvailable: agent == .claude, integrationState: agent == .claude ? .current : .notChecked,
                models: agent == .claude ? Self.models : [], checks: [])
    }
    func install(_ agent: AgentKind) async throws -> HarnessSnapshot { await probe(agent) }
    func test(_ snapshot: HarnessSnapshot) async -> HarnessSnapshot { snapshot }
}
