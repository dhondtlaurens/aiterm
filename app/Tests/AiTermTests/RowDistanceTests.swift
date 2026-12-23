import AppKit
import SwiftUI
import AiTermUI
import Testing
@testable import AiTermTestSupport
@testable import AiTermCore
@testable import AiTerm

/// How far the sidebar's rows stand apart: what belongs together close, a group further, a section furthest. The
/// projection decides it from the rows as they are drawn; the list keeps to it at every size.
@MainActor
struct RowDistanceTests {
    /// PROJECTS open on: one, with a task, two, folded over a task, three, with none, the "Later" divider and four.
    private func controller(operatorOpen: Bool = false) throws -> (AppController, [Project], SidebarDivider) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch())
        try controller.workspace.load()
        var projects = ["one", "two", "three", "four"].map { Project.make(name: $0, path: "/" + $0, addedAt: Date()) }
        projects[1].collapsed = true
        let later = SidebarDivider(id: UUID(), name: "Later")
        controller.workspace.mutate { state in
            state.items = projects.prefix(3).map { .project($0) } + [.divider(later), .project(projects[3])]
            state.tasks = projects.prefix(2).map { TaskItem.make(project: $0.id, title: "Task", worktreePath: "/wt", model: "sonnet", createdAt: Date()) }
            if operatorOpen { state.operatorSession = OperatorSession(createdAt: Date()); state.operatorOpen = true }
        }
        controller.focus.browse(nil)
        return (controller, projects, later)
    }

    @Test func aGroupStartsAfterAnothersRowsAndAtADivider() throws {
        let (controller, projects, later) = try controller()
        #expect(projects.map { controller.rows.distance(of: $0.id) } == [.within, .group, .within, .within],
                "only the project after an open one's rows starts a group")
        #expect(controller.rows.distance(of: later.id) == .group)
        #expect(controller.rows.projectsDistance == .headings, "nothing is drawn under the folded Operator")
    }

    /// Folding the project above takes the group's distance away.
    @Test func foldingAProjectBringsTheNextOneNear() throws {
        let (controller, projects, _) = try controller()
        controller.workspace.mutate { $0.updateProject(id: projects[0].id) { $0.collapsed = true } }
        #expect(controller.rows.distance(of: projects[1].id) == .within)
    }

    /// A divider right under the section's heading belongs to it.
    @Test func aDividerAtTheTopStandsWithItsHeading() throws {
        let (controller, _, later) = try controller()
        controller.workspace.mutate { state in state.items = [.divider(later)] + state.items.filter { $0 != .divider(later) } }
        #expect(controller.rows.distance(of: later.id) == .within)
    }

    @Test func theOpenOperatorsRowsPartTheSections() throws {
        let (controller, _, _) = try controller(operatorOpen: true)
        #expect(controller.rows.projectsDistance == .headings, "open with nothing in it, the headings stand together")
        let signal = Signal(name: "Tickets", createdAt: Date(), start: SignalTrigger(source: .jira, query: "labels = operator"),
                            done: SignalTrigger(source: .jira, query: "status = Done"), work: SignalWork(prompt: "Work"),
                            agents: [.init(agent: .claude, model: "opus", reasoning: nil)], finish: SignalFinish(then: .keep))
        controller.workspace.mutate { state in
            state.signals = [signal]
            state.tasks[0].signalTask = .make(signal: signal, item: .ticket(site: "https://jira.example", key: "PAY-1"), startedAt: Date())
            state.tasks[0].signalTask?.phase = .working
        }
        #expect(controller.rows.projectsDistance == .section)
    }

    /// The table's rows: each as tall as what it draws and its distance, the first `Space.base` under the title bar.
    @Test(arguments: [InterfaceSize.standard, .large, .extraLarge])
    func theListKeepsTheDistances(size: InterfaceSize) throws {
        let (controller, _, _) = try controller()
        controller.preferences.interfaceSize = size
        let scale = size.scale
        let host = testHost(SidebarView(controller: controller), size: CGSize(width: scale(Size.sidebarMinWidth), height: scale(700)))
        let window = testWindow(contentRect: host.frame, styleMask: [.titled])
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTableView.self)?.numberOfRows ?? 0 == 8 }
        let table = try #require(host.firstDescendant(NSTableView.self))
        let heights = (0..<table.numberOfRows).map { table.rect(ofRow: $0).height }
        let heading = Size.menuRow, project = Size.projectRow
        // OPERATOR, PROJECTS, one, its task, two, three, Later, four.
        let drawn: [(CGFloat, RowDistance)] = [(heading, .within), (heading, .headings), (project, .within), (Size.row, .within),
                                               (project, .group), (project, .within), (heading, .group), (project, .within)]
        let expected = drawn.map { scale($0.0) + scale($0.1.points) }
        #expect(zip(heights, expected).allSatisfy { abs($0 - $1) < 0.6 }, "at \(size): \(heights), not \(expected)")
        let titlebar = NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height
        let first = host.convert(table.rect(ofRow: 0), from: table).minY + RowDistance.within.above(scale)
        #expect(abs(first - titlebar - scale(Space.base)) < 0.6, "at \(size) the first row is \(first - titlebar) pt under the title bar")
    }
}
