import AppKit
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor
@Suite(.serialized) struct KeyboardSettingsTests {
    @Test func theListDescribesCreationNavigationAndArchiveWithoutRetiredBoardKeys() throws {
        let forms = try #require(KeyBindings.all.first { $0.title == "Forms" })
        #expect(forms.bindings.contains { $0.keys == ["⌘", "1–4"] && $0.action.contains("completed creation step") })
        #expect(!forms.bindings.contains { $0.action.contains("board") })
        #expect(forms.bindings.contains { $0.keys == ["⌘", "⌫"] && $0.action.contains("Archive") })
    }

    /// Widest reach first: each group works only where the one before it does.
    @Test func theGroupsRunFromTheWidestReachToTheNarrowest() {
        #expect(KeyBindings.all.map(\.title) == ["Switching apps", "Anywhere in AiTerm", "Sidebar", "Forms", "Lists and the prompt"])
        #expect(KeyBindings.all.flatMap(\.bindings).allSatisfy { !$0.keys.isEmpty })
    }

    /// The list is written by hand, so this keeps it honest against the menu bar: every key the
    /// app, File and View menus answer to is listed under "Anywhere in AiTerm", under the item's own
    /// title and with its own modifiers, and nothing else is. (Edit's keys are the text system's
    /// own, the same in every app, and are not listed.)
    @Test func theMenuBarsKeysAreTheOnesListed() throws {
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        AiTermApp(controller: AppController(preferences: .scratch())).buildMenu()
        let menus = try #require(NSApplication.shared.mainMenu).items.compactMap(\.submenu).filter { $0.title != "Edit" }
        let keyed = menus.flatMap(\.items).filter { !$0.isHidden && !$0.keyEquivalent.isEmpty }
        // An item that repeats an earlier one's key, modifiers and action only shows a key already listed.
        var repeats: [NSMenuItem] = [], items: [NSMenuItem] = []
        for (i, item) in keyed.enumerated() {
            let repeated = keyed[..<i].contains {
                $0.keyEquivalent == item.keyEquivalent && $0.keyEquivalentModifierMask == item.keyEquivalentModifierMask
                    && $0.action == item.action
            }
            if repeated { repeats.append(item) } else { items.append(item) }
        }
        #expect(repeats.map(\.title) == ["Show Settings"], "the only repeat is View › Show Settings showing Settings…'s ⌘,")
        let menuRows = items.map { KeyBinding(action: $0.title, keys: Self.keys(of: $0)) }

        let listed = try #require(KeyBindings.all.first { $0.title == "Anywhere in AiTerm" })
        #expect(Set(listed.bindings.map(Row.init)) == Set(menuRows.map(Row.init)))
    }

    /// Shared keys are safe only when both entries perform the same action, as Settings does.
    @Test func noMenuShortcutClaimsTwoDifferentActions() throws {
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        AiTermApp(controller: AppController(preferences: .scratch())).buildMenu()
        let keyed = try #require(NSApplication.shared.mainMenu).items.compactMap(\.submenu)
            .flatMap(\.items).filter { !$0.keyEquivalent.isEmpty }
        for (index, item) in keyed.enumerated() {
            let sameKeys = keyed[..<index].filter { Self.keys(of: $0) == Self.keys(of: item) }
            #expect(sameKeys.allSatisfy { $0.action == item.action }, "Conflicting shortcut: \(item.title)")
        }
        let alias = try #require(keyed.first { $0.keyEquivalent == "=" })
        #expect(alias.isHidden && alias.allowsKeyEquivalentWhenHidden)
        #expect(alias.action == keyed.first { $0.keyEquivalent == "+" }?.action)
    }

    /// The File menu and the HIG's app-menu items are there, in order, with the assigned keys for
    /// them.
    @Test func theFileAndAppMenusCarryTheirKeys() throws {
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        AiTermApp(controller: AppController(preferences: .scratch())).buildMenu()
        let menus = try #require(NSApplication.shared.mainMenu).items.compactMap(\.submenu)
        #expect(menus.map(\.title).contains("File"))
        #expect(!menus.map(\.title).contains("Window"), "no Window menu, so no ⌘M, and ⌘W only discards a draft")
        let all = menus.flatMap(\.items)
        func item(_ title: String) throws -> NSMenuItem { try #require(all.first { $0.title == title }, "\(title)") }
        #expect(Self.keys(of: try item("Add Project…")) == ["⌘", "P"])
        #expect(Self.keys(of: try item("Add Divider…")) == ["⌘", "D"])
        #expect(Self.keys(of: try item("New Task…")) == ["⌘", "N"])
        #expect(Self.keys(of: try item("New Review…")) == ["⌘", "R"])
        #expect(Self.keys(of: try item("New Terminal…")) == ["⌘", "T"])
        #expect(Self.keys(of: try item("New Signal…")) == ["⌘", "S"])
        #expect(Self.keys(of: try item("Discard Draft")) == ["⌘", "W"])
        let fileMenu = try #require(menus.first { $0.title == "File" })
        #expect(fileMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == [
            "Add Project…", "Add Divider…", "New Task…", "New Review…", "New Terminal…", "New Signal…", "Discard Draft",
        ])
        #expect(Self.keys(of: try item("Hide AiTerm")) == ["⌘", "H"])
        #expect(Self.keys(of: try item("Hide Others")) == ["⌥", "⌘", "H"])
        #expect(try item("Show All").keyEquivalent.isEmpty)
        #expect(try item("Check for Updates…").keyEquivalent.isEmpty)
        // Separators split it into four groups: About and updates, Settings, the Hide items, Quit.
        let appMenu = try #require(menus.first)
        #expect(appMenu.items.map { $0.isSeparatorItem ? "—" : $0.title } == [
            "About AiTerm", "Check for Updates…", "—", "Settings…", "—",
            "Hide AiTerm", "Hide Others", "Show All", "—", "Quit AiTerm",
        ])
    }

    /// View › Backpack Mode, ⌘B, after the views, checked while the mode is on.
    @Test func theViewMenuCarriesBackpackMode() throws {
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        let app = AiTermApp(controller: AppController(preferences: .scratch()))
        app.buildMenu()
        let view = try #require(NSApplication.shared.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
        let titles = view.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "—" : $0.title }
        #expect(titles == ["Zoom In", "Zoom Out", "Actual Size", "—", "Focus View", "List View", "—", "Show Archive", "Review Decisions…", "Show Settings", "—", "Backpack Mode", "—"])
        let item = try #require(view.items.first { $0.title == "Backpack Mode" })
        #expect(Self.keys(of: item) == ["⌘", "B"])
        #expect(app.validateMenuItem(item), "never disabled: a press that cannot turn it on answers with a toast")
        #expect(item.state == .off)
    }

    /// View › Show Settings is AiTerm › Settings… again, under the View menu's "Show" group: the same
    /// action, ⌘, shown, and enabled by the same rule. The app menu comes first, so it owns the key.
    @Test func showSettingsIsSettingsAgain() throws {
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        let controller = AppController(preferences: .scratch())
        try controller.workspace.load()
        let app = AiTermApp(controller: controller)
        app.buildMenu()
        let menus = try #require(NSApplication.shared.mainMenu).items.compactMap(\.submenu)
        let appItem = try #require(menus.flatMap(\.items).first { $0.title == "Settings…" })
        let viewItem = try #require(menus.first { $0.title == "View" }?.items.first { $0.title == "Show Settings" })
        #expect(Self.keys(of: viewItem) == ["⌘", ","])
        #expect(viewItem.action == appItem.action)
        #expect(app.validateMenuItem(viewItem) == app.validateMenuItem(appItem))
        #expect(app.validateMenuItem(viewItem), "on while nothing is up")
        controller.sheets.presentNewDivider()
        #expect(app.validateMenuItem(viewItem) == app.validateMenuItem(appItem))
        #expect(!app.validateMenuItem(viewItem), "off while a sheet is up, as Settings… is")
        let first = try #require(menus.flatMap(\.items).first { $0.keyEquivalent == "," })
        #expect(first.title == "Settings…", "the app menu comes first, so it owns ⌘,")
    }

    /// View › Review Decisions…, ⇧⌘D, in the View menu's Show group: disabled with no reviewable decisions,
    /// enabled while any decision is waiting or declined (even while paused), and opens the native decision panel.
    @Test func theViewMenuCarriesReviewDecisions() throws {
        let saved = NSApplication.shared.mainMenu
        let savedHelp = NSApplication.shared.helpMenu
        defer {
            NSApplication.shared.mainMenu = saved
            NSApplication.shared.helpMenu = savedHelp
        }
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        let app = AiTermApp(controller: controller)
        app.buildMenu()
        let menus = try #require(NSApplication.shared.mainMenu).items.compactMap(\.submenu)
        let help = try #require(menus.first { $0.title == "Help" })
        #expect(NSApplication.shared.helpMenu === help, "Help menu enables macOS Help › Search for Review Decisions…")
        let view = try #require(menus.first { $0.title == "View" })
        let item = try #require(view.items.first { $0.title == "Review Decisions…" })
        #expect(Self.keys(of: item) == ["⇧", "⌘", "D"])
        #expect(!app.validateMenuItem(item), "off before the workspace loads")

        try controller.workspace.load()
        #expect(!app.validateMenuItem(item), "off with no reviewable decisions")

        controller.workspace.mutate { $0.operatorSession = OperatorSession(createdAt: Date()) }
        let decisions = controller.signalController.userDecisions
        controller.signalController.decisionPanel = OperatorDecisionPanelPresenter(decisions: decisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true
        })
        defer { controller.signalController.decisionPanel.close() }
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: "/synthetic", reason: "Check.")
        let pending = try decisions.check(candidate)
        #expect(app.validateMenuItem(item), "on while a decision waits")

        controller.workspace.mutate { $0.operatorSession?.paused = true }
        #expect(app.validateMenuItem(item), "still reachable while the Operator is paused")
        app.reviewOperatorDecisions()
        #expect(decisions.showing && decisions.selected == pending.decision.id)
        decisions.dismiss()

        controller.workspace.mutate { $0.operatorSession?.paused = false }
        try #require(decisions.presentation(for: pending.decision.id)).respond(.decline)
        #expect(app.validateMenuItem(item), "still enabled while declined so the person can reconsider")

        controller.workspace.mutate { $0.operatorSession?.userDecisions.removeAll() }
        #expect(!app.validateMenuItem(item), "off again once no reviewable decisions remain")
    }

    /// View › Show Archive, ⌘A, after the views; off while a sheet is up. (The Archive is the archive in code.)
    @Test func theViewMenuCarriesShowArchive() throws {
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        let controller = AppController(preferences: .scratch())
        try controller.workspace.load()
        let app = AiTermApp(controller: controller)
        app.buildMenu()
        let view = try #require(NSApplication.shared.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
        let item = try #require(view.items.first { $0.title == "Show Archive" })
        #expect(Self.keys(of: item) == ["⌘", "A"], "The local monitor preserves Select All during text editing")
        #expect(app.validateMenuItem(item))
        controller.sheets.presentNewDivider()
        #expect(!app.validateMenuItem(item), "not over a sheet")
    }

    /// View › Show Archive answers ⌘A: a plain ⌘ key, no other modifier, and no other menu item claims it.
    @Test func showArchiveAnswersCommandA() throws {
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        let app = AiTermApp(controller: AppController(preferences: .scratch()))
        app.buildMenu()
        let mainMenu = try #require(NSApplication.shared.mainMenu)
        let menus = mainMenu.items.compactMap(\.submenu)
        let view = try #require(menus.first { $0.title == "View" })
        let item = try #require(view.items.first { $0.title == "Show Archive" })
        #expect(item.keyEquivalent == "a")
        #expect(item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == .command)
        let claimants = menus.flatMap(\.items).filter { $0.keyEquivalent == "a" && $0.keyEquivalentModifierMask == item.keyEquivalentModifierMask }
        #expect(claimants.map(\.title) == ["Select All", "Show Archive"], "The View menu advertises ⌘A")
    }

    /// A row as the menu check compares it: its title and its keys.
    private struct Row: Hashable {
        let action: String, keys: [String]
        init(_ binding: KeyBinding) { action = binding.action; keys = binding.keys }
    }

    /// A menu item's keys as the list prints them: its modifiers in the menu's order, ⌃⌥⇧⌘ — an
    /// upper-case letter implies ⇧ — then the key, upper case, with a true minus. Read from the mask,
    /// so a ⌥⌘ item cannot pass for a plain ⌘ one.
    private static func keys(of item: NSMenuItem) -> [String] {
        let mask = item.keyEquivalentModifierMask, key = item.keyEquivalent
        let shifted = mask.contains(.shift) || key != key.lowercased()
        let modifiers: [(Bool, String)] = [(mask.contains(.control), "⌃"), (mask.contains(.option), "⌥"),
                                           (shifted, "⇧"), (mask.contains(.command), "⌘")]
        return modifiers.filter(\.0).map(\.1) + [key == "-" ? "−" : key.uppercased()]
    }

    /// VoiceOver reads a row's keys in words: its own names for ⎋ or ⇥ are the glyphs' Unicode names.
    @Test func theKeysAreReadOutInWords() {
        #expect(KeyBinding(action: "Remove", keys: ["⌘", "⌫"]).spokenKeys == "Command Delete")
        #expect(KeyBinding(action: "Close", keys: ["⎋"]).spokenKeys == "Escape")
        #expect(KeyBinding(action: "Zoom out", keys: ["⌘", "−"]).spokenKeys == "Command minus")
        #expect(KeyBinding(action: "Switch", keys: ["⌘", "⇥"]).spokenKeys == "Command Tab")
        #expect(KeyBinding(action: "Settings", keys: ["⌘", ","]).spokenKeys == "Command ,")
        #expect(KeyBinding(action: "Fold", keys: ["←", "→"]).spokenKeys == "Left Arrow Right Arrow")
        #expect(KeyBinding(action: "Tabs", keys: ["⌘", "1–4"]).spokenKeys == "Command 1 to 4")
    }

    /// One row for Settings' four tabs, numbered in the order the tab bar draws them.
    @Test func settingsTabsAreOneToFour() throws {
        let forms = try #require(KeyBindings.all.first { $0.title == "Forms" })
        let tabs = try #require(forms.bindings.first { $0.action == "Switch Settings tabs" })
        #expect(tabs.keys == ["⌘", "1–4"])
        #expect(tabs.spokenKeys == "Command 1 to 4")
        #expect(SettingsTab.allCases.count == 4)
    }

    /// There is no ⌘I command. Return opens the selected row.
    @Test func thereIsNoCommandI() throws {
        #expect(KeyBindings.all.flatMap(\.bindings).filter { $0.keys.last == "I" }.isEmpty)
        let saved = NSApplication.shared.mainMenu
        defer { NSApplication.shared.mainMenu = saved }
        AiTermApp(controller: AppController(preferences: .scratch())).buildMenu()
        let items = try #require(NSApplication.shared.mainMenu).items.compactMap(\.submenu).flatMap(\.items)
        #expect(items.filter { $0.keyEquivalent.lowercased() == "i" }.isEmpty)
        let sidebar = try #require(KeyBindings.all.first { $0.title == "Sidebar" })
        #expect(sidebar.bindings.contains { $0.action.contains("signal") }, "↩ names what it does on a signal header")
    }
}
