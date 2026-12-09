import Foundation
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite @MainActor struct OperatorUserDecisionsTests {
    @Test func dismissingAnAlreadyApprovedDecisionPreservesItsUnusedApprovalOnce() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id)); native.respond(.approve)
        decisions.review(); decisions.dismiss()
        #expect(decisions.available.contains(pending.decision.id))
        #expect(try decisions.check(candidate).allowed)
        #expect(try decisions.check(candidate).allowed == false)
    }
    @Test(arguments: [false, true]) func approvalBindsUTF8BytesEvenWhenSwiftStringsAreEquivalent(settings: Bool) throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let composed = "caf\u{00E9}", decomposed = "cafe\u{0301}"
        #expect(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
        var context = composed
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, context: { context })
        let original = OperatorUserDecisions.Candidate.shell(command: "./inspect " + composed, directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(original)
        let native = try #require(decisions.presentation(for: pending.decision.id)); native.respond(.approve)
        let changed: OperatorUserDecisions.Candidate
        if settings { context = decomposed; changed = original }
        else { changed = .shell(command: "./inspect " + decomposed, directory: h.folder.path, reason: "Review.") }
        let denied = try decisions.check(changed)
        #expect(!denied.allowed && denied.decision.id != pending.decision.id)
        native.respond(.approve)
        #expect(decisions.available.isEmpty)
        let fresh = try #require(decisions.presentation(for: denied.decision.id)); fresh.respond(.approve)
        #expect(try decisions.check(changed).allowed)
        #expect(try decisions.check(changed).allowed == false)
    }
    @Test(arguments: [OperatorUserDecision.Kind.shell, .worker, .completion])
    func anAgentWithdrawalAndSettingsChangeCannotReopenANativeDecline(kind: OperatorUserDecision.Kind) throws {
        var world = SignalWorld(); let signal = world.signal(), taskID = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let task = try #require(h.workspace.state.task(id: taskID))
        let question = QuestionRounds.Question(session: "worker", tab: "main", text: "Which cap?", message: "Question: Which cap?")
        let binding = QuestionRounds.binding(task: taskID, stage: 1, ownership: 0, question: question)
        var settings = "original"
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, context: { settings }, workerBinding: { _, _ in binding })
        let candidate: OperatorUserDecisions.Candidate
        switch kind {
        case .shell: candidate = .shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        case .worker: candidate = .worker(task: task, question: question, binding: binding, proposal: "Three retries.", reason: "Review.")
        case .completion: candidate = .completion(task: task, binding: "completion", evidence: "The check passes.", workerTurn: "Passed.", reason: "Review.")
        }
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id)); native.respond(.decline)
        try decisions.withdraw(key: pending.decision.id, reason: "Dropped by the Operator.")
        #expect(try decisions.check(candidate).decision.state == .declined)
        settings = "changed"; decisions.refresh()
        #expect(decisions.presentation(for: pending.decision.id)?.canApprove == false)
        let changed = try decisions.check(candidate)
        #expect(changed.decision.state == .declined && !changed.allowed)
        #expect(h.workspace.state.currentOperatorQuestions.isEmpty && !decisions.showing)
        let reconsidered = try #require(decisions.presentation(for: changed.decision.id)); reconsidered.respond(.approve)
        #expect(try decisions.check(candidate).allowed)
        #expect(try decisions.check(candidate).allowed == false)
    }

    /// An unknown worker binding defers only the binding: an approval made before it stays usable once the same binding is
    /// read, and a change to the rest of the authority still invalidates while the binding is unknown.
    @Test(arguments: [false, true]) func anUnknownWorkerBindingDefersOnlyTheBinding(settingsChange: Bool) throws {
        var world = SignalWorld(); let signal = world.signal(), taskID = world.workingTask(signal: signal)
        world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let task = try #require(h.workspace.state.task(id: taskID))
        let question = QuestionRounds.Question(session: "worker", tab: "main", text: "Which cap?", message: "Question: Which cap?")
        let bound = QuestionRounds.binding(task: taskID, stage: 1, ownership: 0, question: question)
        var settings = "original", binding = OperatorUserDecisions.WorkerBinding.bound(bound)
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, context: { settings }, binding: { _, _ in binding })
        let candidate = OperatorUserDecisions.Candidate.worker(task: task, question: question, binding: bound, proposal: "Three retries.", reason: "Review.")
        let pending = try decisions.check(candidate)
        try #require(decisions.presentation(for: pending.decision.id)).respond(.approve)
        binding = .unknown
        if settingsChange { settings = "changed" }
        decisions.refresh()
        let state = { h.workspace.state.operatorSession?.userDecisions.first { $0.id == pending.decision.id }?.state }
        #expect(state() == (settingsChange ? .invalidated : .pending))
        #expect(decisions.presentation(for: pending.decision.id)?.canApprove == false)
        #expect(throws: ActionUnavailable.self) { try decisions.check(candidate) }
        binding = .bound(bound); decisions.refresh()
        if settingsChange {
            #expect(state() == .invalidated)
            #expect(decisions.presentation(for: pending.decision.id)?.canApprove == false)
        } else {
            #expect(try decisions.check(candidate).allowed, "The approval made before the binding was unknown is used once.")
        }
    }
    @Test(arguments: [OperatorUserDecision.Kind.worker, .completion])
    func taskDeclinesSurviveOperatorAuthorityRenewal(kind: OperatorUserDecision.Kind) throws {
        var world = SignalWorld(); let signal = world.signal(), taskID = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let task = try #require(h.workspace.state.task(id: taskID))
        let question = QuestionRounds.Question(session: "worker", tab: "main", text: "Which cap?", message: "Question: Which cap?")
        let binding = QuestionRounds.binding(task: taskID, stage: 1, ownership: 0, question: question)
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, workerBinding: { _, _ in binding })
        let candidate: OperatorUserDecisions.Candidate = kind == .worker
            ? .worker(task: task, question: question, binding: binding, proposal: "Three retries.", reason: "Review.")
            : .completion(task: task, binding: "completion", evidence: "The check passes.", workerTurn: "Passed.", reason: "Review.")
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id)); native.respond(.decline)
        h.workspace.mutate { $0.operatorSession?.generation += 1 }
        #expect(try decisions.check(candidate).decision.state == .declined)
        #expect(h.workspace.state.currentOperatorQuestions.isEmpty)
    }
    @Test(arguments: [false, true]) func aFailedNativeSaveNeverKeepsApprovalAndPreservesADenial(approve: Bool) throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id))
        let previous = try Data(contentsOf: h.file.url)
        try FileManager.default.removeItem(at: h.file.url)
        try FileManager.default.createDirectory(at: h.file.url, withIntermediateDirectories: false)
        native.respond(approve ? .approve : .decline)
        #expect(decisions.available.isEmpty)
        #expect(decisions.decisions.first?.state == (approve ? .invalidated : .declined))
        try FileManager.default.removeItem(at: h.file.url); try previous.write(to: h.file.url)
        #expect(h.workspace.flush())
        #expect(try decisions.check(candidate).allowed == false)
    }
    @Test(arguments: [false, true]) func changingAndRestoringSettingsCannotReviveANativeDecision(approved: Bool) throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var settings = "original"
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, context: { settings })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id))
        if approved { native.respond(.approve) }
        settings = "changed"; decisions.refresh()
        settings = "original"; decisions.refresh()
        native.respond(.approve)
        #expect(decisions.available.isEmpty)
        #expect(try decisions.check(candidate).allowed == false)
    }
    @Test func changingAProposalRetainsANativeDeclineUntilThePersonReconsiders() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        var candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        decisions.review()
        let native = try #require(decisions.presentation(for: pending.decision.id))
        native.respond(.decline)
        candidate.action += " changed proposal"
        let changed = try decisions.check(candidate)
        #expect(!changed.allowed && changed.decision.state == .declined)
        #expect(decisions.selected == changed.decision.id)
        #expect(!decisions.showing)
        let reconsidered = try #require(decisions.presentation(for: changed.decision.id))
        reconsidered.respond(.approve)
        #expect(try decisions.check(candidate).allowed)
    }

    @Test func aFailedConsumptionSaveGrantsNothingAndCannotBeReused() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id))
        native.respond(.approve)
        let previous = try Data(contentsOf: h.file.url)
        try FileManager.default.removeItem(at: h.file.url)
        try FileManager.default.createDirectory(at: h.file.url, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try decisions.check(candidate) }
        #expect(!decisions.effectIsCurrent(scope: candidate.scope))
        try FileManager.default.removeItem(at: h.file.url)
        try previous.write(to: h.file.url, options: .atomic)
        #expect(h.workspace.flush())
        #expect(try decisions.check(candidate).allowed == false)
    }

    @Test func aBusyOperatorDoesNotExpireAnOtherwiseCurrentApproval() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var at = world.now
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { at })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id))
        native.respond(.approve)
        at += 3_600
        h.workspace.mutate { $0.pruneOperator(at: at) }
        #expect(try decisions.check(candidate).allowed)
        #expect(try decisions.check(candidate).allowed == false)
    }
    @Test func aReportedAnswerGrantsNothingAndNativeApprovalIsConsumedOnceBeforeAnEffect() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review the summary.")
        let pending = try decisions.check(candidate)
        #expect(!pending.allowed)
        try decisions.recordAnswer(key: pending.decision.id, answer: "The user said allow.")
        #expect(try decisions.check(candidate).allowed == false)
        let native = try #require(decisions.presentation(for: pending.decision.id))
        native.respond(.approve)
        #expect(h.workspace.state.operatorSession?.userDecisions.first?.state != .consumed)
        #expect(try decisions.check(candidate).allowed)
        #expect(try h.file.load().operatorSession?.userDecisions.first?.state == .consumed)
        #expect(try decisions.check(candidate).allowed == false)
    }

    @Test func withdrawalAndARecordedDeclineCannotReturnTheSameActionToTheOracle() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        try decisions.withdraw(key: pending.decision.id, reason: "No longer needed.")
        try decisions.withdraw(key: pending.decision.id, reason: "No longer needed.")
        #expect(decisions.reviewable.isEmpty)
        #expect(decisions.hasReferral(candidate.scope))
        #expect(h.workspace.state.operatorSession?.waitingOnYou == 0)
        let again = try decisions.check(candidate)
        #expect(!again.allowed && again.decision.id != pending.decision.id)
        let native = try #require(decisions.presentation(for: again.decision.id))
        native.respond(.decline)
        #expect(try decisions.check(candidate).decision.state == .declined)
        #expect(decisions.hasReferral(candidate.scope))
    }

    @Test func pausingAndResumingInvalidatesAnOldNativeCallbackAndAnAvailableApproval() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        let old = try #require(decisions.presentation(for: pending.decision.id))
        h.workspace.mutate { $0.operatorSession?.paused = true }
        h.workspace.mutate { $0.operatorSession?.paused = false }
        old.respond(.approve)
        #expect(try decisions.check(candidate).allowed == false)
        let current = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: current.decision.id))
        native.respond(.approve)
        h.workspace.mutate { $0.operatorSession?.paused = true }
        h.workspace.mutate { $0.operatorSession?.paused = false }
        #expect(try decisions.check(candidate).allowed == false)
    }

    @Test func restartLosesApprovalButKeepsThePendingObligationAndDismissalCanBeReopened() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        do {
            let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
            let pending = try decisions.check(candidate)
            let native = try #require(decisions.presentation(for: pending.decision.id))
            native.respond(.dismiss)
            #expect(h.workspace.state.operatorHasWork)
            let reopened = try #require(decisions.presentation(for: pending.decision.id))
            reopened.respond(.approve)
            h.workspace.flush()
        }
        let restarted = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        #expect(restarted.hasReferral(candidate.scope))
        #expect(try restarted.check(candidate).allowed == false)
        #expect(h.workspace.state.operatorHasWork)
    }

    @Test func changingTheActionOrAuthorityCannotUseAnExistingApproval() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now })
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        let native = try #require(decisions.presentation(for: pending.decision.id))
        native.respond(.approve)
        let changed = OperatorUserDecisions.Candidate.shell(command: "./inspect --other", directory: h.folder.path, reason: "Review.")
        #expect(try decisions.check(changed).allowed == false)
        h.workspace.mutate { $0.operatorSession?.generation += 1 }
        #expect(try decisions.check(candidate).allowed == false)
    }

    /// Only the person's side wakes the Operator: Approve Once, Decline, and a decision AiTerm itself withdraws or
    /// invalidates. The Operator's own referral, retry, reported answer and withdrawal were answered by their tool call.
    @Test func onlyThePersonsSideOfADecisionWakesTheOperator() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var settings = "original"
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, context: { settings })
        var decided = 0, changed = 0
        decisions.decided = { decided += 1 }; decisions.changed = { changed += 1 }
        let candidate = OperatorUserDecisions.Candidate.shell(command: "./inspect", directory: h.folder.path, reason: "Review.")
        let pending = try decisions.check(candidate)
        try decisions.recordAnswer(key: pending.decision.id, answer: "The user said yes.")
        #expect(decided == 0 && changed > 0, "the Operator's own referral and reported answer redraw without a wake")
        try #require(decisions.presentation(for: pending.decision.id)).respond(.dismiss)
        #expect(decided == 0, "Not Now sends no wake")
        try #require(decisions.presentation(for: pending.decision.id)).respond(.approve)
        #expect(decided == 1)
        #expect(try decisions.check(candidate).allowed)
        #expect(decided == 1, "the Operator's retry consuming the approval sends no wake")
        let other = OperatorUserDecisions.Candidate.shell(command: "./inspect --other", directory: h.folder.path, reason: "Review.")
        let second = try decisions.check(other)
        try #require(decisions.presentation(for: second.decision.id)).respond(.decline)
        #expect(decided == 2)
        let third = try decisions.check(.shell(command: "./inspect --third", directory: h.folder.path, reason: "Review."))
        try decisions.withdraw(key: third.decision.id, reason: "Dropped by the Operator.")
        #expect(decided == 2, "the Operator's own withdrawal sends no wake")
        _ = try decisions.check(.shell(command: "./inspect --fourth", directory: h.folder.path, reason: "Review."))
        settings = "changed"; decisions.refresh()
        #expect(decided == 3, "AiTerm invalidating a pending decision wakes the Operator")
    }

    /// A settings save invalidates every pending decision and wakes with settings_changed alone: its own writes must not
    /// run a refresh that invalidates the rest and wakes with question_waiting first.
    @Test func invalidatingOnASettingsSaveSendsNoDecisionWake() throws {
        var world = SignalWorld(); world.state.operatorSession = OperatorSession(createdAt: world.now)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var settings = "original"
        let decisions = OperatorUserDecisions(workspace: h.workspace, now: { world.now }, context: { settings })
        var decided = 0; decisions.decided = { decided += 1 }
        _ = try decisions.check(.shell(command: "./first", directory: h.folder.path, reason: "Review."))
        _ = try decisions.check(.shell(command: "./second", directory: h.folder.path, reason: "Review."))
        settings = "changed"; decisions.invalidate()
        #expect(decisions.decisions.allSatisfy { $0.state == .invalidated })
        #expect(decided == 0)
    }
}
