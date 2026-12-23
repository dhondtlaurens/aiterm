import AppKit
import SwiftUI
import Synchronization
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

extension SettingsModel {
    /// Settings on models that reach nothing of this Mac.
    static func still(tab: SettingsTab? = nil, harness: HarnessSettingsModel = .preview(), operatorSettings: OperatorSettingsModel? = nil,
                      integrations: IntegrationSettingsModel? = nil, preferences: InterfacePreferences = .scratch(),
                      iterm: ItermConnection = .connected(version: "3.7.2"),
                      checkIterm: @escaping () async -> ItermEnvironment = { ItermEnvironment(installed: true, pythonAPIEnabled: true) },
                      setMatchItermBackground: @escaping (Bool) -> Void = { _ in }, setInterfaceSize: @escaping (InterfaceSize) -> Void = { _ in },
                      testRecord: ServiceTestRecord = ServiceTestRecord()) -> SettingsModel {
        SettingsModel(jiraConfig: nil, gitLabConfig: nil, harnessModel: harness, itermConnection: { iterm }, checkIterm: checkIterm,
                      preferences: preferences, setMatchItermBackground: setMatchItermBackground, setInterfaceSize: setInterfaceSize,
                      tab: tab, testRecord: testRecord, operatorSettings: operatorSettings, integrations: integrations)
    }
}

extension RaceFixture {
    /// Settings, opened as ⌘, opens it, and ready; no agent of this Mac is launched.
    @discardableResult
    func openSettings(_ tab: SettingsTab = .interface) async throws -> SettingsModel {
        if controller.agents.retainedHarnessSettings == nil { _ = controller.agents.harnessSettingsModel(service: StillHarness()) }
        controller.presentSettings(tab: tab)
        await controller.forms.preparing?.value
        return try #require(controller.panes.settings)
    }
}

/// Settings beside the sidebar: one of it, kept as it was left, with a row only while something in it is not saved.
@MainActor @Suite(.serialized, .blocking) struct SettingsPaneTests {
    private func paneWindow(_ controller: AppController) -> PaneWindow {
        let pane = PaneWindow(controller: controller) {
            testWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.titled])
        }
        controller.focus.pane = pane
        return pane
    }

    private func press(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        _ = window.performKeyEquivalent(with: try #require(keyDown(characters, code: code, modifiers: modifiers, in: window)))
    }
    private func escape(_ window: NSWindow) throws { try press("\u{1b}", 53, in: window) }

    // -- what counts as unsaved --------------------------------------------------------------
    @Test func aSwitchAndASizeCountUntilTheyArePutBack() {
        let preferences = InterfacePreferences.scratch()
        preferences.interfaceSize = .standard
        let model = SettingsModel.still(preferences: preferences, setInterfaceSize: { preferences.interfaceSize = $0 })
        #expect(!model.differs)
        model.badgeDetails.jiraTicket.toggle()
        #expect(model.differs)
        model.badgeDetails.jiraTicket.toggle()
        #expect(!model.differs)
        model.matchItermBackground.toggle()
        #expect(model.differs)
        model.matchItermBackground.toggle()
        model.pickInterfaceSize(.large)
        model.pickInterfaceSize(.extraLarge)
        #expect(model.differs && preferences.interfaceSize == .extraLarge)
        model.pickInterfaceSize(.standard)
        #expect(!model.differs && preferences.interfaceSize == .standard)
    }

    /// The View menu's zoom changes what is saved: a clean Settings follows it, and is still clean.
    @Test func aCleanSettingsFollowsTheZoom() {
        let preferences = InterfacePreferences.scratch()
        preferences.interfaceSize = .standard
        let model = SettingsModel.still(preferences: preferences, setInterfaceSize: { preferences.interfaceSize = $0 })
        preferences.interfaceSize = .large
        #expect(model.interfaceSize == .large && !model.differs)
        model.pickInterfaceSize(.extraLarge)
        model.stop()
        #expect(preferences.interfaceSize == .large, "Cancel puts back the size zoomed to, not the one it opened on")
    }

    /// With no default saved the card shows one all the same. Picked, it is pinned by Save, so it counts; the saved one
    /// picked again is what is saved already.
    @Test func theShownDefaultPickedCountsOnlyWhenNoneIsSaved() async {
        let defaults = ScratchDefaults.make()
        let harness = HarnessSettingsModel(service: StillHarness(), rememberedModels: { [:] }, defaults: defaults)
        await harness.load([.claude])
        let model = SettingsModel.still(harness: harness)
        #expect(!model.differs)
        harness.select(StillHarness.models[0], for: .claude)
        #expect(model.differs)
        #expect(model.save())
        #expect(!model.differs && ModelSettings.load(for: .claude, defaults: defaults)?.model == "opus")
        harness.select(StillHarness.models[0], for: .claude)
        #expect(!model.differs)
        harness.select(StillHarness.models[1], for: .claude)
        #expect(model.differs)
        harness.select(StillHarness.models[0], for: .claude)
        #expect(!model.differs, "put back, reasoning included")
    }

    /// What Save would refuse for now counts too, and is nothing once taken out again.
    @Test func halfACredentialCounts() {
        let model = SettingsModel.still(integrations: IntegrationSettingsModel(jira: nil, gitLab: nil, store: MemorySecretStore(), defaults: ScratchDefaults.make()))
        #expect(!model.differs)
        model.integrations.gitHub.fields.token = "gh"
        #expect(model.differs)
        model.integrations.gitHub.fields.token = ""
        model.integrations.jira.fields.email = "you@example.com"
        #expect(model.differs && !model.save(), "the site is missing")
        #expect(model.tab == .integrations && model.refusal != nil)
        model.integrations.jira.fields.email = ""
        #expect(!model.differs)
        // An address typed and taken out whole, the “https://” it began with included.
        model.integrations.jira.fields.site = ""
        model.integrations.gitLab.fields.host = "https://gitlab.example.com"
        #expect(model.differs)
        model.integrations.gitLab.fields.host = ""
        #expect(!model.differs)
    }

    @Test func aDisconnectCountsUntilTheSetupIsTypedBack() {
        let jira = JiraConfig(siteURL: URL(string: "https://example.atlassian.net")!, email: "you@example.com", token: "t")
        let integrations = IntegrationSettingsModel(jira: jira, gitLab: nil, store: MemorySecretStore(), defaults: ScratchDefaults.make())
        let model = SettingsModel.still(integrations: integrations)
        integrations.jira.disconnect()
        #expect(model.differs)
        integrations.jira.fields = JiraFields(jira)
        #expect(!model.differs)
    }

    /// The Operator's profile, read for the first time, has a default Save would write; looking at it changes nothing.
    @Test func lookingAtTheOperatorChangesNothing() {
        let model = SettingsModel.still(operatorSettings: SignalSettingsSnapshots.model(off: false))
        model.select(.operator)
        #expect(!model.differs)
        model.operatorSettings.instructions = "Small merge requests."
        #expect(model.differs)
        model.operatorSettings.instructions = ""
        #expect(!model.differs)
    }

    // -- its row -----------------------------------------------------------------------------
    @Test func unsavedItHasARowAndCleanItHasNone() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let model = try await fixture.openSettings(.integrations)
        let window = try #require(pane.window)
        #expect(pane.front == PaneList.settings.id && window.title == "Settings")
        #expect(controller.focus.selection == .list(.settings) && controller.rows.unsavedSettings.isEmpty)
        let content = try #require(window.contentView)
        settle(content, describing: "the services' fields") { content.descendants(NSTextField.self).contains(where: \.isEditable) }
        let field = try #require(content.descendants(NSTextField.self).first { $0.isEditable })
        #expect(window.makeFirstResponder(field))

        model.badgeDetails.jiraTicket.toggle()
        await eventually(describing: "the row") { controller.rows.unsavedSettings.map(\.id) == [PaneList.settings.id] }
        #expect(controller.focus.isSelected(PaneList.settings.id), "it is chosen, so its row is")

        model.badgeDetails.jiraTicket.toggle()
        await eventually(describing: "the row to go") { controller.rows.unsavedSettings.isEmpty }
        #expect(controller.focus.selection == .list(.settings) && pane.front == PaneList.settings.id)
        #expect((window.firstResponder as? NSTextView)?.delegate === field, "the field being typed in keeps the keyboard")
    }

    /// Behind another row it stays as it was left, and coming back checks nothing again.
    @Test func itComesBackAsItWasLeft() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let checks = Mutex(0)
        let model = SettingsModel.still(tab: .interface, checkIterm: { checks.withLock { $0 += 1 }; return ItermEnvironment(installed: true, pythonAPIEnabled: true) })
        controller.panes.openSettings { _ in model }
        await controller.forms.preparing?.value
        settle(try #require(pane.window?.contentView))
        await eventually(describing: "the opening's check") { checks.withLock { $0 } == 1 }
        model.badgeDetails.diff.toggle()
        controller.choose(.project(fixture.project.id))
        #expect(pane.window?.isVisible == false && controller.panes.settings === model)
        await eventually(describing: "its row") { !controller.rows.unsavedSettings.isEmpty }

        controller.choose(.list(.settings))
        settle(try #require(pane.window?.contentView))
        #expect(pane.front == PaneList.settings.id && controller.panes.settings === model && model.tab == .interface && model.differs)
        #expect(checks.withLock { $0 } == 1)
        // ⌘, does the same, and a tab asked for is gone to.
        controller.choose(.project(fixture.project.id))
        controller.presentSettings()
        #expect(controller.focus.selection == .list(.settings) && model.tab == .interface)
        controller.presentSettings(tab: .operator)
        #expect(controller.panes.settings === model && model.tab == .operator)
        controller.presentSettings(agent: .codex)
        #expect(model.tab == .agents && model.card == .codex)
    }

    /// The Operator's section open: the row shows there too, between the two sections, and folds neither.
    @Test func theArrowsReachItBetweenTheSections() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, rows = controller.rows
        controller.presentNewSignal(kind: .operator)
        for preparing in controller.panes.preparing { await preparing.value }
        let draft = try #require(controller.panes.drafts.last)
        controller.reveal(.draft(draft.id))
        let model = try await fixture.openSettings()
        model.badgeDetails.jiraTicket.toggle()
        await eventually(describing: "the row") { !rows.unsavedSettings.isEmpty }
        controller.reveal(.list(.settings))
        #expect(rows.operatorOpen, "it opens and folds nothing")
        #expect(rows.crossing(from: .draft(draft.id), down: true) == .list(.settings))
        #expect(rows.crossing(from: .list(.settings), down: true) == .project(fixture.project.id))
        #expect(rows.crossing(from: .list(.settings), down: false) == nil, "the row above it is drawn: the list steps there")

        controller.reveal(.project(fixture.project.id))
        #expect(!rows.operatorOpen)
        #expect(rows.crossing(from: .list(.settings), down: false) == .draft(draft.id))
        #expect(rows.crossing(from: .project(fixture.project.id), down: false) == nil)
        #expect(rows.unsavedSettings.first?.id == PaneList.settings.id)
    }

    // -- leaving it --------------------------------------------------------------------------
    enum Leaving: CaseIterable { case cancel, menu, row }

    /// Cancel, ⌘W and its row's Discard Draft ask first, and Keep Editing keeps it all. Discarded, the sidebar's size goes
    /// back and the picks are dropped.
    @Test(arguments: Leaving.allCases) func discardingItAsksFirst(_ leaving: Leaving) async throws {
        let prompter = ScriptedPrompter(answering: "Keep Editing", "Discard")
        let fixture = try await RaceFixture(prompter: prompter)
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        controller.preferences.interfaceSize = .standard
        let model = try await fixture.openSettings()
        let window = try #require(pane.window), content = try #require(window.contentView)
        settle(content)
        let harness = model.harnessModel
        await harness.load([.claude])
        harness.select(StillHarness.models[1], for: .claude)
        model.pickInterfaceSize(.large)
        #expect(controller.preferences.interfaceSize == .large)
        func leave() async throws {
            switch leaving {
            case .cancel:
                let cancel = try #require(AccessibilityTree.with { AccessibilityTree.elements(content).first { AccessibilityTree.label(of: $0) == "Cancel" } })
                AccessibilityTree.with { AccessibilityTree.press(cancel) }
            case .menu: pane.closeFront()
            case .row: if await controller.panes.mayClose(.settings) { controller.panes.close(.settings) }
            }
        }
        try await leave()
        await eventually(describing: "the question") { prompter.asked.count == 1 }
        #expect(prompter.asked.first?.message == "Discard your changes to Settings?")
        #expect(controller.panes.settings === model && model.differs && controller.preferences.interfaceSize == .large)

        try await leave()
        await eventually(describing: "Settings to close") { controller.panes.settings == nil }
        #expect(prompter.asked.count == 2 && controller.preferences.interfaceSize == .standard && harness.picks.isEmpty)
        #expect(controller.rows.unsavedSettings.isEmpty && !window.isVisible)
    }

    /// Clean, Escape closes it. With something unsaved it only leaves for the sidebar, as in a draft.
    @Test func escapeKeepsWhatIsUnsaved() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let model = try await fixture.openSettings()
        let window = try #require(pane.window), content = try #require(window.contentView)
        settle(content)
        model.badgeDetails.jiraTicket.toggle()
        try escape(window)
        settle(content)
        #expect(controller.panes.settings === model && model.differs && pane.front == PaneList.settings.id)

        model.badgeDetails.jiraTicket.toggle()
        try escape(window)
        await eventually(describing: "Settings to close") { controller.panes.settings == nil }
    }

    /// The picker opens inside the pane, over the cards; ⎋ closes it first, and only then Settings.
    @Test func escapeClosesAnOpenPickerFirst() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let model = try await fixture.openSettings(.agents)
        await model.harnessModel.load([.claude])
        let window = try #require(pane.window), host = try #require(window.contentView)
        func labelled(_ label: String) -> [NSObject] { AccessibilityTree.with { AccessibilityTree.elements(host).filter { AccessibilityTree.label(of: $0) == label } } }
        settle(host) { !labelled("Default").isEmpty }
        let field = try #require(labelled("Default").first)
        AccessibilityTree.with { AccessibilityTree.press(field) }
        settle(host) { !labelled("Model").isEmpty }
        #expect(!labelled("Model").isEmpty)
        try escape(window)
        settle(host)
        #expect(labelled("Model").isEmpty && controller.panes.settings === model)
        try escape(window)
        await eventually(describing: "Settings to close") { controller.panes.settings == nil }
    }

    /// ⌘↩ saves what was picked and closes without asking or putting anything back.
    @Test func saveKeepsWhatItSaved() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        controller.preferences.interfaceSize = .standard
        let model = try await fixture.openSettings()
        let window = try #require(pane.window)
        settle(try #require(window.contentView))
        let harness = model.harnessModel
        await harness.load([.claude])
        harness.select(StillHarness.models[1], for: .claude)
        model.pickInterfaceSize(.large)
        try press("\r", 36, [.command], in: window)
        await eventually(describing: "Settings to close") { controller.panes.settings == nil }
        #expect(harness.saved[.claude]?.model == StillHarness.models[1].id && harness.picks.isEmpty)
        #expect(controller.preferences.interfaceSize == .large)
    }

    /// Quitting saves nothing of it, also when it stands behind another row.
    @Test func quittingPutsTheSizeBack() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, app = AiTermApp(controller: controller)
        controller.preferences.interfaceSize = .standard
        let model = try await fixture.openSettings()
        model.pickInterfaceSize(.extraLarge)
        controller.choose(.project(fixture.project.id))
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(controller.preferences.interfaceSize == .standard)
    }

    /// It waits for the Keychain. A row chosen meanwhile stays in front, and it does not come up behind it either.
    @Test func openingLateItLeavesARowChosenMeanwhile() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        _ = controller.agents.harnessSettingsModel(service: StillHarness())
        controller.presentSettings()
        controller.choose(.project(fixture.project.id))
        await controller.forms.preparing?.value
        #expect(controller.focus.selection == .project(fixture.project.id) && controller.panes.settings == nil)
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
