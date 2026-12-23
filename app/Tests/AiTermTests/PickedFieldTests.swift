import AppKit
import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm
@testable import AiTermTestSupport

/// A picker's field with something picked, and the editors' lines.
@MainActor @Suite(.serialized) struct PickedFieldTests {
    /// A picker that takes one has its pick for its field; one that takes several has a chip for each and stays open to more.
    @Test func onePickFillsItsField() {
        func found(_ limit: Int?) -> (search: Int, labels: [String]) {
            let ticket = JiraTicket(key: "ATL-214", summary: "Keep the scroll position", description: nil, issueType: "Bug", status: "To Do", url: "u")
            let picker = ChipsPicker(placeholder: "Search", picks: [ticket], open: .constant(false), matches: { _ in [] }, mark: { .brand($0.brand) },
                                     words: { PickWords(key: $0.key, title: $0.summary) }, row: { Text($0.key) }, onPick: { _ in }, onRemove: { _ in },
                                     selectionLimit: limit)
            let host = testHost(picker, size: CGSize(width: 400, height: 60)), window = testWindow(hosting: host, styleMask: [])
            defer { window.orderOut(nil) }
            settle(host)
            return (host.descendants(NSTextField.self).filter { $0.placeholderString == "Search" }.count,
                    AccessibilityTree.with { AccessibilityTree.elements(host).compactMap(AccessibilityTree.label(of:)) })
        }
        let one = found(1), several = found(nil)
        #expect(one.search == 0 && several.search == 1)
        #expect(one.labels.contains("Remove ATL-214 · Keep the scroll position"))
        #expect(several.labels.contains("Remove ATL-214 · Keep the scroll position"))
    }

    @Test func aPickWithoutAKeyIsItsTitle() {
        #expect(PickWords(key: nil, title: "Atlas").whole == "Atlas" && PickWords(key: "ATL", title: "Atlas").whole == "ATL · Atlas")
    }

    /// The prompt that fills its step is set on wider lines than a field of a few, and neither gives a scroller room.
    @Test func editorsSetTheirLines() throws {
        func line(_ height: CGFloat?) throws -> (height: CGFloat, width: CGFloat, field: CGFloat) {
            let field = PromptField(text: .constant("One\nTwo\nThree"), agent: .claude, completions: PromptCompletions(), height: height)
            let host = testHost(field, size: CGSize(width: 400, height: 200)), window = testWindow(hosting: host, styleMask: [])
            defer { window.orderOut(nil) }
            settle(host)
            let scroll = try #require(host.firstDescendant(NSScrollView.self)), text = try #require(scroll.documentView as? NSTextView)
            let layout = try #require(text.layoutManager)
            layout.ensureLayout(for: try #require(text.textContainer))
            #expect(scroll.scrollerStyle == .overlay)
            return (layout.lineFragmentRect(forGlyphAt: 5, effectiveRange: nil).height, scroll.contentSize.width, scroll.frame.width)
        }
        let few = try line(52), filled = try line(nil)
        #expect(few.height == PromptEditor.line && filled.height == PromptEditor.prose)
        #expect(few.width == few.field && filled.width == filled.field)
    }
}
