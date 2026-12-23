import AppKit
import SwiftUI
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport
@testable import AiTerm

@MainActor
struct SidebarInteractionTests {
    /// Keep the old view call as the reference for the chooser, a real row click and Return.
    @Test func aTerminalClickAndReturnMatchTheOldDirectSelection() async throws {
        let server = RecordingDaemon()
        var focusCalls: [[String]] = []
        let controller = AppController(preferences: .scratch(), activateIterm: {
            focusCalls.append(server.requests.map(\.method))
        })
        defer { controller.shutdown() }
        try controller.workspace.load()
        let project = Project.make()
        let terminal = TerminalItem(id: UUID(), projectId: project.id, name: "Terminal",
                                    windowId: "terminal-window", createdAt: Date())
        controller.workspace.mutate { $0.items = [.project(project)]; $0.terminals = [terminal] }
        controller.helper.setDaemonClient(server)
        // iTerm2's windows read, the terminal's among them: a row is raised only once they are.
        controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true,
            sessions: [.stub("t", window: "terminal-window", terminal: terminal)], usage: .empty)))
        // The connection's own request, the background preference, lands before the paths are compared.
        try await server.received("interface.setMatchItermBackground")
        let (host, window) = HostedSidebar.make(controller, key: true)
        controller.tiling.sidebarWindow = window
        defer { window.orderOut(nil) }
        settle(host, describing: "the terminal row") {
            host.firstDescendant(NSTableView.self)?.numberOfRows == 4
        }
        let list = try #require(host.firstDescendant(NSTableView.self))
        var reference: [Data] = []
        for path in ["old direct call", "chooser", "click", "Return"] {
            controller.focus.browse(.project(project.id))
            let requestStart = server.requests.count, focusStart = focusCalls.count
            switch path {
            case "old direct call":
                await controller.focus.select(.terminal(terminal.id))?.value
            case "chooser":
                await controller.choose(.terminal(terminal.id))?.value
            case "click":
                list.scrollRowToVisible(3)
                host.layoutSubtreeIfNeeded()
                let point = list.convert(NSPoint(x: list.bounds.midX, y: list.rect(ofRow: 3).midY), to: nil)
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                        clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                    window.sendEvent(event)
                }
            default:
                controller.focus.browse(.terminal(terminal.id))
                #expect(window.makeFirstResponder(list))
                let event = try #require(keyDown("\r", code: 36, in: window))
                window.sendEvent(event)
            }
            await eventually(describing: "\(path) handing focus to iTerm2") { focusCalls.count == focusStart + 1 }
            #expect(controller.focus.selection == .terminal(terminal.id), "\(path): same selection")
            #expect(focusCalls.count == focusStart + 1, "\(path): one focus handoff")
            #expect(focusCalls.last?.last == "window.activate", "\(path): focus follows the window raise")
            let requests = Array(server.requests.dropFirst(requestStart))
            #expect(requests.map(\.method) == ["window.setFrame", "window.activate"], "\(path): same effects")
            #expect(requests.last?.params["windowId"] as? String == "terminal-window", "\(path): same raised window")
            let encoded = try requests.map {
                try JSONSerialization.data(withJSONObject: ["method": $0.method, "params": $0.params], options: .sortedKeys)
            }
            if path == "old direct call" { reference = encoded }
            else {
                #expect(encoded == reference,
                        "\(path): identical request parameters, including the frame: \(encoded.map { String(decoding: $0, as: UTF8.self) }) vs \(reference.map { String(decoding: $0, as: UTF8.self) })")
            }
        }
    }

    @Test func inactiveWindowClicksSelectTerminalFirstThenTaskRowsOnTheFirstClick() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        let project = Project.make(name: "Repo", path: "/repo", addedAt: Date())
        let tasks = ["First task", "Second task"].map { title in
            TaskItem.make(project: project.id, title: title, worktreePath: "/wt", model: "sonnet", createdAt: Date(),
                windowId: "window-" + title)
        }
        let terminal = TerminalItem(id: UUID(), projectId: project.id, name: "Terminal", windowId: "terminal-window", createdAt: Date())
        controller.workspace.mutate { $0.items = [.project(project)] }; controller.workspace.mutate { $0.tasks = tasks }; controller.workspace.mutate { $0.terminals = [terminal] }
        controller.focus.browse(.task(tasks[0].id))

        let (host, sidebar) = HostedSidebar.make(controller, size: CGSize(width: 340, height: 500))
        let other = testWindow(contentRect: NSRect(x: 500, y: 0, width: 200, height: 200), styleMask: [.titled])
        other.makeKeyAndOrderFront(nil)
        defer { sidebar.orderOut(nil); other.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        #expect(!sidebar.isKeyWindow)
        let list = try #require(host.firstDescendant(NSTableView.self))
        #expect(list.numberOfRows == 6)
        func click(row: Int, eventNumber: Int) throws {
            // The fixed chrome/footer reduce the viewport. Click a visible row, as a person does.
            list.scrollRowToVisible(row)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            let point = list.convert(NSPoint(x: list.bounds.midX, y: list.rect(ofRow: row).midY), to: nil)
            let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                      timestamp: 0, windowNumber: sidebar.windowNumber,
                                                      context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1))
            let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                                                    timestamp: 0, windowNumber: sidebar.windowNumber,
                                                    context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 0))
            sidebar.sendEvent(down); sidebar.sendEvent(up)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        // OPERATOR heading (no signal, so no Operator row), header, project, terminal, first task, second
        // task — the same type order as the create menu.
        try click(row: 3, eventNumber: 1)
        #expect(controller.focus.selectedTerminalId == terminal.id)

        other.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(!sidebar.isKeyWindow)
        try click(row: 5, eventNumber: 2)
        #expect(controller.focus.selectedTaskId == tasks[1].id)
    }

    /// ↓ peeks: the next row's window is shown, and the task is not marked seen.
    @Test func nativeListArrowKeysPeekAtTheNextRowsWindow() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        let project = Project.make(name: "Repo", path: "/repo", addedAt: Date())
        let tasks = ["First task", "Second task"].map { title in
            TaskItem.make(project: project.id, title: title, worktreePath: "/wt", model: "sonnet", createdAt: Date(),
                windowId: "window-" + title)
        }
        controller.workspace.mutate { $0.items = [.project(project)] }; controller.workspace.mutate { $0.tasks = tasks }
        controller.focus.browse(.task(tasks[0].id))
        let server = RecordingDaemon()
        controller.helper.setDaemonClient(server)
        defer { controller.shutdown() }
        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 340, height: 500), key: true)
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        #expect(list.selectionHighlightStyle == .none)
        #expect(window.makeFirstResponder(list))
        let arrow = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
                                                 isARepeat: false, keyCode: 125))
        list.keyDown(with: arrow)
        turnRunLoop(0.05)
        #expect(controller.focus.selectedTaskId == tasks[1].id)
        #expect(controller.focus.selectedTerminalId == nil)
        #expect(controller.state.tasks == tasks, "peeking writes nothing to the workspace")
        // The peek is a main-actor task: it runs once the test suspends.
        try await server.received("window.activate")
        #expect(server.requests("window.activate").map { $0.params["windowId"] as? String } == ["window-Second task"])
        #expect(server.requests("sessions.markSeen").isEmpty)
    }

    /// ⌘⌫ reaches the list's handler rather than dying in the table: the selected task's Remove
    /// question comes up, and a plain ⌫ asks nothing.
    @Test func commandDeleteRemovesTheSelectedRow() async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Cancel"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let task = try await fixture.addTask(windowId: "alive")
        controller.focus.browse(.task(task.id))
        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 340, height: 500), key: true)
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        #expect(window.makeFirstResponder(list))
        func backspace(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                          timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
                                          isARepeat: false, keyCode: 51))
        }

        window.sendEvent(try backspace([]))
        turnRunLoop(0.05)
        #expect(fixture.prompter.asked.isEmpty, "a plain ⌫ removes nothing")

        window.sendEvent(try backspace(.command))
        #expect(fixture.prompter.asked.isEmpty, "the alert waits for the key event to finish")
        await eventually { !fixture.prompter.asked.isEmpty }
        #expect(fixture.prompter.asked.map(\.message) == ["Remove task “\(task.title)”?"])
        #expect(fixture.prompter.asked.first?.checkbox == "Delete local branch")
        #expect(fixture.prompter.asked.first?.checkboxHelp == task.branch)
    }

    @Test func arrowKeysCrossIntoTheNextOpenProjectAndBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        let (a, b) = (Project.make(name: "a", path: "/a", addedAt: Date()), Project.make(name: "b", path: "/b", addedAt: Date()))
        func task(_ title: String, in project: Project) -> TaskItem {
            TaskItem.make(project: project.id, title: title, worktreePath: "/wt", model: "sonnet", createdAt: Date(),
                windowId: "window-" + title)
        }
        let tasks = [task("a1", in: a), task("a2", in: a), task("b1", in: b), task("b2", in: b)]
        let terminal = TerminalItem(id: UUID(), projectId: b.id, name: "Terminal", windowId: "terminal-window", createdAt: Date())
        controller.workspace.mutate { state in
            state.append(project: a)
            state.append(divider: SidebarDivider(id: UUID(), name: "Work"))
            state.append(project: b)
        }
        controller.workspace.mutate { $0.tasks = tasks }; controller.workspace.mutate { $0.terminals = [terminal] }
        controller.focus.browse(.task(tasks[1].id))

        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 340, height: 500), key: true)
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        #expect(window.makeFirstResponder(list))
        func press(_ keyCode: UInt16, _ character: String) throws {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, characters: character, charactersIgnoringModifiers: character,
                                                   isARepeat: false, keyCode: keyCode))
            window.sendEvent(key)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        // A divider and project b's header sit between a2 and b's terminal: the arrow steps over the
        // divider and stops on the header, as a Finder outline stops on a folder.
        try press(125, "\u{F701}")
        #expect(controller.focus.selection == .project(b.id))
        try press(125, "\u{F701}")
        #expect(controller.focus.selectedTerminalId == terminal.id)
        try press(126, "\u{F700}")
        #expect(controller.focus.selection == .project(b.id))
        try press(126, "\u{F700}")
        #expect(controller.focus.selectedTaskId == tasks[1].id)
        #expect(controller.helper.daemon == nil)
    }

    /// ↩ on a header folds and opens it; ⌘↩ and ← → do nothing. A header shows no window and raises
    /// nothing, and ⌘⌫ on one removes nothing.
    @Test func returnFoldsAndOpensAHeader() async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Cancel"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller, project = fixture.project
        let task = try await fixture.addTask(windowId: "work")
        let server = RecordingDaemon()
        controller.helper.setDaemonClient(server)
        #expect(task.projectId == project.id)
        controller.focus.browse(.project(project.id))

        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 340, height: 500), key: true)
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        #expect(window.makeFirstResponder(list))
        func press(_ keyCode: UInt16, _ character: String, _ flags: NSEvent.ModifierFlags = []) throws {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                   timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, characters: character, charactersIgnoringModifiers: character,
                                                   isARepeat: false, keyCode: keyCode))
            window.sendEvent(key)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        func collapsed() -> Bool? { controller.state.project(id: project.id)?.collapsed }

        try press(123, "\u{F702}")
        #expect(collapsed() == false, "← folds nothing")
        try press(36, "\r", .command)
        #expect(collapsed() == false, "⌘↩ folds nothing")
        try press(36, "\r")
        #expect(collapsed() == true, "↩ folds an open header")
        try press(124, "\u{F703}")
        #expect(collapsed() == true, "→ opens nothing")
        try press(36, "\r")
        #expect(collapsed() == false, "↩ opens a folded one")
        #expect(controller.focus.selection == .project(project.id))
        #expect(server.requests.filter { $0.method.hasPrefix("window.") }.isEmpty, "a header raises nothing")

        try press(51, "\u{7F}", .command)
        turnRunLoop(0.05)
        #expect(fixture.prompter.asked.isEmpty, "⌘⌫ removes nothing from a header")
        #expect(controller.state.projects.map(\.id) == [project.id])
    }

    @Test(arguments: [Provider.git, .none])
    func returnOnAnEmptyProjectHeadingPresentsItsMainSheet(provider: Provider) async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "Cancel"))
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        var project = fixture.project; project.provider = provider
        controller.workspace.mutate { $0.items = [.project(project)] }
        controller.focus.browse(.project(project.id))
        let (host, window) = HostedSidebar.make(controller, key: true)
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        #expect(window.makeFirstResponder(list))
        window.sendEvent(try #require(keyDown("\r", code: 36, in: window)))
        #expect(await eventually(describing: "Return opens the project's main form") {
            controller.panes.name != nil || !controller.panes.drafts.isEmpty
        })
        if case .newTask(let model)? = controller.panes.drafts.first?.form {
            #expect(provider != .none)
            #expect(model.project.id == project.id)
            #expect(controller.focus.selection == .draft(model.id), "the new draft is chosen")
        } else if case .newTerminal(let target, _)? = controller.panes.name?.question {
            #expect(provider == .none)
            #expect(target.id == project.id)
        } else {
            Issue.record("expected New Task or New Terminal")
        }
        #expect(controller.state.project(id: project.id)?.collapsed == false)
    }

    /// A project's heading in the Operator's section is a label: Return folds it there, opens no sheet and leaves the
    /// project's own fold.
    @Test func returnOnAnOperatorProjectHeadingFoldsItThere() async throws {
        let controller = AppController(preferences: .scratch())
        try controller.workspace.load()
        defer { controller.shutdown() }
        var world = SignalWorld(); _ = world.workingTask(signal: world.signal())
        world.state.operatorOpen = true
        controller.workspace.mutate { $0 = world.state }
        controller.focus.browse(.operatorProject(world.project.id))
        let (host, window) = HostedSidebar.make(controller, key: true)
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        #expect(window.makeFirstResponder(list))
        window.sendEvent(try #require(keyDown("\r", code: 36, in: window)))
        #expect(await eventually(describing: "Return folds the heading") { controller.state.operatorFolded == [world.project.id] })
        #expect(controller.panes.lists.isEmpty && controller.panes.drafts.isEmpty)
        #expect(controller.state.project(id: world.project.id)?.collapsed == false)
        #expect(controller.focus.selection == .operatorProject(world.project.id))
    }

    @Test func returnOnEmptyHeadingsPresentsNothingWhileLocked() async throws {
        let controller = AppController(preferences: .scratch())
        defer { controller.shutdown() }
        var world = SignalWorld(); _ = world.workingTask(signal: world.signal())
        controller.workspace.mutate { $0 = world.state }
        #expect(!controller.canChangeWorkspace)
        for row in [RowSelection.project(world.project.id), .operatorProject(world.project.id)] {
            controller.focus.browse(row)
            controller.activateSelection()
        }
        await Task.yield()
        #expect(controller.panes.lists.isEmpty && controller.panes.drafts.isEmpty)
        #expect(controller.state.operatorFolded.isEmpty)
    }

    @Test func finalBranchRefreshUsesTheLatestInputs() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("first"), second = dir.appendingPathComponent("second")
        try await BackgroundWork.run {
            for (url, branch) in [(first, "first"), (second, "second")] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try GitRunner.hermetic().run(["init", "-q", "-b", branch], in: url.path)
            }
        }
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        let old = Project.make(name: "Old", path: first.path, addedAt: Date())
        let new = Project.make(name: "New", path: second.path, addedAt: Date())
        controller.workspace.mutate { $0.items = [.project(old)] }
        controller.checkouts.refresh()
        controller.workspace.mutate { $0.items = [.project(new)] }
        await controller.checkouts.refresh().value
        #expect(controller.checkouts.projectBranch == [new.id: "second"])
    }

    @Test func aDividerIsDrawnAsItsOwnRowBetweenTheProjectsItSeparates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        let (a, b) = (Project.make(name: "a", path: "/a", addedAt: Date(), collapsed: true), Project.make(name: "b", path: "/b", addedAt: Date(), collapsed: true))
        controller.workspace.mutate { state in
            state.append(project: a)
            state.append(divider: SidebarDivider(id: UUID(), name: "Work"))
            state.append(project: b)
        }

        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 340, height: 500))
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        // OPERATOR heading, header, project a, the divider, project b. Both projects are collapsed, so nothing else.
        #expect(list.numberOfRows == 5)
    }

    /// With no project, a block under PROJECTS says what to add and offers the header's own action;
    /// it goes with the first project, and a divider alone does not count as one.
    @Test func anEmptySidebarOffersToAddAProject() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        controller.workspace.mutate { $0.append(divider: SidebarDivider(id: UUID(), name: "Work")) }

        let (host, window) = HostedSidebar.make(controller, size: CGSize(width: 340, height: 500))
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 0 } ?? false }
        let list = try #require(host.firstDescendant(NSTableView.self))
        // OPERATOR heading, header, the block, the divider.
        #expect(list.numberOfRows == 4)

        controller.workspace.mutate { $0.append(project: Project.make(name: "a", path: "/a", addedAt: Date(), collapsed: true)) }
        settle(host, for: 0.05) // Absence: the row count is the same before and after.
        // OPERATOR heading, header, the divider, project a.
        #expect(list.numberOfRows == 4)
        #expect(controller.state.projects.count == 1)
    }

    /// The block's button is the header's "Add Project…": it asks for a folder.
    @Test func theEmptySidebarsButtonAsksForAFolder() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let block = SidebarEmptyState(controller: fixture.controller)
        #expect(block.canAdd)
        block.add()
        // The button starts the add in a `Task`, which asks once the test suspends.
        await eventually { !fixture.prompter.folderPrompts.isEmpty }
        #expect(fixture.prompter.folderPrompts == ["Add Project"])
    }

    /// Lays out and delivers events in an async test, where `RunLoop.run(until:)` cannot be called
    /// directly.
    private func turnRunLoop(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
}
