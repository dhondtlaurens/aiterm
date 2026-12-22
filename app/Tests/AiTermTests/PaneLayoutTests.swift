import AppKit
import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm
@testable import AiTermTestSupport

/// The panes' frame at the widths where its arrangement changes, on New Task.
@MainActor @Suite(.serialized, .blocking) struct PaneLayoutTests {
    private func model(step: Int) -> TaskCreationModel {
        var draft = TaskDraft(ticket: nil, baseBranch: "main", agent: .claude, model: "opus", reasoning: "high")
        draft.setTitle("Fix the login form")
        let model = TaskCreationModel(project: .make(), draft: draft, context: .scratch(catalogue: { _ in
            [AgentModel(id: "opus", label: "Opus", detail: nil, efforts: ["low", "high"], defaultEffort: "high")]
        }, git: NoPickerGit()), searchIssues: { _ in [] }, createTask: { _ in })
        model.step = step
        return model
    }

    private func hosted(_ model: TaskCreationModel, width: CGFloat, height: CGFloat = 760) -> (NSView, NSWindow) {
        let host = testHost(NewTaskSheet(model: model), size: CGSize(width: width, height: height))
        let window = testWindow(hosting: host, styleMask: [])
        settle(host)
        return (host, window)
    }

    private func name(in host: NSView) throws -> (NSTextField, CGRect) {
        let field = try #require(host.descendants(NSTextField.self).first { $0.placeholderString == "Describe the task" })
        return (field, field.convert(field.bounds, to: host))
    }

    @Test func theArrangementChangesAtItsThresholds() {
        #expect(PaneWidth(1200) == .wide && PaneWidth(1199) == .medium)
        #expect(PaneWidth(961) == .medium && PaneWidth(960) == .narrow)
        // The panel narrows the form column, and labels follow the column rather than the window.
        #expect(FormLabels(columnWidth: PaneWidth.wide.column(in: 1536, hasFollowing: true)) == .beside)
        #expect(FormLabels(columnWidth: PaneWidth.medium.column(in: 1080, hasFollowing: false)) == .beside)
        #expect(FormLabels(columnWidth: PaneWidth.medium.column(in: 1080, hasFollowing: true)) == .above)
        #expect(FormLabels(columnWidth: PaneWidth.narrow.column(in: 608, hasFollowing: true)) == .above)
    }

    /// The step stands right of the cover in a wide and a middling window, and under it in a narrow one.
    @Test(arguments: [1536, 1200, 1199, 961, 960, 608] as [CGFloat])
    func theStepStandsWhereItsWindowPutsIt(width: CGFloat) throws {
        let (host, window) = hosted(model(step: 1), width: width)
        defer { window.orderOut(nil) }
        let (_, field) = try name(in: host)
        // The step's column, and in it the control beside its label or under it.
        let column: CGFloat = width >= 1200 ? 408 : width >= 961 ? 324 : 24
        let beside = FormLabels(columnWidth: PaneWidth(width).column(in: width, hasFollowing: false)) == .beside
        let left: CGFloat = column + (beside ? Pane.label + Space.margin : 0)
        #expect(field.minX >= left && field.minX <= left + 2 * Space.gap, "\(field)")
        #expect(field.maxX <= width - Space.margin)
    }

    /// Resizing across every threshold keeps what is typed, and the keyboard in the field it was in.
    @Test func resizingKeepsTheFieldAndItsFocus() throws {
        let (host, window) = hosted(model(step: 1), width: 1536)
        defer { window.orderOut(nil) }
        let (field, _) = try name(in: host)
        #expect(window.makeFirstResponder(field))
        settle(host)
        for width in [1080, 700, 1300] {
            window.setContentSize(NSSize(width: width, height: 760))
            host.setFrameSize(NSSize(width: width, height: 760))
            settle(host)
            let (now, _) = try name(in: host)
            #expect(now === field, "the same field at \(width)")
            #expect(now.currentEditor() != nil, "still with the keyboard at \(width)")
            #expect(now.stringValue == "Fix the login form")
        }
    }

    /// The prompt takes the height its step has left, so a taller window makes a taller editor, and it is never
    /// shorter than its least.
    @Test func thePromptFillsItsStep() throws {
        var heights: [CGFloat] = []
        for height in [420, 760, 1000] {
            let (host, window) = hosted(model(step: TaskCreation.promptStep), width: 1536, height: CGFloat(height))
            defer { window.orderOut(nil) }
            let editor = try #require(host.descendants(NSScrollView.self).first { $0.documentView is NSTextView })
            heights.append(editor.frame.height)
        }
        #expect(heights[0] >= PromptField.minimumHeight - 1)
        #expect(abs((heights[2] - heights[1]) - 240) < 2, "all of the extra height: \(heights)")
    }

    /// In a short narrow window what follows gives way: the step keeps at least as much room, and nothing overlaps.
    @Test(arguments: [420, 560, 1000] as [CGFloat]) func aShortNarrowPaneKeepsItsStepInReach(height: CGFloat) throws {
        @MainActor final class Found { var step = CGRect.zero, following = CGRect.zero }
        let found = Found()
        func probe(_ set: @escaping @MainActor (CGRect) -> Void) -> some View {
            GeometryReader { room in
                Color.clear.onAppear { set(room.frame(in: .named("pane"))) }.onChange(of: room.frame(in: .named("pane"))) { _, now in set(now) }
            }
        }
        let layout = PaneFrame(width: .narrow) {
            Color.clear.frame(height: 118).layoutValue(key: PanePartKey.self, value: .cover)
            probe { found.step = $0 }.layoutValue(key: PanePartKey.self, value: .step)
            probe { found.following = $0 }.frame(idealHeight: 600).layoutValue(key: PanePartKey.self, value: .following)
            Color.clear.frame(height: 160).layoutValue(key: PanePartKey.self, value: .footer)
        }
        .coordinateSpace(.named("pane"))
        let host = testHost(layout, size: CGSize(width: Sheet.paneWidth, height: height))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host) { found.step != .zero && found.following != .zero }
        #expect(found.step.minY == 118 && found.step.maxY == found.following.minY && found.following.maxY == height - 160)
        #expect(found.step.height >= found.following.height && found.following.height <= Pane.followingHeight)
    }

    /// The sixth branch under the last field of a short, narrow pane is on screen: the list takes the side with room.
    @Test func theLastFieldsWholeListIsInReach() throws {
        let model = model(step: 1)
        let host = testHost(NewTaskSheet(model: model).seeded(step: 1, open: .base), size: CGSize(width: Sheet.paneWidth, height: 560))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host)
        model.branches = (1...6).map { "release/\($0)" }; model.branchesLoaded = true; model.branchQuery = "release"
        func rows() -> [CGRect] {
            AccessibilityTree.with {
                AccessibilityTree.elements(host).filter { AccessibilityTree.label(of: $0)?.hasPrefix("release/") == true }.compactMap(AccessibilityTree.frame(of:))
            }
        }
        settle(host) { rows().count >= 6 }
        let pane = window.convertToScreen(host.convert(host.bounds, to: nil))
        #expect(rows().count >= 6 && rows().allSatisfy(pane.contains), "\(rows()) in \(pane)")
    }
}
