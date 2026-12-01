import AppKit
import SwiftUI
import Testing
import AiTermCore
import AiTermUI
@testable import AiTerm
@testable import AiTermTestSupport

/// Every alert has one default button, on ↩, blue — or red only when it deletes — and ⎋ answers
/// its safe choice. Built, never run: `ModalPrompter.alert(for:)` is the alert `ask` would show.
@Suite(.blocking) @MainActor struct AlertPromptTests {
    private static let escape = "\u{1b}", enter = "\r"

    @Test(arguments: [false, true]) func aNativeDecisionUsesReturnAndEscapeOnlyForNotNow(escape: Bool) throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review the action.")
        let pending = try decisions.check(candidate)
        decisions.review()
        var closed = 0
        let host = testHost(OperatorDecisionPanel(decisions: decisions, close: { closed += 1 }), size: CGSize(width: Sheet.width, height: Sheet.height))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host)
        let event = try #require(keyDown(escape ? Self.escape : Self.enter, code: escape ? 53 : 36, in: window))
        _ = window.performKeyEquivalent(with: event)
        settle(host)
        #expect(closed == 1 && !decisions.showing)
        #expect(decisions.available.isEmpty && decisions.decisions.first?.state == .dismissed)
        decisions.review()
        #expect(decisions.selected == pending.decision.id)
        #expect(try decisions.check(candidate).allowed == false)
    }

    @Test func closingTheNativePanelDismissesWithoutAnAnswerOrApproval() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let pending = try decisions.check(.shell(command: "./inspect", directory: h.folder.path, reason: "Review."))
        let presenter = OperatorDecisionPanelPresenter(decisions: decisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true
        })
        presenter.show()
        presenter.panel?.performClose(nil)
        #expect(!decisions.showing && decisions.available.isEmpty)
        #expect(decisions.decisions.first?.state == .dismissed && decisions.decisions.first?.candidateAnswer == nil)
        presenter.show()
        #expect(decisions.selected == pending.decision.id)
        presenter.close()
    }

    @Test func aLongNativeActionScrollsWhileTheSafeFooterRemainsUsable() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let command = (1...80).map { "inspect --part \($0)" }.joined(separator: "\n")
        let pending = try decisions.check(.shell(command: command, directory: h.folder.path, reason: "Review the entire command."))
        decisions.review()
        var closed = false
        let host = testHost(OperatorDecisionPanel(decisions: decisions, close: { closed = true }), size: CGSize(width: Sheet.width, height: Sheet.height))
        let window = testWindow(hosting: host, styleMask: [])
        defer { window.orderOut(nil) }
        settle(host)
        let scroll = try #require(host.firstDescendant(NSScrollView.self))
        let document = try #require(scroll.documentView)
        #expect(document.bounds.height > scroll.contentView.bounds.height)
        #expect(decisions.presentation(for: pending.decision.id)?.decision.details.first?.text == command)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.height - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView); settle(host)
        #expect(scroll.contentView.bounds.minY > 0)
        _ = window.performKeyEquivalent(with: try #require(keyDown(Self.enter, code: 36, in: window)))
        settle(host)
        #expect(closed && decisions.available.isEmpty)
    }

    @Test(arguments: [false, true]) func withdrawingAnAttemptClosesItsNativePanelAndRejectsTheOldCallback(declined: Bool) throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        if declined { decisions.presentation(for: pending.decision.id)?.respond(.decline) }
        let presenter = OperatorDecisionPanelPresenter(decisions: decisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true; panel.orderFront(nil)
        })
        presenter.show()
        let panel = try #require(presenter.panel), content = try #require(presenter.panel?.contentView)
        settle(content)
        let native = try #require(decisions.presentation(for: pending.decision.id))
        try decisions.withdraw(key: pending.decision.id, reason: "Dropped this attempt.")
        settle(content)
        #expect(!panel.isVisible && !decisions.showing)
        native.respond(.approve)
        #expect(decisions.available.isEmpty && decisions.hasReferral(candidate.scope))
        #expect(decisions.decisions.first?.state == (declined ? .declined : .withdrawn))
        if declined {
            presenter.show()
            let reconsidered = try #require(decisions.presentation(for: pending.decision.id))
            reconsidered.respond(.approve)
            #expect(try decisions.check(candidate).allowed)
            #expect(try decisions.check(candidate).allowed == false)
        }
        presenter.close()
    }

    @Test(arguments: [false, true]) func replacingTheReviewedActionClosesItsPanelUntilThePersonReopensIt(authorityChanged: Bool) throws {
        var world = SignalWorld(); let signal = world.signal(), taskID = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let task = try #require(h.workspace.state.task(id: taskID))
        let question = QuestionRounds.Question(session: "worker", tab: "main", text: "Which label?", message: "Question: Which label?")
        let binding = QuestionRounds.binding(task: taskID, stage: 1, ownership: 0, question: question)
        var context = "original"
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, context: { context }, workerBinding: { _, _ in binding })
        func candidate(_ reply: String) -> OperatorUserDecisions.Candidate {
            .worker(task: task, question: question, binding: binding, proposal: reply, reason: "Review the reply.")
        }
        let first = try decisions.check(candidate("Use the first label."))
        let presenter = OperatorDecisionPanelPresenter(decisions: decisions, present: { panel in
            panel.alphaValue = 0; panel.ignoresMouseEvents = true; panel.orderFront(nil)
        })
        presenter.show()
        let content = try #require(presenter.panel?.contentView)
        settle(content)
        #expect(presenter.panel?.isVisible == true && decisions.showing)
        let old = try #require(decisions.presentation(for: first.decision.id))
        if authorityChanged { context = "changed"; decisions.refresh() }
        let replacement = candidate(authorityChanged ? "Use the first label." : "Use the second label.")
        let second = try decisions.check(replacement)
        settle(content)
        #expect(second.decision.id != first.decision.id)
        #expect(presenter.panel?.isVisible == false && !decisions.showing)
        old.respond(.approve)
        #expect(decisions.available.isEmpty && !second.allowed)
        presenter.show()
        let fresh = try #require(decisions.presentation(for: second.decision.id))
        #expect(fresh.canApprove && decisions.selected == second.decision.id)
        fresh.respond(.approve)
        #expect(try decisions.check(replacement).allowed)
        #expect(try decisions.check(replacement).allowed == false)
        presenter.close()
    }

    @Test func onlyADefaultThatDeletesIsRed() {
        let remove = ModalPrompter.alert(for: AlertPrompt(message: "Remove task?", buttons: ["Remove", "Cancel"], defaultDeletes: true))
        #expect(remove.buttons.map(\.hasDestructiveAction) == [true, false])
        let project = ModalPrompter.alert(for: AlertPrompt(message: "Remove project?", buttons: ["Remove", "Cancel"]))
        #expect(project.buttons.map(\.hasDestructiveAction) == [false, false], "a project's files are kept: blue")
        let unsaved = ModalPrompter.alert(for: AlertPrompt(message: "Uncommitted changes",
                                                           buttons: ["Keep Task", "Delete Changes and Remove"], escape: 0))
        #expect(unsaved.buttons.map(\.hasDestructiveAction) == [false, false],
                "a destructive button that isn't the default is the plain grey one")
    }

    @Test func theDefaultAnswersReturnAndTheSafeChoiceEscape() {
        let remove = ModalPrompter.alert(for: AlertPrompt(message: "Remove task?", buttons: ["Remove", "Cancel"], defaultDeletes: true))
        #expect(remove.buttons.map(\.keyEquivalent) == [Self.enter, Self.escape])
        let later = ModalPrompter.alert(for: AlertPrompt(message: "Update?", buttons: ["Update", "Later"], escape: 1))
        #expect(later.buttons.map(\.keyEquivalent) == [Self.enter, Self.escape], "Later is handed ⎋: NSAlert gives it only to Cancel")
        // A safe default keeps ↩; `ask` answers ⎋ for it.
        let quit = ModalPrompter.alert(for: AlertPrompt(message: "Unsaved", buttons: ["Cancel Quit", "Quit Without Saving"], escape: 0))
        #expect(quit.buttons.map(\.keyEquivalent) == [Self.enter, ""])
    }

    @Test func escapeFallsToCancelOrALoneButton() {
        #expect(AlertPrompt(message: "m", buttons: ["Remove", "Cancel"]).escapeButton == 1)
        #expect(AlertPrompt(message: "m").escapeButton == 0, "an OK-only alert: ⎋ is OK")
        #expect(AlertPrompt(message: "m", buttons: ["Import", "Skip"], escape: 1).escapeButton == 1)
        #expect(AlertPrompt(message: "m", buttons: ["Keep Task", "Delete Changes and Remove"], escape: 0).escapeButton == 0)
    }

    /// The app's alert prompts, with their title and detail.
    @Test func theRemoveTaskAlertHasARedDefaultAndCancelOnEscape() async throws {
        let prompter = ScriptedPrompter(answering: "⎋")
        let fixture = try await RaceFixture(prompter: prompter)
        defer { fixture.cleanUp() }
        let task = TaskItem.make(project: fixture.project.id, worktreePath: fixture.repo.path + "/.worktrees/work", model: "opus",
            createdAt: Date())
        fixture.controller.workspace.mutate { $0.tasks = [task] }

        try await fixture.controller.teardown.remove(task, consent: .ask)
        #expect(fixture.controller.state.tasks.map(\.id) == [task.id], "⎋ cancels")
        let asked = try #require(prompter.asked.first)
        #expect(asked.buttons == ["Remove", "Cancel"])
        #expect(asked.defaultDeletes)
        #expect(asked.escapeButton == 1)
        #expect(asked.detail == "Deletes its worktree and closes its iTerm2 window.", "no path: the row was clicked")
        #expect(asked.checkbox == "Delete local branch")
        #expect(asked.checkboxHelp == "feat/work", "the branch is on the tooltip, not the label")
        #expect(fixture.controller.state.tasks == [task])
    }

    @Test func theCheckboxCarriesItsTooltip() throws {
        let alert = ModalPrompter.alert(for: AlertPrompt(message: "Remove task?", buttons: ["Remove", "Cancel"],
                                                         checkbox: "Delete local branch", checkboxHelp: "feat/work"))
        #expect(alert.showsSuppressionButton)
        let checkbox = try #require(alert.suppressionButton)
        #expect(checkbox.title == "Delete local branch")
        #expect(checkbox.toolTip == "feat/work")
    }

    @Test func theRemoveProjectAlertIsBlueBecauseItKeepsTheFiles() async throws {
        let prompter = ScriptedPrompter(answering: "⎋")
        let fixture = try await RaceFixture(prompter: prompter)
        defer { fixture.cleanUp() }

        await fixture.controller.projects.confirmRemove(project: fixture.project)

        let asked = try #require(prompter.asked.first)
        #expect(asked.buttons == ["Remove", "Cancel"])
        #expect(!asked.defaultDeletes)
        #expect(asked.detail == "Removes the project from AiTerm. Files are kept and terminal windows stay open.")
        #expect(fixture.controller.state.projects == [fixture.project], "⎋ cancels")
    }

    @Test func theRemoveProjectAlertCountsItsTasksRatherThanListingTheirPaths() async throws {
        let prompter = ScriptedPrompter(answering: "⎋", "⎋")
        let fixture = try await RaceFixture(prompter: prompter)
        defer { fixture.cleanUp() }
        func task(_ name: String) -> TaskItem {
            TaskItem.make(project: fixture.project.id, title: name, branch: "feat/" + name,
                worktreePath: fixture.repo.path + "/.worktrees/" + name, model: "opus", createdAt: Date())
        }
        fixture.controller.workspace.mutate { $0.tasks = [task("one")] }
        await fixture.controller.projects.confirmRemove(project: fixture.project)
        fixture.controller.workspace.mutate { $0.tasks = [task("one"), task("two")] }
        await fixture.controller.projects.confirmRemove(project: fixture.project)

        #expect(prompter.asked.map(\.detail) == [
            "Removes the project and its task from AiTerm. Files, worktrees and windows are kept.",
            "Removes the project and its 2 tasks from AiTerm. Files, worktrees and windows are kept.",
        ])
    }

    @Test func untickingWorktreeImportAddsOnlyTheProject() async throws {
        let fixture = try await RaceFixture(prompter: ScriptedPrompter(answering: "⎋"))
        defer { fixture.cleanUp() }
        let controller = fixture.controller
        controller.workspace.mutate { $0.items = [] }
        #expect(controller.workspace.flush())
        try fixture.git.run(["worktree", "add", "-q", "-b", "feat/old", fixture.repo.path + "/.worktrees/old"], in: fixture.repo.path)

        await controller.projects.addProject(path: fixture.repo.path)

        await controller.savePreparedProject(importWorktrees: false)
        #expect(fixture.prompter.asked.isEmpty)
        #expect(controller.state.projects.map(\.path) == [fixture.repo.path])
        #expect(controller.state.tasks.isEmpty, "the import checkbox was cleared")
    }
}
