import AppKit
import SwiftUI
import Testing
import AiTermUI
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// A row that stands open on its work, in the real sidebar: what opens and closes it, and what a click in it does.
@MainActor @Suite(.serialized) struct RowPaneTests {
    /// A hosted sidebar with a working task, `neighbours` after it and a terminal, all in one project.
    @MainActor private final class World {
        let controller = AppController(preferences: .scratch(), activateIterm: {})
        let task: TaskItem, others: [TaskItem], terminal: TerminalItem
        var tab: SessionInfo
        private(set) var host = NSView(), window = NSWindow()

        init(jobs: [WorkItem], neighbours: Int = 2) throws {
            try controller.workspace.load()
            let project = Project.make(name: "Repo")
            task = TaskItem.make(project: project.id, title: "Source", windowId: "w")
            others = (0..<neighbours).map { TaskItem.make(project: project.id, title: "Neighbour \($0)", windowId: "n\($0)") }
            terminal = TerminalItem(id: UUID(), projectId: project.id, name: "Shell", windowId: "t", createdAt: Date())
            tab = SessionInfo.make("worker", window: "w", task: task.id, state: .working)
            tab.work = jobs
            let tasks = [task] + others, terminals = [terminal]
            controller.workspace.mutate { state in state.append(project: project); state.tasks = tasks; state.terminals = terminals }
            controller.helper.itermConnection = .connected(version: nil)
            controller.live.handle(.sessionOpened(tab))
            var shell = SessionInfo.make("shell", window: "t", state: .working)
            shell.terminalId = terminal.id.uuidString; shell.work = jobs
            controller.live.handle(.sessionOpened(shell))
        }

        var source: RowSelection { .task(task.id) }
        var activity: RowActivity { controller.activity }
        var table: NSTableView { host.firstDescendant(NSTableView.self)! }

        func show(size: CGSize = CGSize(width: 400, height: 700), key: Bool = false) {
            let (host, window) = HostedSidebar.make(controller, size: size, key: key)
            self.host = host; self.window = window
            settle(host) { host.firstDescendant(NSTableView.self).map { $0.numberOfRows > 3 } ?? false }
            settle(host, for: 0.1)
        }

        func close() { window.close(); controller.shutdown() }

        /// The buttons VoiceOver reaches, by what they are called.
        func buttons(_ label: String) -> [NSObject] {
            // The list's rows, which the hosting view's own tree leaves to AppKit.
            let cells = table.subviews.flatMap { $0.descendants(NSView.self) }.filter { String(describing: type(of: $0)).contains("ListTableCellView") }
            return cells.flatMap(AccessibilityTree.elements).filter {
                AccessibilityTree.role(of: $0) == NSAccessibility.Role.button.rawValue && AccessibilityTree.label(of: $0)?.hasPrefix(label) == true
            }
        }

        /// Where the buttons called `label` stand in the window, down the sidebar.
        func frames(_ label: String) throws -> [CGRect] {
            try AccessibilityTree.with {
                settle(host, timeout: 2) { !buttons(label).isEmpty }
                return try buttons(label).map { window.convertFromScreen(try #require(AccessibilityTree.frame(of: $0))) }.sorted { $0.midY > $1.midY }
            }
        }

        func click(_ point: CGPoint) throws {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
            settle(host, for: 0.1)
        }

        /// A real click in the middle of the button called `label`, the `index`th of that name down the sidebar.
        func click(_ label: String, _ index: Int = 0) throws {
            let frames = try frames(label)
            try #require(frames.indices.contains(index), "\(label): \(frames.count) found")
            try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
        }

        /// The table row `selection` is drawn in, in the table's coordinates.
        func row(_ index: Int) -> CGRect { table.rect(ofRow: index) }
    }

    private static let job = WorkItem(kind: .shell, text: "make test", holdsTurn: false, displayLabel: "Run the tests")
    private static func servers(_ count: Int) -> [WorkItem] {
        (0..<count).map { WorkItem(kind: .shell, text: "serve \($0)", holdsTurn: false, displayLabel: "Serve \($0)", port: 3000 + $0) }
    }

    /// Rows: OPERATOR, PROJECTS, the project, its terminal, the source, its neighbours.
    private static let sourceRow = 4

    @Test func aClickOnTheMarkOpensItsRowAloneAndSelectsNothing() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        world.show()
        let closed = world.row(Self.sourceRow).height
        #expect(world.activity.open == nil)
        // The terminal's mark is the first, the source's the second.
        try world.click("Show activity", 1)
        #expect(world.activity.open == world.source && world.activity.tab == .now)
        #expect(world.row(Self.sourceRow).height > closed)
        #expect(world.controller.focus.selection == nil, "the mark is no click on its row")
        try world.click("Show activity", 0)
        #expect(world.activity.open == .terminal(world.terminal.id), "one row stands open at a time")
        #expect(abs(world.row(Self.sourceRow).height - closed) < 1)
        try world.click("Close activity")
        #expect(world.activity.open == nil && world.controller.focus.selection == nil)
    }

    @Test func aRowWithNothingToShowHasNoButton() throws {
        let world = try World(jobs: [])
        defer { world.close() }
        world.show()
        AccessibilityTree.with { #expect(world.buttons("Show activity").isEmpty) }
    }

    @Test func escapeClosesIt() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        world.show(key: true)
        world.window.makeFirstResponder(world.table)
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.1)
        world.window.sendEvent(try #require(keyDown("\u{1b}", code: 53, in: world.window)))
        settle(world.host) { world.activity.open == nil }
        #expect(world.activity.open == nil)
    }

    /// A fold and what it unfolds are the pane's own; what the pane says belongs to the row.
    @Test func aFoldChoosesNothingAndTheWordsChooseTheRow() throws {
        let world = try World(jobs: [Self.job] + Self.servers(3))
        defer { world.close() }
        world.show()
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.1)
        let folded = world.row(Self.sourceRow).height
        try world.click("3 servers")
        #expect(world.activity.unfolded == [.servers] && world.controller.focus.selection == nil)
        #expect(world.row(Self.sourceRow).height > folded)
        // The job's line, in the "Working" card under the header.
        let row = world.host.convert(world.row(Self.sourceRow), from: world.table)
        let y = row.minY + RowDistance.within.above(.standard) + Size.row + Space.gap + Typography.section.nsFont.pointSize + Space.base + Size.control
        try world.click(world.host.convert(CGPoint(x: row.midX, y: y), to: nil))
        #expect(world.controller.focus.selection == world.source)
        #expect(world.activity.open == world.source, "choosing the row leaves it open")
    }

    /// An idle task opens on its history, with its tabs; a terminal keeps none, so it has no tabs.
    @Test func aTaskWithAHistoryHasTabsAndATerminalNone() async throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        world.controller.history.start()
        await world.controller.history.settled()
        world.tab.work = []; world.tab.state = .idle
        var shell = SessionInfo.make("shell", window: "t", state: .idle)
        shell.terminalId = world.terminal.id.uuidString
        world.controller.helper.handle(.snapshot(DaemonSnapshot(protocolVersion: 1, connected: true, sessions: [world.tab, shell], usage: .empty)))
        for turn in 0..<4 {
            world.tab.state = .working
            world.tab.turn = TurnInfo(id: "\(turn)", at: Date().timeIntervalSince1970, by: .prompt, text: "Prompt \(turn)")
            world.controller.live.handle(.sessionChanged(world.tab))
            world.tab.state = .idle
            world.controller.live.handle(.sessionChanged(world.tab))
        }
        world.show()
        try world.click("Show activity", 0)
        #expect(world.activity.open == world.source && world.activity.tab == .history)
        let history = world.row(Self.sourceRow).height
        AccessibilityTree.with { for tab in ["Now", "History", "Timeline"] { #expect(world.buttons(tab).count == 1, "\(tab)") } }
        try world.click("Now")
        #expect(world.activity.tab == .now && world.controller.focus.selection == nil)
        #expect(world.row(Self.sourceRow).height < history)
        try world.click("Timeline")
        #expect(world.activity.tab == .timeline && world.host.firstDescendant(TimelineTrackingView.self) != nil)

        shell.state = .working; shell.work = [Self.job]
        world.controller.live.handle(.sessionChanged(shell))
        settle(world.host, for: 0.1)
        world.activity.show(.terminal(world.terminal.id), on: .now)
        settle(world.host, for: 0.1)
        #expect(try world.frames("Close activity").count == 1)
        AccessibilityTree.with { #expect(world.buttons("History").isEmpty) }
    }

    /// The question shrinks to nothing when iTerm2 is gone, since the last sessions stay; work that ends closes the row,
    /// and it stays closed when there is work again.
    @Test func aLostConnectionDropsTheQuestionAndEndedWorkClosesTheRow() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        world.tab.state = .needsInput; world.tab.statusDetail = "Allow access?"
        world.controller.live.handle(.sessionChanged(world.tab))
        world.show()
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.1)
        let asking = world.row(Self.sourceRow).height
        world.controller.helper.itermConnection = .helperUnreachable
        settle(world.host) { world.row(Self.sourceRow).height < asking }
        #expect(world.row(Self.sourceRow).height < asking && world.activity.open == world.source)
        world.tab.work = []
        world.controller.live.handle(.sessionChanged(world.tab))
        settle(world.host) { world.activity.open == nil }
        #expect(world.activity.open == nil)
        world.tab.work = [Self.job]
        world.controller.live.handle(.sessionChanged(world.tab))
        settle(world.host, for: 0.1)
        #expect(world.activity.open == nil)
    }

    @Test func aRowBeingRemovedAndAFoldedProjectCloseIt() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        world.show()
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.1)
        world.controller.teardown.seedSnapshotState(.removing, of: world.task.id)
        settle(world.host) { world.activity.open == nil }
        #expect(world.activity.open == nil)
        world.controller.teardown.seedSnapshotState(nil, of: world.task.id)
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.1)
        world.controller.workspace.mutate { state in
            guard let index = state.items.firstIndex(where: { if case .project = $0 { true } else { false } }),
                  case .project(var project) = state.items[index] else { return }
            project.collapsed = true
            state.items[index] = .project(project)
        }
        settle(world.host) { world.activity.open == nil }
        #expect(world.activity.open == nil)
    }

    /// Opened at the bottom, the list scrolls until the row is whole; taller than the list it takes the list's height,
    /// its header in view, and scrolls what it says inside.
    @Test(arguments: [3, 30])
    func theListShowsTheWholeRow(jobs: Int) throws {
        let world = try World(jobs: (0..<jobs).map { WorkItem(kind: .shell, text: "run \($0)", holdsTurn: false, displayLabel: "Run \($0)") }, neighbours: 3)
        defer { world.close() }
        world.show(size: CGSize(width: 400, height: 560))
        let clip = try #require(world.table.enclosingScrollView?.contentView)
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.4)
        let row = world.row(Self.sourceRow)
        #expect(row.height <= clip.bounds.height, "\(row.height) in \(clip.bounds.height)")
        #expect(clip.documentVisibleRect.insetBy(dx: 0, dy: -0.5).contains(row), "\(row) in \(clip.documentVisibleRect)")
        let inner = world.host.descendants(NSScrollView.self).filter { $0.contentView !== clip }
        #expect(inner.isEmpty == (jobs == 3), "only a pane taller than the list scrolls inside")
    }

    /// A long turn that ended in a question does not hold the pane: all of it scrolls.
    @Test func aQuestionUnderALongTurnScrollsAlong() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        var prompt = TaskEvent(.turnBegan, at: 1, tab: "s", id: "1", text: "Go"); prompt.by = .prompt
        let story = [prompt] + (0..<30).map { TaskEvent(.jobStarted, at: Double($0 + 2), tab: "s", id: "j\($0)", text: "run \($0)") }
            + [TaskEvent(.inputAsked, at: 60, tab: "s", id: "q", text: "Go on?")]
        world.activity.drawnTimeline = TaskTimeline([TaskEvent(.taskOpened, at: 0), TaskEvent(.tabOpened, at: 0.5, tab: "s")] + story)
        world.show(size: CGSize(width: 400, height: 560))
        world.activity.show(world.source, on: .history)
        settle(world.host, for: 0.4)
        let clip = try #require(world.table.enclosingScrollView?.contentView)
        let inner = try #require(world.host.descendants(NSScrollView.self).first { $0.contentView !== clip })
        let content = try #require(inner.documentView)
        #expect(content.frame.height > 32 * Size.control, "the question and its turn are inside the scroll view")
        #expect(inner.frame.height > clip.bounds.height / 2)
    }

    /// In a low list at the largest size, the lowest a window leaves included, the oldest stop is still reached under a
    /// question: the pane scrolls to its end, and the list to the pane, with the row open all along.
    @Test(arguments: [120.0, 180, 260]) func inALowListTheOldestStopIsReached(height: Double) throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        var turns: [TaskEvent] = [TaskEvent(.taskOpened, at: 0)]
        for index in 1...4 {
            var prompt = TaskEvent(.turnBegan, at: Double(index * 10), tab: "s", id: "\(index)", text: "Prompt \(index)"); prompt.by = .prompt
            turns += [prompt] + (index == 4 ? [] : [TaskEvent(.turnEnded, at: Double(index * 10 + 5), tab: "s", id: "\(index)")])
        }
        world.activity.drawnTimeline = TaskTimeline(turns + [TaskEvent(.inputAsked, at: 50, tab: "s", id: "q", text: "Go on?")])
        world.controller.preferences.interfaceSize = .extraLarge
        let scale = InterfaceSize.extraLarge.scale
        world.show(size: CGSize(width: scale(360), height: 700))
        let list = try #require(world.table.enclosingScrollView), clip = list.contentView
        world.window.setContentSize(NSSize(width: world.host.frame.width, height: 700 - clip.bounds.height + height))
        settle(world.host, for: 0.2)
        world.activity.show(world.source, on: .history)
        settle(world.host, for: 0.5)
        let inner = try #require(world.host.descendants(NSScrollView.self).first { $0.contentView !== clip })
        let content = try #require(inner.documentView)
        #expect(content.frame.height > 7 * scale(Size.control), "the question scrolls along")
        inner.contentView.scroll(to: NSPoint(x: 0, y: content.frame.height - inner.contentView.bounds.height))
        inner.reflectScrolledClipView(inner.contentView)
        let foot = world.table.convert(inner.bounds, from: inner).maxY
        clip.scroll(to: NSPoint(x: 0, y: max(0, foot - clip.bounds.height)))
        list.reflectScrolledClipView(clip)
        settle(world.host, for: 0.3)
        #expect(world.activity.open == world.source)
        let line = CGRect(x: 0, y: content.frame.height - scale(Size.control), width: 10, height: scale(Size.control))
        let seen = world.table.convert(content.convert(line, to: nil), from: nil)
        #expect(clip.documentVisibleRect.insetBy(dx: -1, dy: -1).contains(CGRect(x: 1, y: seen.minY, width: 1, height: seen.height)),
                "the last line \(seen) in \(clip.documentVisibleRect)")
    }

    /// Without the mouse: → opens the selected row, ← and → move among its tabs, Escape closes it, and Return was not
    /// needed, so iTerm2 stays where it is. A row with nothing to show leaves the key alone.
    @Test func theKeyboardOpensTheSelectedRow() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        var prompt = TaskEvent(.turnBegan, at: 1, tab: "s", id: "1", text: "Go"); prompt.by = .prompt
        world.activity.drawnTimeline = TaskTimeline([prompt])
        world.controller.focus.browse(.terminal(world.terminal.id))
        world.show(key: true)
        world.window.makeFirstResponder(world.table)
        func press(_ characters: String, _ code: UInt16) throws {
            world.window.sendEvent(try #require(keyDown(characters, code: code, in: world.window)))
            settle(world.host, for: 0.1)
        }
        try press("\u{F702}", 123)
        #expect(world.activity.open == nil)
        try press("\u{F701}", 125)
        #expect(world.controller.focus.selection == world.source)
        try press("\u{F703}", 124)
        #expect(world.activity.open == world.source && world.activity.tab == .now)
        try press("\u{F703}", 124)
        #expect(world.activity.tab == .history)
        try press("\u{F702}", 123)
        #expect(world.activity.tab == .now)
        try press("\u{1b}", 53)
        #expect(world.activity.open == nil && world.controller.focus.selection == world.source)
        #expect(!world.controller.stepActivity(-1))
        world.controller.focus.browse(.task(world.others[0].id))
        world.activity.drawnTimeline = nil
        #expect(!world.controller.stepActivity(1) && world.activity.open == nil)
    }

    /// An open terminal has no tabs, so → goes on to the row selected beside it; ← does nothing.
    @Test func theKeyboardGoesOnFromAnOpenTerminal() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        world.show()
        world.activity.show(.terminal(world.terminal.id), on: .now)
        world.controller.focus.browse(world.source)
        #expect(!world.controller.stepActivity(-1) && world.activity.open == .terminal(world.terminal.id))
        #expect(world.controller.stepActivity(1) && world.activity.open == world.source)
        world.activity.show(.terminal(world.terminal.id), on: .now)
        world.controller.focus.browse(.terminal(world.terminal.id))
        #expect(!world.controller.stepActivity(1))
    }

    /// A click gives the tabs the keyboard: ← and → move among them and choose no row, ↑ and ↓ move through the sidebar as
    /// before, Escape closes the row.
    @Test func theArrowsMoveAmongTheTabs() throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        var prompt = TaskEvent(.turnBegan, at: 1, tab: "s", id: "1", text: "Go"); prompt.by = .prompt
        world.activity.drawnTimeline = TaskTimeline([prompt])
        world.controller.focus.browse(.task(world.others[0].id))
        world.show(key: true)
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.2)
        try world.click("Now")
        func press(_ characters: String, _ code: UInt16) throws {
            world.window.sendEvent(try #require(keyDown(characters, code: code, in: world.window)))
            settle(world.host, for: 0.1)
        }
        try press("\u{F703}", 124)
        #expect(world.activity.tab == .history)
        try press("\u{F703}", 124)
        #expect(world.activity.tab == .timeline)
        try press("\u{F702}", 123)
        #expect(world.activity.tab == .history)
        #expect(world.controller.focus.selection == .task(world.others[0].id))
        // The other arrows stay the sidebar's.
        try press("\u{F701}", 125)
        #expect(world.controller.focus.selection == .task(world.others[1].id) && world.activity.tab == .history)
        try press("\u{1b}", 53)
        #expect(world.activity.open == nil)
    }

    /// Its header gone from the list, the row closes; what the person scrolled to stays under their pointer.
    @Test func scrollingItsHeaderAwayClosesIt() throws {
        let world = try World(jobs: (0..<8).map { WorkItem(kind: .shell, text: "run \($0)", holdsTurn: false, displayLabel: "Run \($0)") }, neighbours: 12)
        defer { world.close() }
        world.show(size: CGSize(width: 400, height: 560))
        let list = try #require(world.table.enclosingScrollView), clip = list.contentView
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.3)
        func scroll(_ y: CGFloat) { clip.scroll(to: NSPoint(x: 0, y: y)); list.reflectScrolledClipView(clip); settle(world.host, for: 0.2) }
        scroll(world.row(Self.sourceRow).minY + 20)
        #expect(world.activity.open == world.source, "part of its header is still there")
        scroll(world.row(Self.sourceRow).maxY - 20)
        #expect(world.activity.open == nil)
    }

    /// The mark and the title stay where they were, and the row's ground reaches the list's edges.
    @Test(arguments: InterfaceSize.allCases)
    func openingMovesNeitherTheMarkNorTheTitle(size: InterfaceSize) throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        world.controller.preferences.interfaceSize = size
        world.show(size: CGSize(width: size.scale(360), height: size.scale(700)))
        let before = try #require(try world.frames("Show activity").last)
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.3)
        let after = try #require(try world.frames("Close activity").first)
        // The button that closes it reaches over the chevron too, from the mark's own trailing edge.
        #expect(abs(before.maxX - after.maxX) < 0.6 && abs(before.midY - after.midY) < 0.6, "\(before) then \(after)")
        #expect(abs(after.width - before.width - size.scale(Size.chevron) - 2 * size.scale(Space.tight)) < 0.6, "\(before) then \(after)")
        #expect(before.width == size.scale(Size.slot) || before.width == size.scale(Size.slot) + 2 * size.scale(Space.tight))
    }

    /// Eight lines of work, and a list with rows enough to scroll.
    private func long(neighbours: Int) throws -> (World, NSClipView) {
        let jobs = (0..<8).map { WorkItem(kind: .shell, text: "run \($0)", holdsTurn: false, displayLabel: "Run \($0)") }
        let world = try World(jobs: jobs, neighbours: neighbours)
        var prompt = TaskEvent(.turnBegan, at: 1, tab: "s", id: "1", text: "Go"); prompt.by = .prompt
        world.activity.drawnTimeline = TaskTimeline([prompt])
        world.show(size: CGSize(width: 400, height: 700))
        return (world, try #require(world.table.enclosingScrollView?.contentView))
    }

    /// With room under it the header stays where the row stood, also when the row open above it closes.
    @Test func theHeaderKeepsItsPlace() throws {
        let (world, clip) = try long(neighbours: 12)
        defer { world.close() }
        clip.scroll(to: NSPoint(x: 0, y: 40)); world.table.enclosingScrollView?.reflectScrolledClipView(clip)
        settle(world.host, for: 0.1)
        func top(_ row: Int) -> CGFloat { world.row(row).minY - clip.bounds.minY }
        let source = top(Self.sourceRow)
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.4)
        #expect(abs(top(Self.sourceRow) - source) < 1)
        world.activity.close()
        settle(world.host, for: 0.3)
        #expect(abs(top(Self.sourceRow) - source) < 1)

        let above = Self.sourceRow + 5, below = above + 2
        clip.scroll(to: NSPoint(x: 0, y: world.row(above).minY - 20)); world.table.enclosingScrollView?.reflectScrolledClipView(clip)
        settle(world.host, for: 0.1)
        world.activity.show(.task(world.others[4].id), on: .history)
        settle(world.host, for: 0.4)
        let stood = top(below), closed = world.row(below).height
        world.activity.show(.task(world.others[6].id), on: .history)
        settle(world.host, for: 0.4)
        #expect(world.row(above).height < closed + 1 && world.row(below).height > closed + 50)
        #expect(abs(top(below) - stood) < 1, "\(top(below)), it stood at \(stood)")
    }

    /// Only a pane that would reach past the list's foot stands on it, and only while it would: a shorter tab and
    /// closing it put the header back.
    @Test func aPaneWithoutRoomStandsOnTheFoot() throws {
        let (world, clip) = try long(neighbours: 12)
        defer { world.close() }
        world.controller.live.handle(.sessionChanged(world.tab))
        clip.scroll(to: NSPoint(x: 0, y: 0)); world.table.enclosingScrollView?.reflectScrolledClipView(clip)
        world.window.setContentSize(NSSize(width: 400, height: 700 - clip.bounds.height + 430))
        settle(world.host, for: 0.2)
        func top() -> CGFloat { world.row(Self.sourceRow).minY - clip.bounds.minY }
        let stood = top()
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.4)
        let foot = world.row(Self.sourceRow).maxY
        #expect(top() < stood - 20, "\(top()) of \(stood)")
        #expect(abs(clip.bounds.maxY - foot - Space.base) < 1.5, "\(foot) in \(clip.bounds)")
        world.activity.select(.history)
        settle(world.host, for: 0.4)
        #expect(abs(top() - stood) < 1, "\(top()), it stood at \(stood)")
        world.activity.select(.now)
        settle(world.host, for: 0.4)
        #expect(top() < stood - 20)
        world.activity.close()
        settle(world.host, for: 0.4)
        #expect(abs(top() - stood) < 1, "\(top()), it stood at \(stood)")
    }

    /// In a list with room to spare the pane still ends at its own height, and scrolls.
    @Test func aLongPaneEndsAtItsMost() throws {
        let world = try World(jobs: (0..<30).map { WorkItem(kind: .shell, text: "run \($0)", holdsTurn: false, displayLabel: "Run \($0)") })
        defer { world.close() }
        world.show(size: CGSize(width: 400, height: 1100))
        world.activity.show(world.source, on: .now)
        settle(world.host, for: 0.4)
        let row = world.row(Self.sourceRow).height
        #expect(row >= Size.openRow && row <= Size.openRow + 2 * Space.section, "\(row)")
        #expect(world.host.descendants(NSScrollView.self).contains { $0.documentView !== world.table && $0.frame.height > 100 })
    }

    /// The tabs' names stay whole beside the time at every size, in the narrowest sidebar.
    @Test(arguments: InterfaceSize.allCases) func theTabsKeepTheirNames(size: InterfaceSize) throws {
        let world = try World(jobs: [Self.job])
        defer { world.close() }
        var prompt = TaskEvent(.turnBegan, at: 1, tab: "s", id: "1", text: "Go"); prompt.by = .prompt
        world.activity.drawnTimeline = TaskTimeline([prompt, TaskEvent(.turnEnded, at: 1 + 26 * 3600 + 59 * 60, tab: "s", id: "1")])
        world.controller.preferences.interfaceSize = size
        world.show(size: CGSize(width: size.scale(Size.sidebarMinWidth), height: size.scale(700)))
        world.activity.show(world.source, on: .history)
        settle(world.host, for: 0.3)
        let whole = try ["Now", "History", "Timeline"].map { try #require(try world.frames($0).first).width }
        world.activity.select(.timeline)
        settle(world.host, for: 0.3)
        let widths = try ["Now", "History", "Timeline"].map { try #require(try world.frames($0).first).width }
        #expect(widths == whole)
        #expect(whole[2] > whole[1] && whole[1] > whole[0])
    }

    /// In a low list the lanes scroll, and the time and the line that says what the pointer is over stay under them.
    @Test func aLowListScrollsTheLanesOverTheirReadout() throws {
        let world = try World(jobs: Self.servers(3))
        defer { world.close() }
        func event(_ kind: TaskEvent.Kind, _ at: TimeInterval, _ id: String, _ job: BackgroundJob.Kind? = nil) -> TaskEvent {
            var event = TaskEvent(kind, at: at, tab: "s", id: id, text: id)
            event.job = job; if kind == .turnBegan { event.by = .prompt }
            return event
        }
        world.activity.drawnTimeline = TaskTimeline([event(.turnBegan, 0, "1"), event(.jobStarted, 1, "a", .shell), event(.jobStarted, 2, "b", .agent),
                                                     event(.jobStarted, 3, "c", .monitor), event(.inputAsked, 60, "wait")])
        world.show(size: CGSize(width: 400, height: 440))
        world.activity.show(world.source, on: .timeline)
        settle(world.host, for: 0.4)
        let tracker = try #require(world.host.firstDescendant(TimelineTrackingView.self))
        let lanes = try #require(tracker.enclosingScrollView)
        #expect(lanes.documentView !== world.table, "the lanes have a scroll of their own")
        #expect(abs((lanes.documentView?.bounds.height ?? 0) - tracker.bounds.height) < 1, "which holds the lanes alone")
        #expect(lanes.bounds.height < tracker.bounds.height)
        let shown = lanes.convert(lanes.bounds, to: world.table), row = world.row(Self.sourceRow)
        #expect(row.maxY - shown.maxY >= 2 * Size.control, "\(shown) in \(row)")
    }

    @Test(arguments: InterfaceScale.all)
    func theTimelineFollowsThePointerWithoutTakingClicks(scale: InterfaceScale) throws {
        var server = TaskEvent(.jobStarted, at: 0, tab: "s", id: "server", text: "Preview")
        server.job = .shell; server.port = 3000
        var prompt = TaskEvent(.turnBegan, at: 0, tab: "s", id: "1", text: "Start the server")
        prompt.by = .prompt
        let events = [prompt, server, TaskEvent(.turnEnded, at: 60, tab: "s", id: "1"),
                      TaskEvent(.inputAsked, at: 60, tab: "s", id: "wait", text: "Continue?")]
        func content(_ story: [TaskEvent]) -> AnyView {
            let chart = TimelineChart(lanes: TaskTimeline(story).lanes, now: Date(timeIntervalSince1970: 7200), calendar: .current)
            return AnyView(TaskTimelineView(chart: chart, snapshot: false).interfaceScale(scale))
        }
        let height = TaskTimelineView.height(TaskTimeline(events).lanes, scale: scale)
        let host = testHost(content(events), size: CGSize(width: scale(320), height: height))
        let window = testWindow(hosting: host, orderFront: false)
        defer { window.close() }
        settle(host) { host.firstDescendant(TimelineTrackingView.self)?.plot != nil }
        let tracker = try #require(host.firstDescendant(TimelineTrackingView.self)), plot = try #require(tracker.plot)
        tracker.updateTrackingAreas()
        #expect(tracker.trackingAreas.contains { $0.options.contains([.activeAlways, .mouseMoved, .mouseEnteredAndExited]) })
        #expect(tracker.hitTest(.zero) == nil)
        #expect(plot.rowHeight == scale(Size.control) && abs(tracker.bounds.height - plot.height) < 1)
        func move(_ x: CGFloat, _ y: CGFloat, in tracker: TimelineTrackingView) throws -> TimelineChart.Hit? {
            tracker.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: tracker.convert(NSPoint(x: x, y: y), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)))
            return tracker.selection?.wrappedValue
        }
        let middle = plot.rowHeight / 2, gap = try #require(plot.breaks.first)
        #expect(try move(0, middle, in: tracker) == .name(.input))
        #expect(tracker.scrub?.wrappedValue == nil, "no line over the names")
        let tick = try #require(plot.rows.first?.bars.first)
        #expect(try move(plot.leading + tick.x + tick.width / 2, middle, in: tracker) == .mark(tick))
        // Between bars the hit stays nil while the line follows the pointer.
        #expect(try move(plot.leading + scale(Space.base), middle, in: tracker) == nil)
        #expect(tracker.scrub?.wrappedValue?.x == plot.leading + scale(Space.base))
        // A gap's left edge is the gap's for the line as for the hover.
        #expect(try move(gap.rect.minX, middle, in: tracker) == .gap(gap.stretch))
        #expect(tracker.scrub?.wrappedValue == .init(x: gap.rect.midX, reading: .quiet(gap.stretch)))
        let y = CGFloat(plot.rows.count - 1) * plot.rowHeight + middle, bar = try #require(plot.rows.last?.bars.first)
        #expect(try move(gap.rect.midX, y, in: tracker) == .mark(bar))
        tracker.mouseExited(with: try #require(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        #expect(tracker.selection?.wrappedValue == nil && tracker.scrub?.wrappedValue == nil)
        // A line held over the lanes goes with the data it was read from.
        _ = try move(plot.leading + scale(Space.base), middle, in: tracker)
        var ended = TaskEvent(.jobChanged, at: 7200, tab: "s", id: "server"); ended.state = .done
        host.rootView = content(events + [ended])
        settle(host)
        let next = try #require(host.firstDescendant(TimelineTrackingView.self))
        #expect(next.selection?.wrappedValue == nil && next.scrub?.wrappedValue == nil)
    }
}
