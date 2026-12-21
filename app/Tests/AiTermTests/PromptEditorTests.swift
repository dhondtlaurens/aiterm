import AppKit
import SwiftUI
import AiTermUI
@testable import AiTermCore
import Testing
@testable import AiTermTestSupport
@testable import AiTerm

/// A sheet model's prompt, as the sheets bind it: an `@Observable` property, whose setter compares.
@Observable private final class PromptModel { var prompt = "" }

@MainActor
@Suite struct PromptEditorTests {
    /// A form disabled around the prompt — its create running — takes no more typing, and takes it again after.
    @Test func aDisabledFormsPromptTakesNoTyping() throws {
        let text = TextBox()
        let enabled = EnabledBox()
        let host = testHost(EnabledEditor(text: Binding(get: { text.value }, set: { text.value = $0 }), enabled: enabled),
                            size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        #expect(textView.isEditable)

        enabled.value = false
        settle(host) { !textView.isEditable }
        #expect(!textView.isEditable)
        enabled.value = true
        settle(host) { textView.isEditable }
        #expect(textView.isEditable)
    }

    @Test func longPromptScrollsToTheInsertionPoint() throws {
        let text = TextBox()
        let completions = PromptCompletions()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()

        let scrollView = try #require(host.firstDescendant(NSScrollView.self))
        let textView = try #require(scrollView.documentView as? NSTextView)
        let longPrompt = (1...100).map { "Prompt line \($0)" }.joined(separator: "\n")
        textView.insertText(longPrompt, replacementRange: textView.selectedRange())
        textView.layoutManager?.ensureLayout(for: try #require(textView.textContainer))
        host.layoutSubtreeIfNeeded()
        scrollView.layoutSubtreeIfNeeded()

        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        let lastCharacter = NSRange(location: (longPrompt as NSString).length - 1, length: 1)
        let lastGlyph = layoutManager.glyphRange(forCharacterRange: lastCharacter, actualCharacterRange: nil)
        var lastGlyphRect = layoutManager.boundingRect(forGlyphRange: lastGlyph, in: textContainer)
        lastGlyphRect.origin.x += textView.textContainerInset.width
        lastGlyphRect.origin.y += textView.textContainerInset.height

        #expect(textView.frame.height > scrollView.contentSize.height)
        #expect(textView.selectedRange().location == (longPrompt as NSString).length)
        #expect(textView.visibleRect.contains(CGPoint(x: lastGlyphRect.midX, y: lastGlyphRect.midY)))
    }

    /// Every caret move outside a `/` token closes the popup. Closing one already closed — the
    /// popup's list empty and its first row highlighted — changes nothing the popup draws, so the
    /// popup is not redrawn for each keystroke.
    @Test func closingAClosedPopupRedrawsNothing() {
        let completions = PromptCompletions()
        let popup = { _ = CompletionPopup(completions: completions, width: 300).body; _ = (completions.visible, completions.index) }
        #expect(!invalidates(popup, by: { completions.close() }))

        completions.visible = [AgentCompletion(name: "review", kind: .command, detail: nil, source: .user)]
        completions.index = 0
        #expect(invalidates(popup, by: { completions.close() }), "closing an open one does")
        completions.visible = [AgentCompletion(name: "review", kind: .command, detail: nil, source: .user),
                               AgentCompletion(name: "loop", kind: .skill, detail: nil, source: .user)]
        completions.index = 1
        completions.close()
        #expect(completions.visible.isEmpty && completions.index == 0)
    }

    /// The prompt field wears the house focus ring like every other field, so the editor has to say
    /// when its text view takes the keyboard and when it gives it up.
    @Test func theEditorReportsFocus() throws {
        let text = TextBox()
        var focus: [Bool] = []
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: PromptCompletions(),
                                  onFocusChange: { focus.append($0) })
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        let window = testWindow(contentRect: host.frame, styleMask: [.titled])
        window.contentView = host
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()

        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        window.makeFirstResponder(textView)
        #expect(focus == [true])
        window.makeFirstResponder(nil)
        #expect(focus == [true, false])
    }

    /// The editor accepts typing and selection, and takes the keyboard when it joins a window.
    @Test func theEditorAcceptsTypingAndTakesTheKeyboardOnAppear() throws {
        let text = TextBox()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: PromptCompletions(), focusOnAppear: true)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        let window = testWindow(contentRect: host.frame, styleMask: [.titled])
        window.contentView = host
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        settle(host)

        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        #expect(textView.isEditable && textView.isSelectable)
        #expect(window.firstResponder === textView)
    }

    /// `PromptStep` lays its placeholder on these two numbers, so the text view must really use
    /// them — not AppKit's defaults, which only happen to agree today.
    @Test func theTextSitsOnTheInsetThePlaceholderReads() throws {
        let text = TextBox()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: PromptCompletions())
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        #expect(textView.textContainerInset == PromptEditor.textInset)
        #expect(textView.textContainer?.lineFragmentPadding == PromptEditor.lineFragmentPadding)
    }

    /// The popup hangs below the caret's line while it fits there, and above it only when it does
    /// not and there is more room above. In window coordinates, y up.
    @Test func thePopupOpensAboveOnlyWithoutRoomBelow() {
        let height = CompletionPopup.height(rows: 8)
        #expect(height == 8 * Size.menuRow + 2 * Space.tight)
        let visible = CGRect(x: 0, y: 0, width: 500, height: 500)
        #expect(!CompletionPopup.opensAbove(line: CGRect(x: 0, y: 400, width: 10, height: 16), height: height, visible: visible))
        #expect(CompletionPopup.opensAbove(line: CGRect(x: 0, y: 60, width: 10, height: 16), height: height, visible: visible))
        #expect(!CompletionPopup.opensAbove(line: CGRect(x: 0, y: 60, width: 10, height: 16), height: height,
                                            visible: CGRect(x: 0, y: 0, width: 500, height: 100)),
                "no more room above than below: it stays below")
        #expect(!CompletionPopup.opensAbove(line: CGRect(x: 0, y: 60, width: 10, height: 16), height: height, visible: nil))
    }

    @Test func popupOpenedNearTheRightEdgeStaysInsideTheField() throws {
        let text = TextBox()
        let completions = PromptCompletions()
        completions.all = [AgentCompletion(name: "brainstorming", kind: .skill, detail: nil, source: .user)]
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()

        let scrollView = try #require(host.firstDescendant(NSScrollView.self))
        let textView = try #require(scrollView.documentView as? NSTextView)
        textView.insertText("Please look at this and then run /bra", replacementRange: textView.selectedRange())

        let popupWidth: CGFloat = 380
        #expect(completions.isOpen)
        #expect(completions.anchor.x + popupWidth > 420, "the token must start far enough right to overflow")
        #expect(completions.fieldWidth == 420)
        let leading = CompletionPopup.leading(anchorX: completions.anchor.x, width: popupWidth,
                                              fieldWidth: completions.fieldWidth)
        #expect(leading >= 0)
        #expect(leading + popupWidth <= completions.fieldWidth)
    }

    /// A native catalogue can arrive while the user is typing. The open field should
    /// complete the current token immediately and insert precisely the harness's invocation.
    @Test func nativeSkillsCompleteTheTypedLeaf() throws {
        let reader = NativeSkills { agent, _, _ in
            if agent == .agy { return #"[{"name":"example","enabled":true,"skills":["debug"]}]"# }
            return #"{"type":"response","id":"aiterm-skills","command":"get_commands","success":true,"data":{"commands":[{"name":"skill:debug","source":"skill","sourceInfo":{"scope":"user"}}]}}"#
        }
        let home = try ScratchFolder.make()
        for (agent, expected) in [(AgentKind.agy, "/example:debug "), (.pi, "/skill:debug ")] {
            let items = reader.discover(agent: agent, projectPath: home.path, home: home)
            #expect(try acceptSkill(from: items, agent: agent, query: "deb", name: String(expected.dropFirst().dropLast())) == expected)
        }
    }

    private func acceptSkill(from items: [AgentCompletion], agent: AgentKind, query: String, name: String) throws -> String {
        let text = TextBox(), completions = PromptCompletions()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }), agent: agent, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let view = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        view.insertText("/" + query, replacementRange: view.selectedRange())
        completions.all = items
        completions.refreshSkills?()
        completions.index = try #require(completions.visible.firstIndex { $0.name == name && $0.kind == .skill })
        let delegate = try #require(view.delegate)
        #expect(delegate.textView?(view, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
        return text.value
    }

    /// ↩ is the one key that accepts a suggestion; ⇥ is left to the text view.
    @Test func onlyReturnAcceptsASuggestion() throws {
        let text = TextBox()
        let completions = PromptCompletions()
        completions.all = [AgentCompletion(name: "brainstorming", kind: .skill, detail: nil, source: .user)]
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()

        let scrollView = try #require(host.firstDescendant(NSScrollView.self))
        let textView = try #require(scrollView.documentView as? NSTextView)
        let delegate = try #require(textView.delegate)
        textView.insertText("/bra", replacementRange: textView.selectedRange())
        #expect(completions.isOpen)

        #expect(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))) == false)
        #expect(text.value == "/bra", "⇥ must not accept")
        #expect(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
        #expect(text.value.hasPrefix("/brainstorming"))
    }

    /// The popup answers its keys through `DropdownKeys`, as every dropdown does: arrows wrap,
    /// ↩ accepts the highlighted row, ⎋ closes only the popup, and a closed popup hands every key
    /// back to the text view.
    @Test func thePopupAnswersItsKeysAsEveryDropdownDoes() throws {
        let text = TextBox()
        let completions = PromptCompletions()
        completions.all = ["alpha", "alpine", "alps"].map { AgentCompletion(name: $0, kind: .skill, detail: nil, source: .user) }
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        let delegate = try #require(textView.delegate)
        func send(_ selector: Selector) -> Bool { delegate.textView?(textView, doCommandBy: selector) ?? false }

        #expect(!send(#selector(NSResponder.moveDown(_:))), "closed: the text view keeps its arrows")
        textView.insertText("/al", replacementRange: textView.selectedRange())
        #expect(completions.visible.count == 3 && completions.index == 0)

        #expect(send(#selector(NSResponder.moveUp(_:))) && completions.index == 2, "up from the first wraps to the last")
        #expect(send(#selector(NSResponder.moveDown(_:))) && completions.index == 0, "down from the last wraps to the first")
        #expect(send(#selector(NSResponder.moveDown(_:))) && completions.index == 1)
        completions.index = 9
        #expect(send(#selector(NSResponder.insertNewline(_:))), "a stale index accepts the last row, not out of bounds")
        #expect(text.value == "/alps ")

        textView.insertText("/al", replacementRange: textView.selectedRange())
        #expect(completions.isOpen)
        #expect(send(#selector(NSResponder.cancelOperation(_:))) && !completions.isOpen, "⎋ closes the popup")
        #expect(!send(#selector(NSResponder.cancelOperation(_:))), "and the next one is the sheet's")
    }

    /// `@` lists the project's files and folders. A file is written as its mention with a space
    /// after it, and the popup closes; a folder is written without one, and the popup stays open on
    /// what is inside it.
    @Test func atCompletesTheProjectsFilesAndDrillsIntoAFolder() throws {
        let text = TextBox()
        let completions = PromptCompletions()
        completions.all = [AgentCompletion(name: "review", kind: .command, detail: nil, source: .user)]
        completions.files = FileIndex(paths: ["README.md", "app/Sources/main.swift", "app/Package.swift"])
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        let delegate = try #require(textView.delegate)
        func accept() -> Bool { delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) ?? false }

        textView.insertText("look at @rea", replacementRange: textView.selectedRange())
        #expect(completions.visible.map(\.name) == ["README.md"], "the files, not the commands")
        #expect(accept())
        #expect(text.value == "look at @README.md " && !completions.isOpen)

        textView.insertText("and @ap", replacementRange: textView.selectedRange())
        #expect(completions.visible.first?.name == "app/")
        #expect(accept())
        #expect(text.value == "look at @README.md and @app/")
        #expect(completions.visible.map(\.name) == ["app/Sources/", "app/Package.swift", "app/Sources/main.swift"])
    }

    /// Codex opens the popup from `/` like every agent, and a skill picked there is written as the
    /// `$` mention Codex runs it by.
    @Test func aCodexSkillPickedFromSlashIsWrittenAsItsMention() throws {
        let text = TextBox()
        let completions = PromptCompletions()
        completions.all = [AgentCompletion(name: "imagegen", kind: .skill, detail: nil, source: .user)]
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .codex, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()

        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        let delegate = try #require(textView.delegate)
        textView.insertText("draw /imag", replacementRange: textView.selectedRange())
        #expect(completions.isOpen)
        #expect(delegate.textView?(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
        #expect(text.value == "draw $imagegen ")
    }

    @Test func popupKeepsItsCaretPositionWhenItFits() {
        #expect(CompletionPopup.leading(anchorX: 12, width: 200, fieldWidth: 420) == 12)
        #expect(CompletionPopup.leading(anchorX: 300, width: 200, fieldWidth: 420) == 220)
        #expect(CompletionPopup.leading(anchorX: 300, width: 500, fieldWidth: 420) == 0)
    }

    @Test func droppedFilesAreInsertedAsTheirPaths() throws {
        let text = TextBox()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: PromptCompletions())
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()

        let scrollView = try #require(host.firstDescendant(NSScrollView.self))
        let textView = try #require(scrollView.documentView as? NSTextView)
        #expect(textView.acceptableDragTypes.contains(.fileURL))
        textView.insertText("Look at", replacementRange: textView.selectedRange())

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("aiterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/Screenshot 1.png") as NSURL,
                                 URL(fileURLWithPath: "/tmp/spec.pdf") as NSURL])
        #expect(textView.readSelection(from: pasteboard, type: .fileURL))

        #expect(text.value == #"Look at /tmp/Screenshot\ 1.png /tmp/spec.pdf "#)
    }

    /// Pasted text goes in as it was copied, every kind a person pastes (`TypedText`), and the
    /// binding New Signal reads holds the same bytes.
    @Test func pastedTextGoesInWhole() throws {
        let text = TextBox()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: PromptCompletions())
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        let typed = TypedText.text("Prompt", bytes: 110_000)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("aiterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(typed, forType: .string)
        #expect(textView.readSelection(from: pasteboard, type: .string))

        #expect(Array(textView.string.utf8) == Array(typed.utf8))
        #expect(Array(text.value.utf8) == Array(typed.utf8))
    }

    /// Typing after a long pasted prompt stays instant. Each keystroke used to walk the whole text
    /// three times through the bridged `NSString`: twice looking for a `/` or `@` token at the caret,
    /// once more in the model's check for an unchanged value. At 200,000 characters that was 400 ms
    /// a key. Only the word before the caret is read now, and the binding gets a native string. The
    /// popup still opens and accepts after emoji, whose UTF-16 offsets differ from their characters'.
    @Test func typingAfterALongPasteStaysInstant() throws {
        let model = PromptModel()
        let completions = PromptCompletions()
        completions.all = [AgentCompletion(name: "review", kind: .command, detail: nil, source: .user)]
        let editor = PromptEditor(text: Binding(get: { model.prompt }, set: { model.prompt = $0 }),
                                  agent: .claude, completions: completions)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        let pasted = (1...3000).map { "Line \($0): café 👍🏽 the quick brown fox jumps over the lazy dog" }
            .joined(separator: "\n")
        textView.insertText(pasted, replacementRange: textView.selectedRange())

        let elapsed = ContinuousClock().measure {
            for _ in 0..<20 { textView.insertText("a", replacementRange: textView.selectedRange()) }
        }
        #expect(elapsed < .milliseconds(500), "20 keys took \(elapsed); a few milliseconds is normal, seconds was the bug")
        #expect(model.prompt == pasted + String(repeating: "a", count: 20))

        textView.insertText(" 👍🏽 /rev", replacementRange: textView.selectedRange())
        #expect(completions.visible.map(\.name) == ["review"])
        #expect(textView.delegate?.textView?(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
        #expect(model.prompt.hasSuffix("aaaa 👍🏽 /review "))
        #expect(textView.string == model.prompt)
    }

    @Test func droppedPathsAreEscapedLikeATerminalDrop() {
        #expect(PromptTextView.insertion(for: ["/a/b.png"], after: nil) == "/a/b.png ")
        #expect(PromptTextView.insertion(for: ["/a/b.png"], after: " ") == "/a/b.png ")
        #expect(PromptTextView.insertion(for: ["/a/b.png"], after: "x") == " /a/b.png ")
        #expect(PromptTextView.insertion(for: ["/a/it's (1).pdf", "/c"], after: "\n") == #"/a/it\'s\ \(1\).pdf /c "#)
    }

    /// ⇥ in an empty editor that has a fill writes the fill in, as typing would: to the binding, with the caret after
    /// it, in the editor's own mono font and text colour, and undone by ⌘Z.
    @Test func tabInAnEmptyEditorWritesItsFill() throws {
        let text = TextBox()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: PromptCompletions(), tabFill: "status = Done")
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        window.makeFirstResponder(textView)

        #expect(textView.delegate?.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(text.value == "status = Done" && textView.string == "status = Done")
        #expect(textView.selectedRange() == NSRange(location: ("status = Done" as NSString).length, length: 0))
        // An empty text storage has no character to borrow attributes from: a bare string lands in AppKit's default
        // Helvetica and black, unlike what the person types.
        let written = try #require(textView.textStorage?.attributes(at: 0, effectiveRange: nil))
        #expect(written[.font] as? NSFont == Typography.promptMono.nsFont)
        #expect(written[.foregroundColor] as? NSColor == textView.textColor)

        let undo = try #require(textView.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        settle(host)
        #expect(textView.string.isEmpty && text.value.isEmpty)
    }

    /// ⇥ fills only an empty editor, and only one given a fill: otherwise it stays the text view's, as before.
    @Test(arguments: [("x", "status = Done" as String?), ("", nil)])
    func tabIsTheTextViewsOtherwise(typed: String, fill: String?) throws {
        let text = TextBox()
        let editor = PromptEditor(text: Binding(get: { text.value }, set: { text.value = $0 }),
                                  agent: .claude, completions: PromptCompletions(), tabFill: fill)
            .frame(width: 420, height: 150)
        let host = testHost(editor, size: CGSize(width: 420, height: 150))
        host.layoutSubtreeIfNeeded()
        let textView = try #require(host.firstDescendant(NSScrollView.self)?.documentView as? NSTextView)
        if !typed.isEmpty { textView.insertText(typed, replacementRange: textView.selectedRange()) }

        #expect(textView.delegate?.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))) == false)
        #expect(text.value == typed)
    }

    /// Describe it and query editors fill their examples on ⇥; the optional Operator hint keeps its usual ⇥.
    @Test(arguments: [
        (SignalTrigger.Source.jira, true, "My tickets in my open sprints that nobody started yet", "assignee = currentUser() AND sprint in openSprints()"),
        (.jira, false, "When it’s handed to someone else", "status = Done"),
        (.gitLab, true, "Merge requests where I’m a reviewer and haven’t reviewed yet, no drafts", "reviewer:@me review-state:unreviewed draft:no"),
        (.gitLab, false, "When I’ve approved it", "reviewer:@me review-state:approved"),
        (.gitHub, true, "Pull requests where my review is requested, no drafts", "is:open user-review-requested:@me"),
        (.gitHub, false, "When I’ve reviewed it", "-user-review-requested:@me"),
        (.schedule, true, "Every Monday at 9am", "0 9 * * 1"),
        (.operator, false, "", "")
    ])
    func signalEditorsFillTheirExamplesOnTab(source: SignalTrigger.Source, start: Bool,
                                            description: String, query: String) throws {
        let agent = AgentChoice(agent: .claude, model: "claude-opus-5-5", reasoning: "high")
        let context = SignalContext(models: [.claude: [AgentModel(id: agent.model, label: "Opus", detail: nil,
                                                                  efforts: ["high"], defaultEffort: "high")]],
                                    defaults: [.claude: agent])
        let model = SignalModel(projects: [], context: context, save: { _ in })
        if source == .schedule { model.startKind = .schedule }
        else if start { model.start.source = source } else { model.done.source = source }
        let host = testHost(VStack { SignalTriggerStep(model: model, start: start) }.frame(width: Sheet.width),
                            size: CGSize(width: Sheet.width, height: 600))
        host.layoutSubtreeIfNeeded()
        let editors = host.descendants(NSScrollView.self).compactMap { $0.documentView as? NSTextView }
        #expect(editors.count == (source == .operator ? 1 : 2), "the description and, when applicable, the query")

        let filled = editors.filter { $0.delegate?.textView?($0, doCommandBy: #selector(NSResponder.insertTab(_:))) == true }
        #expect(filled.count == (source == .operator ? 0 : editors.count))
        let trigger = start ? model.start : model.done
        #expect(trigger.query == query)
        #expect(trigger.description == description)
        #expect(Set(editors.map(\.string)) == Set([description, query]))

        // Once filled, another ⇥ must leave the person's text alone.
        for editor in editors {
            #expect(editor.delegate?.textView?(editor, doCommandBy: #selector(NSResponder.insertTab(_:))) == false)
        }
        #expect((start ? model.start : model.done) == trigger)
    }

    private final class TextBox { var value = "" }

}

@Observable private final class EnabledBox { var value = true }

/// The prompt as a form draws it, enabled or not as the form is.
private struct EnabledEditor: View {
    let text: Binding<String>
    let enabled: EnabledBox
    @State private var completions = PromptCompletions()
    var body: some View {
        PromptEditor(text: text, agent: .claude, completions: completions)
            .frame(width: 420, height: 150)
            .disabled(!enabled.value)
    }
}
