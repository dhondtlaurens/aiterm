import AppKit
import Foundation
import Testing
import AiTermUI
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The pane window the drafts stand in: one hosting view per draft, swapped as the selection moves, each form coming
/// back with the field it was left in, and the window stepping back for any other row.
@MainActor @Suite(.blocking) struct PaneWindowTests {
    private func paneWindow(_ controller: AppController) -> PaneWindow {
        let pane = PaneWindow(controller: controller) {
            testWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 760), styleMask: [.titled])
        }
        controller.focus.pane = pane
        return pane
    }

    /// The text fields of the form `id` stands for, in order, once it has drawn them.
    private func fields(of pane: PaneWindow) throws -> [NSTextField] {
        let content = try #require(pane.window?.contentView)
        settle(content, describing: "the form's fields") { content.descendants(NSTextField.self).filter(\.isEditable).count >= 2 }
        return content.descendants(NSTextField.self).filter(\.isEditable)
    }

    /// What has the keyboard: a single-line field's own view, not the window's shared field editor.
    private func focusedField(_ window: NSWindow) -> NSView? {
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSView }
        return window.firstResponder as? NSView
    }

    @Test func eachDraftComesBackWithTheFieldItWasLeftIn() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }

        let first = try await fixture.openDraft()
        let window = try #require(pane.window)
        let firstFields = try fields(of: pane)
        #expect(window.makeFirstResponder(firstFields[1]))

        let second = try await fixture.openDraft()
        #expect(pane.front == second.id)
        let secondFields = try fields(of: pane)
        #expect(!secondFields.contains { firstFields.contains($0) }, "each draft has a form of its own")
        #expect(window.makeFirstResponder(secondFields[0]))

        controller.choose(.draft(first.id))
        #expect(pane.front == first.id)
        #expect(focusedField(window) === firstFields[1])

        controller.choose(.draft(second.id))
        #expect(focusedField(window) === secondFields[0])

        // The draft in front chosen again, after moving to another of its fields: the keyboard stays where it went.
        #expect(window.makeFirstResponder(secondFields[1]))
        controller.choose(.draft(second.id))
        #expect(focusedField(window) === secondFields[1])
    }

    /// Shown without the keyboard while a form in a window of its own has it: beside that form, not over it.
    @Test func aPaneShownWithoutTheKeyboardStaysBehindTheFormBeingTypedIn() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let pane = paneWindow(fixture.controller)
        defer { pane.window?.orderOut(nil) }
        let draft = try await fixture.openDraft()
        let window = try #require(pane.window)
        let settings = testWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled])
        settings.makeKeyAndOrderFront(nil)
        defer { settings.orderOut(nil) }
        pane.keyWindow = { settings }
        pane.show(draft.id, key: false)
        let order = NSApp.orderedWindows
        #expect(try #require(order.firstIndex(of: settings)) < (try #require(order.firstIndex(of: window))))
    }

    /// A sheet on the sidebar (the forms not yet drafts): the pane window steps out of its way, and the chosen draft
    /// comes back once it has gone.
    @Test func aSheetPutsThePaneAwayUntilItHasGone() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let draft = try await fixture.openDraft()
        let window = try #require(pane.window)
        // The draft as the arrows show it: in front, without the keyboard.
        controller.focus.browse(.project(fixture.project.id))
        controller.focus.peek(id: draft.id)
        #expect(window.isVisible && !window.isKeyWindow)

        pane.sheetWillBegin()
        #expect(!window.isVisible)
        #expect(controller.focus.selection == .draft(draft.id), "the draft stays chosen")
        pane.sheetDidEnd()
        #expect(window.isVisible && pane.front == draft.id)
        #expect(!window.isKeyWindow, "a draft shown without the keyboard comes back without it")

        // Put away while hidden already, it stays hidden: nothing to bring back.
        controller.focus.browse(.project(fixture.project.id))
        pane.sheetWillBegin()
        pane.sheetDidEnd()
        #expect(!window.isVisible)
    }

    @Test func anotherRowOrdersThePaneOutAndTheDraftBringsItBack() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let task = try await fixture.addTask(windowId: nil)
        let draft = try await fixture.openDraft()
        let window = try #require(pane.window)
        #expect(window.isVisible)

        controller.focus.peek(id: task.id)
        #expect(!window.isVisible, "the terminals' frame goes to the task's window")
        #expect(controller.panes.draft(draft.id) != nil, "the form is kept")

        controller.focus.peek(id: draft.id)
        #expect(window.isVisible)
        #expect(pane.front == draft.id)
    }

    /// A list in the pane window: ⎋ clears its search first and then closes it, a sheet it opened gives it back, and
    /// ⌘W closes it, each time with the draft it was opened from shown again.
    @Test func aListComesBackAfterItsSheetAndClosesOnEscapeAndOnCommandW() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let draft = try await fixture.openDraft()
        controller.presentArchive()
        let window = try #require(pane.window)
        #expect(pane.front == PaneList.archive.id && window.title == "Archive")
        guard case .archive(let archive)? = controller.panes.lists[.archive]?.model else { Issue.record("no Archive"); return }

        pane.sheetWillBegin()
        #expect(!window.isVisible)
        pane.sheetDidEnd()
        #expect(window.isVisible && pane.front == PaneList.archive.id)

        archive.query = "login"
        let content = try #require(window.contentView)
        settle(content, describing: "the search field") { content.firstDescendant(NSTextField.self) != nil }
        let escape = try #require(keyDown("\u{1b}", code: 53, in: window))
        _ = window.performKeyEquivalent(with: escape)
        settle(content)
        #expect(archive.query.isEmpty && controller.panes.lists[.archive] != nil, "the search went, the list stays")
        _ = window.performKeyEquivalent(with: escape)
        await eventually(describing: "the list to close") { controller.panes.lists.isEmpty }
        #expect(controller.focus.selection == .draft(draft.id) && pane.front == draft.id && window.isVisible)

        controller.presentArchive()
        pane.closeFront()
        #expect(controller.panes.lists.isEmpty && pane.front == draft.id)
    }

    @Test func aClosedDraftLeavesTheWindow() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        let draft = try await fixture.openDraft()
        controller.panes.close(draft.id)
        #expect(pane.front == nil)
        #expect(pane.window?.isVisible == false)
    }

    /// At the narrowest frame the tiling gives, the pane keeps its narrowest width and scrolls sideways, never up and down: the footer stays in view.
    @Test func aNarrowFrameScrollsToEveryControl() async throws {
        let fixture = try await RaceFixture()
        defer { fixture.controller.shutdown(); fixture.cleanUp() }
        let controller = fixture.controller
        let pane = paneWindow(controller)
        defer { pane.window?.orderOut(nil) }
        _ = try await fixture.openDraft()
        let window = try #require(pane.window)
        window.setFrame(NSRect(x: 0, y: 0, width: 400, height: 760), display: true)
        let content = try #require(window.contentView)
        settle(content, describing: "the pane's scroll view") { content.firstDescendant(NSScrollView.self) != nil }
        let scroll = try #require(content.firstDescendant(NSScrollView.self))
        let document = try #require(scroll.documentView)
        #expect(document.frame.width >= Sheet.paneWidth - 1, "the pane, whole, to scroll across")
        #expect(document.frame.height <= scroll.contentSize.height + 1, "exactly the window's height")
        #expect(scroll.hasHorizontalScroller || document.frame.width > scroll.contentSize.width)
    }
}
