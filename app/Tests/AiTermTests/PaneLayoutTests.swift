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

    @Test func theColumnStandsAtItsWidth() {
        // Centred once the window is wider than it, else a margin from either side.
        #expect(PaneMeasures(1536).edge == 328 && PaneMeasures(1080).edge == 100 && PaneMeasures(928).edge == Space.margin)
        #expect(PaneMeasures(608).edge == Space.margin && PaneMeasures(1536).main(hasFollowing: false) == Pane.column)
        // What follows takes its card and the space between from the column, and nothing once it stands under it.
        #expect(PaneMeasures(961).main(hasFollowing: true) == Pane.column - Pane.beside - Space.block)
        #expect(!PaneMeasures(961).isNarrow && PaneMeasures(960).isNarrow && PaneMeasures(960).main(hasFollowing: true) == Pane.column)
        // Labels follow the column rather than the window.
        #expect(FormLabels(columnWidth: PaneMeasures(1536).main(hasFollowing: false)) == .beside)
        #expect(FormLabels(columnWidth: PaneMeasures(1536).main(hasFollowing: true)) == .above)
        #expect(FormLabels(columnWidth: PaneMeasures(608).main(hasFollowing: false)) == .above)
    }

    /// The step's card stands on the column at every width: its label beside the field, or over it in a narrow one.
    @Test(arguments: [1536, 1080, 961, 960, 688, 687, 608] as [CGFloat])
    func theStepStandsOnTheColumn(width: CGFloat) throws {
        let (host, window) = hosted(model(step: 1), width: width)
        defer { window.orderOut(nil) }
        let (_, field) = try name(in: host)
        let measures = PaneMeasures(width), beside = FormLabels(columnWidth: measures.main(hasFollowing: false)) == .beside
        #expect(beside == (width >= 688))
        let inside = Space.block + Hairline.thickness
        #expect(abs(field.minX - (measures.edge + inside + (beside ? Pane.label + Space.margin : 0) + Space.inset)) <= 2, "\(field)")
        #expect(abs(field.maxX - (width - measures.edge - inside - Space.inset)) <= 2, "\(field)")
    }

    /// A header is as tall as its window's other headers, whatever step it is on, and grows for a line that wraps.
    @Test func theHeaderKeepsItsHeight() {
        func height(_ count: Int, step: Int, summary: Text? = nil, width: CGFloat = 1080) -> CGFloat {
            @MainActor final class Found { var top: CGFloat = 0 }
            let found = Found()
            let steps = (1...count).map { Step(name: "Step \($0)", canAdvance: true, picked: "Reviews", mark: .sign(.signal)) }
            let pane = SteppedPane(title: "New", summary: summary, steps: steps, step: .constant(step), createLabel: "Create",
                                   creating: false, create: { false }) {
                Color.clear.frame(height: 10).onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { found.top = $0 }
            } following: { EmptyView() } notices: { EmptyView() }
            let host = testHost(pane, size: CGSize(width: width, height: 760)), window = testWindow(hosting: host, styleMask: [])
            defer { window.orderOut(nil) }
            settle(host) { found.top != 0 }
            return found.top - Space.margin
        }
        #expect(height(3, step: 1) == Pane.header && height(3, step: 3) == Pane.header)
        #expect(height(5, step: 1) == Pane.headerLong && height(5, step: 5) == Pane.headerLong)
        #expect(height(1, step: 1, summary: Text("On what it is for.")) == Pane.header)
        #expect(height(3, step: 1, summary: Text(String(repeating: "On what it is for. ", count: 20)), width: 608) > Pane.header)
        let page = Text(String(repeating: "On what it is for. ", count: 200))
        #expect(height(5, step: 5, summary: page, width: 608) < Pane.headerLong + 2 * Size.chip, "it never pushes the fields out")
    }

    /// What is being created is what was approved: no step takes a change until the answer.
    @Test(arguments: [false, true]) func aCreateHoldsEveryStep(creating: Bool) {
        let steps = (1...3).map { Step(name: "Step \($0)", canAdvance: true) }
        let pane = SteppedPane(title: "New", steps: steps, step: .constant(1), createLabel: "Create", creating: creating, create: { false }) {
            Input(placeholder: "Name", text: .constant("Fix"))
        } following: { EmptyView() } notices: { EmptyView() }
        let host = testHost(pane, size: CGSize(width: 1080, height: 760)), window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host) { host.firstDescendant(NSTextField.self) != nil }
        #expect(host.firstDescendant(NSTextField.self)?.isEnabled == !creating)
    }

    /// What was picked in many steps is one line, in their order, and not of the steps still to come.
    @Test func manyStepsSayTheirPicksInTheHeadersLine() {
        func steps(_ picks: [String?]) -> [Step] { picks.map { Step(name: "Step", canAdvance: true, picked: $0) } }
        #expect(PaneSteps.summary(steps(["Reviews", "", "1 agent", "/review", nil]), at: 5) == "Reviews · 1 agent · /review")
        #expect(PaneSteps.summary(steps(["Reviews", "GitLab", "1 agent", "/review", nil]), at: 2) == "Reviews")
        #expect(PaneSteps.summary(steps(["Reviews", nil, nil, nil, nil]), at: 1) == nil)
        #expect(PaneSteps.summary(steps(["Fix", "Claude Code", nil]), at: 3) == nil, "three say it beside their names")
    }

    /// An open list is drawn over the step, so a create closes it off too, one a late lookup opens included.
    @Test(arguments: [false, true]) func aCreateShowsNoOpenList(creating: Bool) {
        let steps = [Step(name: "Step", canAdvance: true)]
        let pane = SteppedPane(title: "New", steps: steps, step: .constant(1), createLabel: "Create", creating: creating, create: { false }) {
            Text("Field").fieldList(isOpen: true) { Button("Pick me") {}.padding() }
        } following: { EmptyView() } notices: { EmptyView() }
        let host = testHost(pane, size: CGSize(width: 1080, height: 760)), window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host, for: 0.1)
        let shown = AccessibilityTree.with { AccessibilityTree.elements(host).contains { AccessibilityTree.label(of: $0) == "Pick me" } }
        #expect(shown == !creating)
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
        let layout = PaneFrame(measures: PaneMeasures(Pane.least)) {
            Color.clear.frame(height: 118).layoutValue(key: PanePartKey.self, value: .header)
            probe { found.step = $0 }.layoutValue(key: PanePartKey.self, value: .step)
            probe { found.following = $0 }.frame(idealHeight: 600).layoutValue(key: PanePartKey.self, value: .following)
            Color.clear.frame(height: 160).layoutValue(key: PanePartKey.self, value: .footer)
        }
        .coordinateSpace(.named("pane"))
        let host = testHost(layout, size: CGSize(width: Pane.least, height: height))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host) { found.step != .zero && found.following != .zero }
        #expect(found.step.minY == 118 && found.step.maxY == found.following.minY && found.following.maxY == height - 160 - Space.block)
        #expect(found.following.minX == Space.margin && found.following.width == Pane.least - 2 * Space.margin)
        #expect(found.step.height >= found.following.height && found.following.height <= Pane.followingHeight)
    }

    /// In a window with room what follows stands beside the step, a column of its own that ends on the footer's edge.
    @Test func whatFollowsStandsBesideTheStep() {
        @MainActor final class Found { var step = CGRect.zero, following = CGRect.zero }
        let found = Found()
        let layout = PaneFrame(measures: PaneMeasures(1080)) {
            Color.clear.frame(height: 124).layoutValue(key: PanePartKey.self, value: .header)
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("pane")) } action: { found.step = $0 }
                .layoutValue(key: PanePartKey.self, value: .step)
            Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("pane")) } action: { found.following = $0 }
                .layoutValue(key: PanePartKey.self, value: .following)
            Color.clear.frame(height: 61).layoutValue(key: PanePartKey.self, value: .footer)
        }
        .coordinateSpace(.named("pane"))
        let host = testHost(layout, size: CGSize(width: 1080, height: 760)), window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host) { found.step != .zero && found.following != .zero }
        #expect(found.following == CGRect(x: 1080 - 100 - Pane.beside, y: 124 + Space.margin, width: Pane.beside, height: 760 - 124 - 61 - 2 * Space.margin))
        #expect(found.step == CGRect(x: 0, y: 124, width: found.following.minX, height: 760 - 124 - 61))
    }

    /// The sixth branch under the last field of a short, narrow pane is on screen: the list takes the side with room.
    @Test func theLastFieldsWholeListIsInReach() throws {
        let model = model(step: 1)
        let host = testHost(NewTaskSheet(model: model).seeded(step: 1, open: .base), size: CGSize(width: Pane.least, height: 560))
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
