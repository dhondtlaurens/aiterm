import AppKit
import Observation
import Synchronization
import SwiftUI
import AiTermUI
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

@Suite @MainActor struct NewReviewSheetTests {
    /// The Review step needs both a name and a branch. Unlike a task, a review derives neither —
    /// there is nothing to fall back on if the branch is blank.
    @Test func theReviewStepNeedsBothANameAndABranch() {
        #expect(!NewReviewSheet.canAdvance(step: 1, title: "", branch: "", creating: false))
        #expect(!NewReviewSheet.canAdvance(step: 1, title: "", branch: "feat-x", creating: false))
        #expect(!NewReviewSheet.canAdvance(step: 1, title: "Review", branch: "", creating: false))
        #expect(NewReviewSheet.canAdvance(step: 1, title: "Review", branch: "feat-x", creating: false))
        #expect(NewReviewSheet.canAdvance(step: 2, title: "Review", branch: "feat-x", creating: false))
        #expect(!NewReviewSheet.canAdvance(step: 1, title: "Review", branch: "feat-x", creating: true))
    }

    @Test func testWhitespaceIsNotAName() {
        #expect(!NewReviewSheet.canAdvance(step: 1, title: "   ", branch: "feat-x", creating: false))
        #expect(!NewReviewSheet.canAdvance(step: 1, title: "Review", branch: "  ", creating: false))
    }

    /// With a ticket picked, the review already has the ticket's name, so a merge request fills only the branch.
    @Test func theRequestFieldSaysWhatAPickFillsIn() {
        #expect(NewReviewSheet.requestHelp(hasTicket: false) == "Optional. It fills in the name and branch.")
        #expect(NewReviewSheet.requestHelp(hasTicket: true) == "Optional. It fills in the branch.")
    }

    private static let project = Project.make(name: "acme-web", path: "/p", provider: .gitlab, addedAt: Date())

    /// Opening in a task instead of a new worktree must never be a surprise, so both places the
    /// form says where the review goes say which: the destination line, on the last step, and the
    /// button.
    @Test func testTheSheetSaysWhetherTheReviewOpensInATask() {
        let owner = TaskItem.make(project: UUID(), title: "Gift card", branch: "feat/gift-card", worktreePath: "/p/.worktrees/gift-card",
            model: "sonnet", appendTicket: true, createdAt: Date())
        for step in [ReviewCreation.lastStep] {
            #expect(NewReviewSheet.destination(step: step, project: Self.project, owner: owner, slug: "review-gift-card",
                                               branch: "feat/gift-card")?.text
                    == "Opens in iTerm2 · task “Gift card” · feat/gift-card")
            #expect(NewReviewSheet.destination(step: step, project: Self.project, owner: nil, slug: "review-gift-card",
                                               branch: "feat/gift-card")?.text
                    == "New worktree /p/.worktrees/review-gift-card on feat/gift-card")
        }
        #expect(NewReviewSheet.destination(step: ReviewCreation.lastStep, project: Self.project, owner: owner, slug: "review-b", branch: "fix/b")?.text
                == "Opens in iTerm2 · task “Gift card” · fix/b", "the branch its worktree is on now, not the one it was made on")
        #expect(NewReviewSheet.destination(step: 1, project: Self.project, owner: owner, slug: "review-gift-card",
                                           branch: "feat/gift-card") == nil, "only the last step sums up")
        #expect(NewReviewSheet.destination(step: 1, project: Self.project, owner: nil, slug: "", branch: "") == nil,
                "nothing to say before a branch is picked")
        #expect(NewReviewSheet.createLabel(owner: owner) == "Open in Task")
        #expect(NewReviewSheet.createLabel(owner: nil) == "Create Review")
        var review = owner
        review.kind = .review
        #expect(NewReviewSheet.destination(step: ReviewCreation.lastStep, project: Self.project, owner: review, slug: "review-gift-card",
                                           branch: "feat/gift-card")?.text
                == "Opens in iTerm2 · review “Gift card” · feat/gift-card")
        #expect(NewReviewSheet.createLabel(owner: review) == "Open in Review")
    }

    /// Finding the unused worktree slug looks at the disk, so the agent step, which draws no destination,
    /// never asks for it.
    @Test func theDestinationAsksForTheSlugOnlyWhereItIsDrawn() {
        var reads = 0
        func slug() -> String { reads += 1; return "review-gift-card" }
        #expect(NewReviewSheet.destination(step: ReviewCreation.agentStep, project: Self.project, owner: nil, slug: slug(), branch: "feat/x") == nil)
        #expect(reads == 0)
        #expect(NewReviewSheet.destination(step: ReviewCreation.lastStep, project: Self.project, owner: nil, slug: slug(), branch: "feat/x")?.text
                == "New worktree /p/.worktrees/review-gift-card on feat/x")
        #expect(reads == 1)
    }

    /// Every form that opens a window says where in one format: the worktree it makes, or the window it opens in. A terminal opens in the project
    /// folder itself, and a detached checkout has no branch to name.
    @Test func everyDestinationSharesOneFormat() {
        #expect(Destination.projectFolder(Self.project, branch: "main").text == "Opens in iTerm2 · acme-web · main")
        #expect(Destination.projectFolder(Self.project, branch: "").text == "Opens in iTerm2 · acme-web")
        #expect(Destination.worktree(project: Self.project, slug: "shop-1711-monorepo", branch: "feat/shop-1711-monorepo").text
                == "New worktree /p/.worktrees/shop-1711-monorepo on feat/shop-1711-monorepo")
        // A new branch says where it starts; its own name is the worktree's, near enough.
        #expect(Destination.worktree(project: Self.project, slug: "x", branch: "feat/x", base: "main").text == "New worktree /p/.worktrees/x from main")
    }

    /// With no CLI installed the note sends the user to where the CLIs are installed.
    @Test func anAgentIsSelectableOnlyWhenItsCLIIsInstalled() {
        #expect(AgentPicker.noAgentNote == "Claude Code, Codex, Antigravity and PI aren’t installed. Install them in Settings › Agents.")
        for available: Set<AgentKind> in [[], [.codex], Set(AgentKind.allCases)] {
            let view = AgentPicker(agents: AgentKind.allCases.filter(available.contains), agent: available.isEmpty ? nil : .claude, models: [], model: "",
                                   reasoning: .constant(nil), selectAgent: { _ in }, selectModel: { _ in })
            let host = testHost(view, size: CGSize(width: Pane.leastColumn, height: 560))
            let window = testWindow(hosting: host, styleMask: [])
            defer { window.orderOut(nil) }
            settle(host)
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            // Claude's own disc is close enough to amber to be counted as it.
            if !available.contains(.claude) { #expect((amberPixelCount(image) > 0) == available.isEmpty) }
            #expect(texts(in: host).filter { $0 == AgentPicker.noAgentNote }.count == (available.isEmpty ? 1 : 0))
        }
    }

    private func texts(in root: NSObject) -> [String] {
        let app = NSApplication.shared
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = app.accessibilityAttributeValue(enhanced) as? Bool ?? false
        app.accessibilitySetValue(true, forAttribute: enhanced)
        defer { app.accessibilitySetValue(previous, forAttribute: enhanced) }
        func value(_ node: NSObject, _ attribute: NSAccessibility.Attribute, _ getter: String) -> Any? {
            let selector = NSSelectorFromString(getter)
            if node.responds(to: selector), let value = node.perform(selector)?.takeUnretainedValue() { return value }
            return node.accessibilityAttributeValue(attribute)
        }
        var seen = Set<ObjectIdentifier>()
        func walk(_ node: NSObject) -> [String] {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return [] }
            let children = value(node, .children, "accessibilityChildren") as? [NSObject] ?? []
            let own = value(node, .role, "accessibilityRole") as? String == NSAccessibility.Role.staticText.rawValue
                ? (value(node, .value, "accessibilityValue") as? String).map { [$0] } ?? [] : []
            return own + children.flatMap(walk)
        }
        return walk(root)
    }

    private func amberPixelCount(_ image: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent > 0.6 && color.greenComponent > 0.3 && color.greenComponent < 0.85 && color.blueComponent < 0.4 { count += 1 }
            }
        }
        return count
    }

    @Test func completedEmptyCatalogueDoesNotLookLikeItIsStillLoading() {
        #expect(AgentPicker.modelPlaceholder(agent: .pi, catalogueLoaded: true) == "No PI providers are signed in. Run /login in PI.")
        #expect(AgentPicker.modelPlaceholder(agent: .claude, catalogueLoaded: true) == "No models are available.")
        #expect(AgentPicker.modelPlaceholder(agent: .pi, catalogueLoaded: false) == "Loading models…")
    }
}

/// The keys, driven through a hosted form rather than through `DropdownKeys` — which is a
/// pure function and so says nothing about how this form composes two pickers and a footer.
/// Mirrors `NewTaskSheetKeyboardTests`, which drives the field's delegate the same way.
@MainActor
@Suite(.serialized) struct NewReviewSheetKeyboardTests {
    // `harness` defaults to these two, and a default argument is evaluated outside the
    // suite's actor, so they cannot inherit its `@MainActor`. `MergeRequest` is `Sendable`.
    private nonisolated static let first = MergeRequest(iid: 4, title: "Add gift card", sourceBranch: "feat-gift-card",
                                                        targetBranch: "main", author: "L", state: "opened", draft: false,
                                                        url: "https://git.example.net/x/-/merge_requests/4")
    private nonisolated static let second = MergeRequest(iid: 7, title: "Drop the legacy importer", sourceBranch: "chore-drop-importer",
                                                         targetBranch: "main", author: "S", state: "opened", draft: true,
                                                         url: "https://git.example.net/x/-/merge_requests/7")

    /// Collects the drafts the form asks to create. A class so the form's escaping closure and
    /// the test see the same box.
    @MainActor private final class Created { var drafts: [ReviewDraft] = [] }

    /// Keeps `create()` on the failure branch, which leaves the form up. A hosted form has no
    /// presentation for `dismiss()` to close, and SwiftUI crashes rather than shrugging.
    private struct Refused: Error, LocalizedError { var errorDescription: String? { "Refused." } }

    private struct Harness {
        let model: ReviewCreationModel
        let host: NSView
        let window: NSWindow
        let created: Created
    }

    private func harness(step: Int = 1, mergeRequests: [MergeRequest] = [first, second],
                         branches: [String] = ["main", "feat-gift-card", "chore-drop-importer"],
                         title: String = "", branch: String = "",
                         mrOpen: Bool = true, branchOpen: Bool = false,
                         createFails: Bool = false) -> Harness {
        let project = Project.make(name: "acme-web", path: "/tmp/p", provider: .gitlab, remoteUrl: "git@git.example.net:web/acme-web.git",
            addedAt: Date())
        let created = Created()
        let model = ReviewCreationModel(project: project, draft: ReviewDraft(mr: nil, agent: .claude, model: "sonnet", reasoning: nil),
                                        context: .scratch(availableAgents: { [.claude] }), searchMergeRequests: { _ in mergeRequests },
                                        createReview: { draft in
                                            created.drafts.append(draft)
                                            if createFails { throw Refused() }
                                        }, recover: { _ in })
        model.branches = branches
        model.branchQuery = "main"
        model.branchQuery = ""
        if !title.isEmpty { model.draft.setTitle(title) }
        if !branch.isEmpty { model.draft.setBranch(branch) }
        // The search's answer, as `.task` would land it; a bare `NSHostingView` never runs it.
        model.results = mergeRequests
        let sheet = NewReviewSheet(model: model).seeded(step: step, open: mrOpen ? .requests : branchOpen ? .branch : nil)
        let host = testHost(sheet, size: CGSize(width: Pane.least, height: 760))
        let window = testWindow(hosting: host, styleMask: [])
        host.layoutSubtreeIfNeeded()
        settle(host)
        return Harness(model: model, host: host, window: window, created: created)
    }

    private static let mrPlaceholder = "Search by !number, title or branch"
    private static let branchPlaceholder = "feat/my-task"

    private func field(_ placeholder: String, in host: NSView) -> NSTextField? {
        host.descendants(NSTextField.self).first { $0.placeholderString == placeholder }
    }

    private func send(_ selector: Selector, to field: NSTextField) -> Bool {
        field.delegate?.control?(field, textView: NSTextView(), doCommandBy: selector) ?? false
    }

    /// Whether that picker's list is open, asked the only way the rendered form answers it: an
    /// open list with rows takes ↓, a closed one hands it back.
    private func listIsOpen(_ placeholder: String, in host: NSView) -> Bool {
        guard let field = field(placeholder, in: host) else { return false }
        return send(#selector(NSResponder.moveDown(_:)), to: field)
    }

    private func pressEscape(_ h: Harness) {
        let escape = keyDown("\u{1b}", code: 53, in: h.window)!
        _ = h.window.performKeyEquivalent(with: escape)
        settle(h.host)
    }

    private func pressCommandReturn(_ h: Harness) {
        let event = keyDown("\r", code: 36, modifiers: [.command], in: h.window)!
        _ = h.window.performKeyEquivalent(with: event)
        settle(h.host, for: 0.1)
    }

    /// ↓ then ⏎ on the merge-request field picks the highlighted merge request, which fills the
    /// review's name and its branch — so both other fields change shape at once.
    @Test func arrowDownAndReturnSelectTheMergeRequestAndFillTheBranch() throws {
        let h = harness()
        defer { h.window.orderOut(nil) }
        let field = try #require(self.field(Self.mrPlaceholder, in: h.host))
        #expect(send(#selector(NSResponder.moveDown(_:)), to: field))
        #expect(send(#selector(NSResponder.insertNewline(_:)), to: field))
        settle(h.host)
        #expect(h.model.draft.mr == Self.second)
        #expect(self.field(Self.mrPlaceholder, in: h.host) == nil)
        #expect(self.field("Describe the review", in: h.host)?.stringValue == "Drop the legacy importer")
        #expect(self.field(Self.branchPlaceholder, in: h.host)?.stringValue == "chore-drop-importer")
    }

    /// ⎋ closes the open list first, and the form stays as it is.
    @Test func escapeClosesTheMergeRequestList() throws {
        let h = harness(mrOpen: true)
        defer { h.window.orderOut(nil) }
        #expect(listIsOpen(Self.mrPlaceholder, in: h.host))
        pressEscape(h)
        #expect(!listIsOpen(Self.mrPlaceholder, in: h.host))
        #expect(self.field(Self.mrPlaceholder, in: h.host) != nil)
        #expect(h.created.drafts.isEmpty)
    }

    /// The form as the pane window holds it: ⎋ with nothing open hands the keyboard back, which `closes` counts.
    private struct Shown {
        let model: ReviewCreationModel
        let window: NSWindow
        let content: NSView
        let closes: Closes
    }

    private func presenting(step: Int, mrOpen: Bool = false, model supplied: ReviewCreationModel? = nil) throws -> Shown {
        let project = Project.make(name: "acme-web", path: "/tmp/p", provider: .gitlab, remoteUrl: "git@git.example.net:web/acme-web.git",
                                   addedAt: Date())
        let model = supplied ?? ReviewCreationModel(project: project, draft: ReviewDraft(mr: nil, agent: .claude, model: "sonnet", reasoning: nil),
                                        context: .scratch(availableAgents: { [.claude] }, git: NoPickerGit()),
                                        searchMergeRequests: { _ in [Self.first, Self.second] },
                                        createReview: { _ in throw Refused() }, recover: { _ in })
        model.draft.setTitle("Review it")
        model.draft.setBranch("main")
        model.results = [Self.first, Self.second]
        let closes = Closes()
        let form = NewReviewSheet(model: model).seeded(step: step, open: mrOpen ? .requests : nil)
            .environment(\.formClose, FormClose(cancel: { closes.cancelled += 1 }, done: {}, leave: { closes.left += 1 }))
        let content = testHost(form, size: CGSize(width: Pane.least, height: 760))
        let window = testWindow(hosting: content, styleMask: [.titled])
        settle(content)
        return Shown(model: model, window: window, content: content, closes: closes)
    }

    private func pressEscape(_ s: Shown) {
        let escape = keyDown("\u{1b}", code: 53, in: s.window)!
        _ = s.window.performKeyEquivalent(with: escape)
        settle(s.content)
    }

    /// With no list open, ⎋ on any step hands the keyboard back to the sidebar and keeps the draft; Back and the
    /// completed steps go back.
    @Test func escapeWithNoListOpenLeavesTheDraft() async throws {
        let s = try presenting(step: 2)
        defer { s.window.orderOut(nil) }
        #expect(self.field(Self.mrPlaceholder, in: s.content) == nil)
        pressEscape(s)
        await eventually(describing: "the keyboard to go back") { s.closes.left == 1 }
        #expect(s.closes.cancelled == 0 && s.model.step == 2)
    }

    /// Leaving step 1 closes its lists, so ⎋ on step 2 has none to close, and leaves the draft.
    @Test func leavingStepOneClosesItsListsSoEscapeOnStepTwoLeaves() async throws {
        let s = try presenting(step: 1, mrOpen: true)
        defer { s.window.orderOut(nil) }
        let event = keyDown("\r", code: 36, modifiers: [.command], in: s.window)!
        _ = s.window.performKeyEquivalent(with: event)
        settle(s.content, for: 0.1)
        #expect(self.field(Self.mrPlaceholder, in: s.content) == nil, "on step 2")
        pressEscape(s)
        await eventually(describing: "the keyboard to go back") { s.closes.left == 1 }
    }

    /// The branch list sits on step 1 with the merge request's: ⎋ closes it before it reaches the
    /// footer's Cancel.
    @Test func escapeClosesTheBranchListOnTheReviewStep() throws {
        let h = harness(title: "Review it", branch: "main", mrOpen: false, branchOpen: true)
        defer { h.window.orderOut(nil) }
        h.model.branchQuery = ""
        settle(h.host)
        #expect(listIsOpen(Self.branchPlaceholder, in: h.host))
        pressEscape(h)
        #expect(!listIsOpen(Self.branchPlaceholder, in: h.host))
        #expect(self.field(Self.mrPlaceholder, in: h.host) != nil)
    }

    /// The prompt's completion popup is a list too: on step 3, ⎋ closes only the popup, and the
    /// next one leaves the draft. The footer's hidden ⎋ button hears the key before the text view
    /// does, so the popup is the frame's to close (docs/keyboard.md).
    @Test func escapeClosesTheCompletionPopupBeforeLeaving() async throws {
        let home = try ScratchFolder.make(), calls = Mutex(0)
        let release = DispatchSemaphore(value: 0)
        let project = Project.make(name: "Repo", path: home.path, addedAt: Date())
        let owner = TaskItem.make(project: project.id, title: "Existing", branch: "main",
                                  worktreePath: home.appendingPathComponent("existing").path,
                                  model: "demo", appendTicket: true, createdAt: Date())
        var context = CreationContext.scratch(home: home, catalogue: { _ in
            [AgentModel(id: "demo", label: "Demo", detail: nil, efforts: [], defaultEffort: nil)]
        }, git: NoPickerGit())
        context.nativeSkills = NativeSkills { _, cwd, _ in
            #expect(cwd?.path == owner.worktreePath)
            calls.withLock { $0 += 1 }
            _ = release.wait(timeout: .now() + 60)
            return #"{"type":"response","command":"get_commands","id":"aiterm-skills","success":true,"data":{"commands":[{"name":"skill:review","source":"skill","sourceInfo":{"scope":"user"}}]}}"#
        }
        let model = ReviewCreationModel(project: project, draft: ReviewDraft(mr: nil, agent: .pi, model: "demo", reasoning: nil),
                                        context: context, owningTask: { branch, _ in branch == "main" ? owner : nil },
                                        searchMergeRequests: { _ in [] }, createReview: { _ in }, recover: { _ in })
        let s = try presenting(step: ReviewCreation.promptStep, model: model)
        defer { release.signal(); s.window.orderOut(nil) }
        try #require(await eventually { calls.withLock { $0 } == 1 && model.agentIsReady })
        let editor = try #require(s.content.firstDescendant(PromptTextView.self))
        editor.insertText("/rev", replacementRange: editor.selectedRange())
        #expect(!model.completions.isOpen)
        release.signal()
        try #require(await eventually { model.completions.isOpen })
        editor.insertText("i", replacementRange: editor.selectedRange())
        #expect(model.completions.visible.map(\.name) == ["skill:review"])
        #expect(calls.withLock { $0 } == 1)

        pressEscape(s)
        #expect(!s.model.completions.isOpen, "⎋ closed the popup")
        #expect(s.closes.left == 0, "and only the popup")
        #expect(!s.content.descendants(NSTextView.self).isEmpty, "on step 2")

        pressEscape(s)
        await eventually(describing: "the next ⎋ to leave the draft") { s.closes.left == 1 }
    }

    /// The primary button answers ⌘↩ only, the keycaps it shows; a plain ↩ leaves step 1 up.
    @Test func plainReturnDoesNotPressThePrimaryButton() throws {
        let h = harness(title: "Review it", branch: "main", mrOpen: false, createFails: true)
        defer { h.window.orderOut(nil) }
        let event = keyDown("\r", code: 36, in: h.window)!
        _ = h.window.performKeyEquivalent(with: event)
        settle(h.host, for: 0.1)
        #expect(self.field(Self.mrPlaceholder, in: h.host) != nil)
        #expect(h.created.drafts.isEmpty)
    }

    /// ⌘↩ does what the primary button says: Continue on the Review and Agent steps, Create Review on
    /// the Prompt step, the last.
    @Test func commandReturnAdvancesEachStepAndCreatesOnTheLast() async throws {
        let h = harness(title: "Review it", branch: "main", mrOpen: false, createFails: true)
        defer { h.window.orderOut(nil) }
        #expect(self.field(Self.mrPlaceholder, in: h.host) != nil)
        pressCommandReturn(h)
        await eventually { h.model.catalogueLoaded }
        settle(h.host)
        #expect(h.model.step == ReviewCreation.agentStep)
        #expect(h.created.drafts.isEmpty)
        pressCommandReturn(h)
        #expect(!h.host.descendants(PromptTextView.self).isEmpty, "the Prompt step")
        #expect(h.created.drafts.isEmpty)
        pressCommandReturn(h)
        await eventually { !h.created.drafts.isEmpty }
        #expect(h.created.drafts.count == 1)
        #expect(h.created.drafts.first?.title == "Review it")
        #expect(h.created.drafts.first?.branch == "main")
        #expect(h.model.error == CreationFailure(reason: "Refused.", detail: nil))
        #expect(!h.host.descendants(PromptTextView.self).isEmpty, "a refused create stays on the last step")
    }
}

/// How a test's form was closed.
@MainActor private final class Closes { var left = 0, cancelled = 0 }
