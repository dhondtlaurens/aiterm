import AppKit
import SwiftUI
import AiTermUI
import Testing
import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// What closes a form in the pane window, and what only hands the keyboard back.
@MainActor
@Suite(.serialized) struct FormClosingTests {
    /// ⎋ on New Task's second step, with no list open, in the pane window as a draft: the keyboard goes back to the
    /// sidebar and the draft stays — not a step back, and not a cancel.
    @Test func escapeOnADraftsSecondStepLeavesIt() async {
        let model = TaskCreationModel(project: .make(), draft: TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "m", reasoning: nil),
                                      context: .scratch(git: NoPickerGit()), searchIssues: { _ in [] }, createTask: { _ in })
        model.draft.setTitle("Fix the login form")
        final class Closes { var left = 0, cancelled = 0 }
        let closes = Closes()
        let close = FormClose(cancel: { closes.cancelled += 1 }, done: {}, leave: { closes.left += 1 })
        let host = NSHostingView(rootView: NewTaskSheet(model: model).seeded(step: 2).environment(\.formClose, close))
        host.frame = NSRect(x: 0, y: 0, width: Sheet.width, height: Sheet.height)
        let window = testWindow(hosting: host, styleMask: [.titled])
        defer { window.orderOut(nil) }
        settle(host)
        if let field = host.firstDescendant(NSTextField.self) { window.makeFirstResponder(field) }
        settle(host)
        _ = window.performKeyEquivalent(with: keyDown("\u{1b}", code: 53, in: window)!)
        await eventually(describing: "the draft to hand the keyboard back") {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            return closes.left == 1
        }
        #expect(closes.cancelled == 0)
        #expect(model.step == 2, "not a step back")
    }

    /// Edit Signal… from the signals list opens that signal's form as a draft; closed, the list is there again.
    @Test func editFromTheSignalsListOpensItsDraftAndComesBack() async throws {
        var world = SignalWorld(); let id = world.signal(name: "Plan tickets")
        let controller = AppController(preferences: .scratch())
        try controller.workspace.load()
        defer { controller.shutdown() }
        controller.workspace.mutate { $0 = world.state }
        controller.presentSignals(.operator)
        guard case .signals(let list)? = controller.panes.lists[.signals(.operator)]?.model else { Issue.record("no signals list"); return }
        list.edit(id)
        guard case .signal(let model)? = controller.panes.drafts.first?.form else { Issue.record("no signal draft"); return }
        #expect(model.isEditing && model.name == "Plan tickets")
        #expect(controller.focus.selection == .draft(model.id))
        controller.panes.close(model.id)
        #expect(controller.focus.selection == .list(.signals(.operator)))
    }
}
