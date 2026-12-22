import AppKit
import SwiftUI
import AiTermUI
import Testing
import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// Settings › Operator's Instructions is the last field of a scrolling window: its `/` popup opens
/// above the line, where there is room, and lies wholly inside the window.
@MainActor
@Suite(.serialized, .enabled(if: !LoginSession.isLocked, "a window cannot become key while the screen is locked"))
struct OperatorInstructionsPopupTests {
    @Test func theOpenPopupLiesInsideTheWindow() throws {
        let skills = (1...12).map { AgentCompletion(name: "skill-\($0)", kind: .skill, detail: nil, source: .user) }
        let model = OperatorSettingsModel(load: { fatalError("handed in") }, save: { _ in })
        model.received(.init(profile: OperatorProfile(model: "claude-opus-5-5", reasoning: "high"),
                             models: [.claude: [AgentModel(id: "claude-opus-5-5", label: "Opus 5.5", detail: nil,
                                                           efforts: ["high"], defaultEffort: "high")]],
                             agentDefaults: [:], skills: skills))
        let settings = SettingsView(jiraConfig: nil, gitLabConfig: nil, harnessModel: HarnessSettingsModel.preview(),
                                    itermConnection: { .connected(version: "3.7.2") },
                                    checkIterm: { ItermEnvironment(installed: true, pythonAPIEnabled: true) },
                                    preferences: .scratch(), setMatchItermBackground: { _ in }, setInterfaceSize: { _ in },
                                    initialTab: .operator, testRecord: ServiceTestRecord(), operatorSettings: model)
        let host = testHost(settings, size: CGSize(width: Sheet.settingsWidth, height: Sheet.windowHeight))
        let window = testWindow(contentRect: host.frame, styleMask: [])
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settle(host) { textView(in: host) != nil }

        let editor = try #require(textView(in: host))
        let editorScroll = try #require(editor.enclosingScrollView)
        let sheetScroll = try #require(editorScroll.enclosingScrollView, "the tab scrolls in the sheet's scroll view")
        // Scrolled to the end, where Instructions sits as the sheet's last field.
        let document = try #require(sheetScroll.documentView)
        sheetScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.frame.height - sheetScroll.contentView.bounds.height)))
        sheetScroll.reflectScrolledClipView(sheetScroll.contentView)
        settle(host)

        #expect(window.makeFirstResponder(editor))
        editor.insertText("/", replacementRange: editor.selectedRange())
        settle(host)
        #expect(model.completions.isOpen)
        #expect(model.completions.visible.count == 8)

        // Every row, on screen: the frame draws the list above the line, where there is room for all of it.
        let rows = AccessibilityTree.with {
            AccessibilityTree.elements(host).filter { AccessibilityTree.label(of: $0)?.contains("skill-") == true }.compactMap(AccessibilityTree.frame(of:))
        }
        #expect(rows.count >= 8)
        let line = editor.convert(editor.bounds, to: nil), content = window.convertToScreen(window.contentView!.frame)
        #expect(rows.allSatisfy { content.contains($0) && $0.minY >= window.convertPoint(toScreen: CGPoint(x: 0, y: line.maxY)).y - Space.base }, "\(rows) over \(line)")
    }

    /// ⎋ with the `/` popup open closes the popup and keeps the sheet and its edits; the next ⎋ is Cancel.
    @Test func escapeClosesTheOpenPopupBeforeSettingsCancels() throws {
        let skills = (1...3).map { AgentCompletion(name: "skill-\($0)", kind: .skill, detail: nil, source: .user) }
        let model = OperatorSettingsModel(load: { fatalError("handed in") }, save: { _ in })
        model.received(.init(profile: OperatorProfile(model: "claude-opus-5-5", reasoning: "high"),
                             models: [.claude: [AgentModel(id: "claude-opus-5-5", label: "Opus 5.5", detail: nil,
                                                           efforts: ["high"], defaultEffort: "high")]],
                             agentDefaults: [:], skills: skills))
        var cancels = 0
        let settings = SettingsView(jiraConfig: nil, gitLabConfig: nil, harnessModel: HarnessSettingsModel.preview(),
                                    itermConnection: { .connected(version: "3.7.2") },
                                    checkIterm: { ItermEnvironment(installed: true, pythonAPIEnabled: true) },
                                    preferences: .scratch(), setMatchItermBackground: { _ in },
                                    setInterfaceSize: { _ in cancels += 1 },
                                    initialTab: .operator, testRecord: ServiceTestRecord(), operatorSettings: model)
        let host = testHost(settings, size: CGSize(width: Sheet.settingsWidth, height: Sheet.windowHeight))
        let window = testWindow(contentRect: host.frame, styleMask: [])
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settle(host) { textView(in: host) != nil }
        let editor = try #require(textView(in: host))
        #expect(window.makeFirstResponder(editor))
        editor.insertText("/", replacementRange: editor.selectedRange())
        settle(host)
        #expect(model.completions.isOpen)

        let escape = keyDown("\u{1b}", code: 53, in: window)!
        _ = window.performKeyEquivalent(with: escape)
        settle(host)
        #expect(!model.completions.isOpen, "the first ⎋ closes the popup")
        #expect(cancels == 0, "and Settings' Cancel has not run")
    }

    /// Opening an agent picker closes the popup, and so does a click on the cards: one list is open at a time.
    @Test(arguments: [false, true]) func anythingElseClosesTheOpenPopup(byClick: Bool) throws {
        let skills = (1...3).map { AgentCompletion(name: "skill-\($0)", kind: .skill, detail: nil, source: .user) }
        let model = OperatorSettingsModel(load: { fatalError("handed in") }, save: { _ in })
        model.received(.init(profile: OperatorProfile(model: "claude-opus-5-5", reasoning: "high"),
                             models: [.claude: [AgentModel(id: "claude-opus-5-5", label: "Opus 5.5", detail: nil,
                                                           efforts: ["high"], defaultEffort: "high")]],
                             agentDefaults: [:], skills: skills))
        let settings = SettingsView(jiraConfig: nil, gitLabConfig: nil, harnessModel: HarnessSettingsModel.preview(),
                                    itermConnection: { .connected(version: "3.7.2") },
                                    checkIterm: { ItermEnvironment(installed: true, pythonAPIEnabled: true) },
                                    preferences: .scratch(), setMatchItermBackground: { _ in }, setInterfaceSize: { _ in },
                                    initialTab: .operator, testRecord: ServiceTestRecord(), operatorSettings: model)
        let host = testHost(settings, size: CGSize(width: Sheet.settingsWidth, height: Sheet.windowHeight))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host) { textView(in: host) != nil }
        let editor = try #require(textView(in: host))
        #expect(window.makeFirstResponder(editor))
        editor.insertText("/", replacementRange: editor.selectedRange())
        settle(host)
        try #require(model.completions.isOpen)
        if byClick {
            // A line of the Operator card's own copy, where nothing answers a click.
            let title = try #require(AccessibilityTree.with {
                AccessibilityTree.elements(host).first { AccessibilityTree.value(.value, getter: "accessibilityValue", of: $0) as? String == OperatorSettingsPane.operatorNever }.flatMap(AccessibilityTree.frame(of:))
            })
            let point = window.convertPoint(fromScreen: CGPoint(x: title.midX, y: title.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                                 context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            }
        } else {
            let field = try #require(AccessibilityTree.with { AccessibilityTree.elements(host).first { AccessibilityTree.label(of: $0) == "Agent" } })
            AccessibilityTree.with { AccessibilityTree.press(field) }
        }
        settle(host)
        #expect(!model.completions.isOpen)
    }

    private func textView(in view: NSView) -> PromptTextView? {
        if let text = view as? PromptTextView { return text }
        return view.subviews.lazy.compactMap { textView(in: $0) }.first
    }
}
