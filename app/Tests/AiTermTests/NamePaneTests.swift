import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// New Terminal, Add Divider and Rename beside the sidebar: one field that has the keyboard, not kept once another row is
/// chosen, and the row it came from shown again when it closes.
@MainActor @Suite(.serialized, .blocking) struct NamePaneTests {
    @MainActor private struct Opened {
        let fixture: RaceFixture
        let server: RecordingDaemon
        let pane: PaneWindow
        var controller: AppController { fixture.controller }
        var panes: PaneCoordinator { controller.panes }
        var focus: RowFocus { controller.focus }
        var raised: [String] { server.requests("window.activate").compactMap { $0.params["windowId"] as? String } }

        func end() {
            server.release()
            pane.window?.orderOut(nil)
            controller.shutdown()
            fixture.cleanUp()
        }
    }

    private func open(holding method: String? = nil, activateIterm: @escaping @MainActor () -> Void = {}) async throws -> Opened {
        let fixture = try await RaceFixture(activateIterm: activateIterm)
        let controller = fixture.controller
        let server = method.map { RecordingDaemon(holding: $0) } ?? RecordingDaemon()
        controller.helper.setDaemonClient(server)
        let pane = PaneWindow(controller: controller) {
            testWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.titled])
        }
        controller.focus.pane = pane
        // With the project's branch read, New Terminal opens at once.
        await controller.checkouts.refresh().value
        return Opened(fixture: fixture, server: server, pane: pane)
    }

    private func press(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        let event = try #require(keyDown(characters, code: code, modifiers: modifiers, in: window))
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }

    private func divider(_ opened: Opened) -> SidebarDivider {
        let divider = SidebarDivider(id: UUID(), name: "Work")
        opened.controller.workspace.mutate { $0.items.append(.divider(divider)) }
        return divider
    }

    private func dividers(_ controller: AppController) -> [String] {
        controller.state.items.compactMap { if case .divider(let divider) = $0 { divider.name } else { nil } }
    }

    // -- the field and the keys ------------------------------------------------------------
    /// The field has the keyboard with its text selected, so typing replaces the suggestion; a plain ↩ and ⌘↩ both confirm.
    @Test(arguments: [false, true]) func theFieldHasTheKeyboardAndReturnConfirms(command: Bool) async throws {
        let opened = try await open(); defer { opened.end() }
        opened.panes.rename(divider: divider(opened))
        let window = try #require(opened.pane.window), content = try #require(window.contentView)
        settle(content)
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.string == "Work" && editor.selectedRange() == NSRange(location: 0, length: 4))
        editor.insertText("  Clients ", replacementRange: editor.selectedRange())
        settle(content)
        try press("\r", 36, command ? .command : [], in: window)
        await eventually(describing: "the rename") { dividers(opened.controller) == ["Clients"] }
        #expect(opened.panes.name == nil && !window.isVisible)
    }

    @Test func escapeClosesItWithoutRenaming() async throws {
        let opened = try await open(); defer { opened.end() }
        let task = try await opened.fixture.addTask(windowId: "work")
        await opened.focus.peek(.task(task.id))?.value
        opened.panes.rename(task: task)
        let window = try #require(opened.pane.window)
        settle(try #require(window.contentView))
        try #require(opened.panes.name).name = "Something else"
        try press("\u{1b}", 53, in: window)
        await eventually(describing: "the form to close") { opened.panes.name == nil }
        #expect(opened.controller.state.task(id: task.id)?.title == task.title)
        #expect(opened.focus.selection == .task(task.id), "the row it came from")
        await eventually(describing: "its window shown again") { opened.raised == ["work", "work"] }
    }

    /// A workspace that cannot be saved takes no name, from the button or the key.
    @Test func nothingIsConfirmedWhileTheWorkspaceCannotChange() async throws {
        let opened = try await open(); defer { opened.end() }
        opened.panes.addDivider()
        let model = try #require(opened.panes.name)
        try opened.controller.breakSaving()
        #expect(!model.canConfirm && !model.confirm() && model.confirmed == nil)
    }

    // -- not kept --------------------------------------------------------------------------
    @Test func anotherRowClosesItAndAskingAgainStartsAfreshOnItsOwnTarget() async throws {
        let opened = try await open(); defer { opened.end() }
        let first = try await opened.fixture.addTask(windowId: nil)
        opened.panes.rename(task: first)
        try #require(opened.panes.name).name = "Typed"
        opened.focus.browse(.project(opened.fixture.project.id))
        #expect(opened.panes.name == nil && opened.panes.lists.isEmpty && opened.pane.front == nil)
        #expect(opened.controller.state.task(id: first.id)?.title == first.title)

        opened.panes.rename(task: first)
        #expect(opened.panes.name?.name == first.title)
        let work = divider(opened)
        opened.panes.rename(divider: work)
        #expect(opened.panes.name?.question == .rename(.divider(work)) && opened.panes.lists.count == 1)
        #expect(opened.pane.window?.title == "Rename divider" && opened.pane.window?.isVisible == true)
        opened.panes.close(try #require(opened.panes.lists.keys.first))
        #expect(opened.focus.selection == .project(opened.fixture.project.id), "the row before both")
    }

    @Test func itClosesWithItsTarget() async throws {
        let opened = try await open(); defer { opened.end() }
        let work = divider(opened)
        opened.panes.rename(divider: work)
        opened.controller.workspace.mutate { $0.removeItem(id: work.id) }
        #expect(opened.panes.name == nil && opened.pane.window?.isVisible == false)
        opened.panes.newTerminal(project: opened.fixture.project)
        #expect(opened.panes.name != nil)
        opened.controller.workspace.mutate { $0.removeItem(id: opened.fixture.project.id) }
        #expect(opened.panes.name == nil)
    }

    /// From a list, that list comes back, still open, and closes to the row before it.
    @Test func aListItCameFromComesBack() async throws {
        let opened = try await open(); defer { opened.end() }
        opened.focus.browse(.project(opened.fixture.project.id))
        opened.controller.presentArchive()
        opened.panes.addDivider()
        opened.panes.close(try #require(opened.panes.lists.keys.first { !$0.isKept }))
        #expect(opened.focus.selection == .list(.archive) && opened.pane.front == PaneList.archive.id)
        opened.panes.close(.archive)
        #expect(opened.focus.selection == .project(opened.fixture.project.id))
    }

    /// A divider added from an edited draft: the draft comes back as it was.
    @Test func aDividerAddedFromADraftBringsThatDraftBack() async throws {
        let opened = try await open(); defer { opened.end() }
        let draft = try await opened.fixture.openDraft()
        opened.panes.addDivider()
        let window = try #require(opened.pane.window)
        settle(try #require(window.contentView))
        try press("\r", 36, .command, in: window)
        await eventually(describing: "the divider") { dividers(opened.controller) == [""] }
        #expect(opened.focus.selection == .draft(draft.id) && opened.pane.front == draft.id && window.isVisible)
    }

    // -- a new terminal --------------------------------------------------------------------
    private func create(_ opened: Opened, name: String? = nil) throws {
        opened.panes.newTerminal(project: opened.fixture.project)
        let model = try #require(opened.panes.name), list = try #require(opened.panes.lists.keys.first { !$0.isKept })
        if let name { model.name = name }
        #expect(model.confirm())
        opened.panes.close(list)
    }

    /// Its window opens behind; the row it was asked from is only selected, its window not raised over the new one; and the
    /// new one comes forward before iTerm2 does.
    @Test func aNewTerminalOpensBehindAndIsThenRaised() async throws {
        var activated: [[String]] = []
        let server = Box<RecordingDaemon>()
        let opened = try await open(activateIterm: { activated.append(server.value?.requests("window.activate").compactMap { $0.params["windowId"] as? String } ?? []) })
        defer { opened.end() }
        server.value = opened.server
        let task = try await opened.fixture.addTask(windowId: "work")
        opened.focus.browse(.task(task.id))
        try create(opened, name: " Dev server ")
        #expect(opened.focus.selection == .task(task.id))
        await eventually(describing: "the terminal to come forward") { !activated.isEmpty }
        let terminal = try #require(opened.controller.state.terminals.first)
        #expect(terminal.name == "Dev server" && opened.focus.selection == .terminal(terminal.id))
        #expect(opened.server.requests("window.createTerminal").map { $0.params["background"] as? Bool } == [true])
        #expect(activated == [["terminal-window"]], "no window of the row before it is raised")
    }

    /// Another row chosen while its window opens stays in front.
    @Test func aSlowNewTerminalLeavesARowChosenMeanwhileInFront() async throws {
        var activations = 0
        let opened = try await open(holding: "window.createTerminal", activateIterm: { activations += 1 }); defer { opened.end() }
        let task = try await opened.fixture.addTask(windowId: "work")
        try create(opened)
        try await opened.server.received("window.createTerminal")
        opened.focus.browse(.task(task.id))
        opened.server.release()
        await eventually(describing: "the terminal's row") { opened.controller.state.terminals.count == 1 }
        await Task.yield()
        #expect(opened.focus.selection == .task(task.id) && opened.raised.isEmpty && activations == 0)
    }

    /// So does Settings asked for meanwhile, though it is still being read when the terminal is there.
    @Test func aSlowNewTerminalLeavesSettingsAskedForMeanwhileInFront() async throws {
        var activations = 0
        let opened = try await open(holding: "window.createTerminal", activateIterm: { activations += 1 }); defer { opened.end() }
        try create(opened)
        try await opened.server.received("window.createTerminal")
        opened.controller.presentSettings()
        opened.server.release()
        await eventually(describing: "both") { opened.controller.state.terminals.count == 1 && opened.panes.settings != nil }
        await Task.yield()
        #expect(opened.focus.selection == .list(.settings) && activations == 0)
    }

    /// And one asked for once its row is chosen, while its window is still on its way to the front.
    @Test func aNewTerminalOnItsWayToTheFrontStaysBehindSettings() async throws {
        var activations = 0
        let opened = try await open(holding: "window.setFrame", activateIterm: { activations += 1 }); defer { opened.end() }
        try create(opened)
        try await opened.server.received("window.setFrame")
        opened.controller.presentSettings()
        opened.server.release()
        await eventually(describing: "Settings") { opened.panes.settings != nil }
        await Task.yield()
        #expect(opened.focus.selection == .list(.settings) && opened.raised.isEmpty && activations == 0)
    }

    /// Nor does a row that waits for iTerm2, once iTerm2 is back.
    @Test func aRowThatWaitsForItermStaysBehindSettings() async throws {
        var activations = 0
        let opened = try await open(activateIterm: { activations += 1 }); defer { opened.end() }
        let task = try await opened.fixture.addTask(windowId: "work")
        opened.controller.helper.handle(.itermDisconnected)
        opened.controller.choose(.task(task.id))
        opened.controller.presentSettings()
        opened.controller.helper.handle(.snapshot(ControllerSnapshots.empty))
        await eventually(describing: "Settings") { opened.panes.settings != nil }
        await Task.yield()
        #expect(opened.focus.selection == .list(.settings) && activations == 0)
    }

    /// One asked from an edited draft that fails to open leaves that draft in front, and says why.
    @Test func aFailedNewTerminalFromADraftLeavesTheDraftInFront() async throws {
        let opened = try await open(); defer { opened.end() }
        let draft = try await opened.fixture.openDraft()
        opened.controller.helper.setDaemonClient(nil)
        opened.focus.browse(.draft(draft.id))
        try create(opened)
        await eventually(describing: "the failure") { opened.controller.issue != nil }
        #expect(opened.focus.selection == .draft(draft.id) && opened.pane.front == draft.id && opened.controller.state.terminals.isEmpty)
    }

    /// Waiting for git, it does not come over what was chosen meanwhile.
    @Test func aLateNewTerminalLeavesARowChosenMeanwhileInFront() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        controller.panes.newTerminal(project: fixture.project)
        let preparing = try #require(controller.forms.preparing)
        controller.focus.browse(.project(fixture.project.id))
        await preparing.value
        #expect(controller.panes.name == nil && controller.focus.selection == .project(fixture.project.id))
    }

    private final class Box<Value> { var value: Value? }

    // -- its words --------------------------------------------------------------------------
    @Test func eachSaysWhatItDoes() {
        let project = Project.make(name: "Repo", path: "/repo", addedAt: Date())
        let terminal = NameModel(.newTerminal(project, branch: "main")) { true }
        #expect(terminal.title == "New terminal" && terminal.place == "Repo" && terminal.destination?.text == "Opens in iTerm2 · Repo · main")
        let divider = NameModel(.newDivider, name: "  ") { true }
        #expect(divider.closing == "Adds a plain line between projects.")
        divider.name = "Clients"
        #expect(divider.closing == "Adds a heading over the projects under it.")
        let rename = NameModel(.rename(.divider(SidebarDivider(id: UUID(), name: "Clients"))), name: "Clients") { true }
        #expect(rename.closing == nil && rename.summary == "Changes the heading over the projects under it.")
    }
}
