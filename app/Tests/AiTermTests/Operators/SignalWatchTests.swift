import Foundation
import Synchronization
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

@MainActor @Suite struct SignalWatchTests {
    private func stages(_ h: SignalHarness, at: Date, effects: OperatorInFlight = OperatorInFlight(),
                        launched: @escaping @MainActor () -> Void = {}) -> StageRunner {
        StageRunner(workspace: h.workspace, journal: h.journal, now: { at }, ports: .init(
            workerIsWorking: { _ in false }, prepare: { task, _ in task }, launch: { _, _ in launched(); return "worker-window" }, restore: { $0 }),
            effects: effects)
    }
    private func ready(merged: Bool = false) -> RequestWatch.Snapshot {
        var facts = DoneCheck.Facts()
        facts.hostReadComplete = true; facts.approved = true; facts.threadsResolved = true; facts.merged = merged
        return .init(reference: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), facts: facts,
                     head: "aabbcc", localHead: "aabbcc", approvals: true, greenChecks: true)
    }
    @Test func aClaimTakenDuringTheReadCannotConsumeTheDoneEdge() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let effects = OperatorInFlight(), runner = stages(h, at: world.now, effects: effects)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }), effects: effects)
        let entered = TestLatch(), release = TestLatch(), snapshot = done(true)
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in entered.signal(); await release.wait(); return snapshot },
            oracleMerge: { _, _ in .vetoed("unused") }, merge: { _, _, _ in .blocked("unused") }), effects: effects)
        let pass = Task { await watch.pass() }
        await entered.wait()
        #expect(effects.claim(id))
        release.signal()
        await pass.value
        #expect(h.workspace.state.task(id: id)?.signalTask?.doneMatched == false)
        effects.release(id)
        await watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .done)
    }

    @Test func aDiscoveredRequestAddsTheOrdinaryClickableBadge() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }; let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let link = MergeRequestRef(iid: 7, title: "Retries", url: "https://git.example/shop/web/-/merge_requests/7")
        var snapshot = ready(); snapshot.link = link
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in snapshot }, oracleMerge: { _, _ in .vetoed("unused") }, merge: { _, _, _ in .blocked("unused") }))
        await watch.pass()
        #expect(h.workspace.state.task(id: id)?.mr == link)
    }
    /// The watch with a scripted read, a busy switch and a Then that counts archives.
    @MainActor private final class EdgeRig {
        var snapshot: RequestWatch.Snapshot
        var busy = false, reads = 0, archived = 0
        private(set) var watch: RequestWatch!
        init(_ h: SignalHarness, world: SignalWorld, runner: StageRunner, snapshot: RequestWatch.Snapshot) {
            self.snapshot = snapshot
            let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
                workerIsWorking: { _ in false }, archive: { [unowned self] task, _ in
                    archived += 1; h.workspace.mutate { $0.moveToArchive(taskId: task.id, branch: task.branch, at: world.now) }
                }, remove: { _, _ in Issue.record("It should archive") }))
            watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
                workerIsWorking: { [unowned self] _ in busy }, read: { [unowned self] _ in reads += 1; return self.snapshot },
                oracleMerge: { _, _ in Issue.record("No merge requested"); return .vetoed("unused") }, merge: { _, _, _ in Issue.record("No merge requested"); return .blocked("unused") }))
        }
    }
    /// A merge when ready watch whose host merges when asked, and a worker that takes the carry-on line as
    /// `SignalWorkerIO.message` does: the stage goes back to working and the hand-back is saved as made.
    @MainActor private final class MergeRig {
        var merged = false, closed = false, doneMatches = false
        var oracleSays = true, oracleResult: RequestWatch.OracleMergeResult? = nil
        var reachesHost = true, answerLost = false, readLostAfterMerge = false, handBackFails = false
        var head = "aabbcc", localHead = "aabbcc"
        var answer: MergeReadiness = .merged(commit: "m1abcdef9", head: "aabbcc")
        var hasWorker = true
        var clock: () -> Date
        private(set) var merges = 0, oracleCalls = 0, archived = 0, told: [String] = []
        private(set) var watch: RequestWatch!
        init(_ h: SignalHarness, world: SignalWorld, runner: StageRunner, effects: OperatorInFlight = OperatorInFlight(),
             now: (() -> Date)? = nil) {
            clock = now ?? { world.now }
            let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: clock, ports: .init(
                workerIsWorking: { _ in false }, archive: { [unowned self] task, _ in
                    archived += 1; h.workspace.mutate { $0.moveToArchive(taskId: task.id, branch: task.branch, at: self.clock()) }
                }, remove: { _, _ in }))
            watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
                workerIsWorking: { _ in false }, read: { [unowned self] _ in
                    if merged, readLostAfterMerge { readLostAfterMerge = false; throw ActionUnavailable("The host did not answer.") }
                    var facts = DoneCheck.Facts()
                    facts.hostReadComplete = true; facts.approved = true; facts.threadsResolved = true
                    facts.merged = merged; facts.closed = closed; facts.doneMatches = doneMatches
                    return .init(reference: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), facts: facts,
                                 head: head, localHead: localHead, approvals: true, greenChecks: true, mergeCommit: merged ? "m1abcdef9" : nil)
                }, oracleMerge: { [unowned self] _, _ in
                    oracleCalls += 1
                    if let oracleResult { return oracleResult }
                    return oracleSays ? .agreed : .vetoed("NO — not ready.")
                },
                merge: { [unowned self] _, _, intend in
                    guard reachesHost else { throw ActionUnavailable("Its local head changed before merging.") }
                    try intend(); merges += 1
                    if case .merged = answer { merged = true }
                    if answerLost { merged = true; throw ActionUnavailable("The host did not answer.") }
                    return answer
                }, handBack: { [unowned self] task, line in
                    #expect(effects.holds(task.id), "the hand-back holds its task, so no stage result moves it on meanwhile")
                    if handBackFails { throw ActionUnavailable("Worker tab was busy.") }
                    told.append(line)
                    try h.workspace.mutate { state in
                        try state.updateSignalItem(task.id) { task in
                            guard var record = task.signalTask else { return }
                            record = try SignalTransitions.apply(.workRequested, to: record, at: self.clock())
                            record.merge?.handBackOwed = false; task.signalTask = record
                        }
                    }
                    h.workspace.flush()
                }, hasWorker: { [unowned self] _ in hasWorker }), effects: effects, now: clock)
        }
    }
    private func done(_ matches: Bool, merged: Bool = false, closed: Bool = false) -> RequestWatch.Snapshot {
        var value = ready(merged: merged); value.facts.doneMatches = matches; value.facts.closed = closed; return value
    }
    /// A match that comes while the worker's first turn runs is not read then; the first read after it is the edge.
    @Test func aMatchDuringTheFirstTurnEndsTheStageAtTheNextRead() async throws {
        var world = SignalWorld(); let signal = world.signal(then: .archive), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = EdgeRig(h, world: world, runner: stages(h, at: world.now), snapshot: done(true))
        rig.busy = true
        await rig.watch.pass()
        #expect(rig.reads == 0 && h.workspace.state.task(id: id)?.signalTask?.phase == .working)
        rig.busy = false
        await rig.watch.pass()
        #expect(rig.reads == 1 && rig.archived == 1)
        #expect(h.workspace.state.archived(id: id)?.task.signalTask?.phase == .archived)
        await rig.watch.pass()
        #expect(rig.reads == 1 && rig.archived == 1, "an archived task is not read again")
    }
    /// A Done query that already matched at the baseline is not done; it must stop matching and match again.
    @Test func aDoneQueryMatchingAtItsBaselineWaitsForAFreshMatch() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.phase = .watching; $0.doneMatched = true }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = EdgeRig(h, world: world, runner: stages(h, at: world.now), snapshot: done(true))
        await rig.watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .watching)
        #expect(h.workspace.state.task(id: id)?.signalTask?.doneMatched == true)
        rig.snapshot = done(false); await rig.watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.doneMatched == false, "every complete read is the new observation")
        rig.snapshot = done(true); await rig.watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .done)
    }
    /// With no observation yet, a read is the baseline: a match then is not an edge.
    @Test func aStageWithoutABaselineTakesItsFirstReadAsTheBaseline() async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.phase = .watching }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = EdgeRig(h, world: world, runner: stages(h, at: world.now), snapshot: done(true))
        await rig.watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .watching)
        #expect(h.workspace.state.task(id: id)?.signalTask?.doneMatched == true)
    }
    /// A merged or closed merge request ends the stage whatever its Done query says.
    @Test(arguments: [false, true]) func aMergedOrClosedRequestIsAlwaysDone(closed: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.phase = .watching; $0.doneMatched = true }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = EdgeRig(h, world: world, runner: stages(h, at: world.now), snapshot: done(true))
        await rig.watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .watching)
        rig.snapshot = done(true, merged: !closed, closed: closed); await rig.watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .done)
    }
    /// Held for merge when ready: the line names what the merge lacks.
    @Test func aTaskHeldForItsMergeSavesWhatTheMergeLacks() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.phase = .watching; $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }; let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let snapshot = FixtureValue(ready())
        snapshot.value.greenChecks = false
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in snapshot.value },
            oracleMerge: { _, _ in Issue.record("Checks are not green"); return .vetoed("unused") }, merge: { _, _, _ in .blocked("unused") }))
        await watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.waitingOn?.mergeBlockers == [.checks])
        snapshot.value.greenChecks = true
        snapshot.value.facts.threadsResolved = false
        snapshot.value.localHead = "local"
        await watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.waitingOn?.mergeBlockers == [.threads, .push])
    }
    /// As `SignalHostIO` builds it: approved, but the host not ready while its checks run. The approval is not what
    /// the merge waits for; with every gate met, the host's own hold is.
    @Test func anApprovedRequestWhoseHostIsNotReadyNamesTheRealBlocker() {
        var facts = DoneCheck.Facts(); facts.hostReadComplete = true; facts.approved = true; facts.threadsResolved = true
        var running = RequestWatch.Snapshot(reference: nil, facts: facts, head: "h", localHead: "h",
                                            approvals: false, greenChecks: false, hostReady: false)
        #expect(running.mergeBlockers == [.checks])
        running.greenChecks = true
        #expect(running.mergeBlockers == [.host], "Green, approved, resolved and pushed, yet the host holds it: conflicts")
        running.hostReady = true; running.approvals = true
        #expect(running.mergeBlockers.isEmpty && running.canMerge)
        running.facts.approved = false; running.approvals = false
        #expect(running.mergeBlockers == [.approval])
    }
    @Test func aNewStageForgetsWhomThePreviousOneWaitedOn() throws {
        var record = SignalTask.make(item: .ticket(site: "https://jira.example", key: "PAY-1"), startedAt: Date())
        record.phase = .done; record.waitingOn = SignalWaitFacts(mergeBlockers: [.checks])
        let stage = SignalStage(signal: record.current.signal, item: record.current.item, matchedAt: Date(), configuration: record.current.configuration)
        let next = try SignalTransitions.apply(.matched(stage), to: record, at: Date())
        #expect(next.stage == 2 && next.waitingOn == nil)
    }
    /// Merge when ready waits on no Done query: the host's readiness and the Oracle's yes merge it, and AiTerm's own
    /// merge hands the stage back to its worker rather than ending it.
    @Test func mergeWhenReadyMergesWithoutADoneMatchAndHandsTheStageBack() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now))
        await rig.watch.pass()
        #expect(rig.merges == 1 && h.workspace.state.task(id: id)?.signalTask?.phase == .working)
        #expect(rig.told == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.thenApplied != true && rig.archived == 0)
    }
    /// A review task never merges, even with merge when ready saved on its stage; its Done trigger ends it.
    @Test func aReviewTaskNeverMerges() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        if let index = world.state.tasks.firstIndex(where: { $0.id == id }) { world.state.tasks[index].kind = .review }
        let h = try SignalHarness(world); defer { h.cleanUp() }; let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in done(true) },
            oracleMerge: { _, _ in Issue.record("A review task is never merged"); return .vetoed("unused") },
            merge: { _, _, _ in Issue.record("A review task is never merged"); return .blocked("unused") }))
        await watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .done)
    }

    @Test(arguments: ["approval", "checks", "threads", "head", "oracle", "changed-head"])
    func aMergeRequiresTheWholeFloorAndTheOraclesYes(reason: String) async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true)
        let task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now },
                              ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        var reads = 0, merges = 0, asked: [String?] = []
        let activity = OperatorActivityTracker()
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in
                reads += 1
                var value = ready()
                if reason == "approval" { value.approvals = false }
                if reason == "checks" { value.greenChecks = false }
                if reason == "threads" { value.facts.threadsResolved = false }
                if reason == "head" { value.localHead = "different" }
                if reason == "changed-head", reads > 1 { value.head = "different"; value.localHead = "different" }
                return value
            }, oracleMerge: { _, _ in asked.append(activity.act(for: task)); return reason != "oracle" ? .agreed : .vetoed("NO — vetoed") }, merge: { _, _, intend in try intend(); merges += 1; return .merged(commit: "m1abcdef9", head: "aabbcc") }),
            activity: activity)
        await watch.pass()
        #expect(merges == 0)
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase != .done)
        #expect(asked.allSatisfy { $0 == "consulting the Oracle" }, "The veto shows on the task's row while it runs.")
        #expect(activity.act(for: task) == nil && !activity.isRunning, "and is gone once the merge's body ends")
    }

    @Test func mergeWhenReadyKeepsWatchingUntilTheMergeFloorHolds() async throws {
        var world = SignalWorld()
        let signal = world.signal(then: .archive, merges: true)
        let id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        var archived = false
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now },
                              ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in archived = true }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in var value = done(true); value.greenChecks = false; return value },
            oracleMerge: { _, _ in Issue.record("Checks are not green"); return .vetoed("unused") }, merge: { _, _, _ in Issue.record("Checks are not green"); return .blocked("unused") }))
        await watch.pass()
        #expect(!archived && h.workspace.state.tasks.first?.signalTask?.canRunThen == false, "a fresh Done match does not end a stage before its merge")
    }

    @Test func aMergeIsConfirmedFromTheHostBeforeItsWorkerIsTold() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true)
        let task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now },
                              ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        var events: [String] = [], merged = false
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in events.append("read"); return ready(merged: merged) },
            oracleMerge: { _, _ in events.append("oracle"); return .agreed },
            merge: { _, _, intend in
                #expect(h.workspace.state.task(id: task)?.signalTask?.merge == nil)
                try intend()
                #expect(h.workspace.state.task(id: task)?.signalTask?.merge == SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc"),
                        "saved as AiTerm's before the host is asked")
                events.append("merge"); merged = true; return .merged(commit: "m1abcdef9", head: "aabbcc")
            }, handBack: { _, _ in events.append("told") }))
        await watch.pass()
        #expect(events == ["read", "oracle", "read", "merge", "read", "told"])
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase != .done)
        #expect(h.workspace.state.task(id: task)?.signalTask?.thenApplied != true)
    }

    /// The merge veto saves nothing while the Oracle reads it; its agreement alone lets the merge go ahead.
    @Test func noRoundIsSavedWhileTheMergeVetoIsHeld() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true)
        let task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now },
                              ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let entered = TestLatch(), release = TestLatch()
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in entered.signal(); await release.wait(); return .critique("YES") }
        var merged = false
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in ready(merged: merged) },
            oracleMerge: { task, snapshot in
                let status = OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: true, task: task.id)
                if case .agreed = await oracle.consult.consult(.mergeVeto(head: snapshot.head, status: status), binding: .init(claim: SignalClaim(task))) { return .agreed }
                return .vetoed("NO")
            }, merge: { _, _, intend in try intend(); merged = true; return .merged(commit: "m1abcdef9", head: "aabbcc") }))
        let pass = Task { await watch.pass() }
        await entered.wait()
        #expect(h.workspace.state.operatorSession?.oracleRounds.isEmpty == true && !merged)
        #expect(oracle.prompts.first.map { $0.contains("Judge this explicitly enabled automatic merge.") && $0.contains("Head: aabbcc.") } == true)
        release.signal(); await pass.value
        #expect(merged && h.workspace.state.operatorSession?.oracleRounds.isEmpty == true)
        #expect(h.workspace.state.task(id: task)?.signalTask?.merge?.accepted == true)
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase != .done, "AiTerm's merge goes back to the worker")
    }

    /// A merge whose Oracle veto is held, and with `holdingTheRead` its first host read too: the watch, Then, the stage
    /// owner and the tool handler share one in-flight set.
    @MainActor private final class HeldMerge {
        let entered = TestLatch(), release = TestLatch()
        let reading = TestLatch(), read = TestLatch()
        private var holdsRead: Bool
        private(set) var merged = false
        private(set) var watch: RequestWatch!, handler: SignalOperatorToolHandler!
        init(_ h: SignalHarness, world: SignalWorld, holdingTheRead: Bool = false, ready: @escaping (Bool) -> RequestWatch.Snapshot) {
            holdsRead = holdingTheRead
            let effects = OperatorInFlight(), entered = entered, release = release
            let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
                workerIsWorking: { _ in false }, prepare: { task, _ in task }, launch: { _, _ in "worker-window" }, restore: { $0 }), effects: effects)
            let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now },
                                  ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }), effects: effects)
            let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in entered.signal(); await release.wait(); return .critique("YES") }
            watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
                workerIsWorking: { _ in false }, read: { [unowned self] _ in
                    if self.holdsRead { self.holdsRead = false; self.reading.signal(); await self.read.wait() }
                    return ready(self.merged)
                },
                oracleMerge: { task, snapshot in
                    let status = OperatorDigest(state: h.workspace.state, at: world.now, oracleOn: true, task: task.id)
                    if case .agreed = await oracle.consult.consult(.mergeVeto(head: snapshot.head, status: status), binding: .init(claim: SignalClaim(task))) { return .agreed }
                    return .vetoed("NO")
                }, merge: { [unowned self] _, _, intend in try intend(); self.merged = true; return .merged(commit: "m1abcdef9", head: "aabbcc") }), effects: effects)
            let off = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }, on: false)
            handler = SignalOperatorToolHandler(workspace: h.workspace, stages: runner,
                questions: QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: off.consult, ports: .init(
                    question: { _, _ in nil }, deliver: { _, _, _ in })),
                choices: AgentChoiceRounds(workspace: h.workspace, now: { world.now }, oracle: off.consult, ports: .init(weeklyUsage: { [:] }, installedAgents: { [] })),
                journal: h.journal, now: { world.now }, ports: .init(oracleEnabled: { false }, workerQuestion: { _, _ in false }, read: { _ in [:] },
                    message: { _, _, _, _ in }, openTab: { _, _, _, _, _, _ in [:] }, jiraSearch: { _ in [] }, consult: { _, _ in .unavailable(.off) }),
                effects: effects)
        }
    }

    /// A stage result of any outcome waits for the merge holding its task: the Operator's block is refused as at work,
    /// and the merge goes ahead once its veto agrees.
    @Test func aStageResultIsRefusedWhileTheMergeHoldsItsTaskAndTheMergeGoesAhead() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true)
        let task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = HeldMerge(h, world: world, ready: { ready(merged: $0) })
        let pass = Task { await rig.watch.pass() }
        await rig.entered.wait()
        let session = try #require(h.workspace.state.operatorSession)
        let answer = await rig.handler.respond(OperatorRequest(requestId: "blocked", operatorId: session.id.uuidString, tool: "finish_stage",
            arguments: ["task": .string(task.uuidString), "stage": 1, "ownership": 0, "key": "blocked", "outcome": "blocked",
                        "evidence": "The worker gave up."], generation: session.generation))
        #expect(answer.message == SignalTransitionError.workerIsWorking.localizedDescription)
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .working)
        rig.release.signal(); await pass.value
        #expect(rig.merged && h.workspace.state.task(id: task)?.signalTask?.merge?.accepted == true)
    }

    /// A block that reaches the stage while the merge's veto is out, by any path, stops the merge.
    @Test func aStageBlockedWhileTheVetoIsOutStopsTheMerge() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true)
        let task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = HeldMerge(h, world: world, ready: { ready(merged: $0) })
        let pass = Task { await rig.watch.pass() }
        await rig.entered.wait()
        try h.workspace.mutate { state in
            try state.updateSignalTask(task) { $0 = try SignalTransitions.apply(.block("The worker gave up."), to: $0, at: world.now) }
        }
        rig.release.signal(); await pass.value
        #expect(!rig.merged)
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .blocked)
    }

    /// A block that lands while the pass reads the request, before the merge holds the task, also stops the merge: the
    /// stage left the phase the pass read it in.
    @Test func aStageBlockedWhileThePassReadsTheRequestIsNeverMerged() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true)
        let task = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = HeldMerge(h, world: world, holdingTheRead: true, ready: { ready(merged: $0) })
        let pass = Task { await rig.watch.pass() }
        await rig.reading.wait()
        let session = try #require(h.workspace.state.operatorSession)
        let answer = await rig.handler.respond(OperatorRequest(requestId: "blocked", operatorId: session.id.uuidString, tool: "finish_stage",
            arguments: ["task": .string(task.uuidString), "stage": 1, "ownership": 0, "key": "blocked", "outcome": "blocked",
                        "evidence": "The worker gave up."], generation: session.generation))
        #expect(answer.message == nil, "nothing holds the task while the pass reads")
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .blocked)
        rig.read.signal(); await pass.value
        #expect(!rig.merged)
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .blocked)
    }

    @Test func pauseDuringArchiveCannotStrandACompletedStage() async throws {
        var world = SignalWorld()
        let signal = world.signal(then: .archive), id = world.workingTask(signal: signal)
        world.state.operatorSession = .open(createdAt: world.now)
        world.state.updateSignalTask(id) { $0.phase = .done }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let entered = TestLatch(), release = TestLatch()
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: stages(h, at: world.now),
            now: { world.now }, ports: .init(workerIsWorking: { _ in false }, archive: { task, allowed in
                #expect(allowed())
                h.workspace.mutate { $0.moveToArchive(taskId: id, branch: task.branch, at: world.now) }
                #expect(h.workspace.flush())
                entered.signal()
                await release.wait()
            }, remove: { _, _ in Issue.record("Expected archive") }))
        let closing = Task { await then.apply(id) }
        await entered.wait()
        h.workspace.mutate { $0.operatorSession?.paused = true }
        release.signal()
        await closing.value
        let saved = try h.file.load()
        #expect(saved.archived(id: id)?.task.signalTask?.phase == .archived)
        #expect(saved.archived(id: id)?.task.signalTask?.thenApplied == true)
        #expect(!h.workspace.state.operatorHasWork)
    }

    @Test func startupSettlesAnArchiveSavedBeforeTheGitReply() async throws {
        var world = SignalWorld()
        let signal = world.signal(then: .archive), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.phase = .done }
        world.state.moveToArchive(taskId: id, branch: "topic", at: world.now)
        let projectSignal = world.projectSignal(then: .archive)
        let ordinary = world.markedTask(signal: projectSignal, item: world.ticket("PAY-2").item)
        let doneAt = world.now
        world.state.updateSignalItem(ordinary) { $0.signalOrigin?.doneAt = doneAt }
        world.state.moveToArchive(taskId: ordinary, branch: "another-topic", at: world.now)
        let h = try SignalHarness(world), ports = OperatorPorts.scratch()
        defer { h.cleanUp(); try? FileManager.default.removeItem(at: ports.home) }
        let root = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace),
            work: WorkInFlight(), ports: ports, daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        root.sourceRegistrations = { _ in [] }
        root.tabsKnown = true
        root.start(); defer { root.stop() }
        await ports.work.settled()
        let saved = try h.file.load()
        #expect(saved.archived(id: ordinary)?.task.signalOrigin?.thenApplied == true)
        #expect(saved.archived(id: id)?.task.signalTask?.phase == .archived)
        #expect(saved.archived(id: id)?.task.signalTask?.thenApplied == true)
        #expect(!h.workspace.state.operatorHasWork)
    }

    /// Then holds its task: a stage queued meanwhile waits for it, and starts once Then lets go.
    @Test func aStageQueuedWhileThenRunsWaitsAndStartsAfterThenReleases() async throws {
        var world = SignalWorld(); let first = world.signal(then: .archive), next = world.signal(age: 1), task = world.workingTask(signal: first)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalTask(task) { $0.phase = .done } }
        let effects = OperatorInFlight(), entered = TestLatch(), release = TestLatch()
        var launches = 0
        let runner = stages(h, at: world.now, effects: effects, launched: { launches += 1 })
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in entered.signal(); await release.wait() }, remove: { _, _ in }),
            effects: effects)
        let closing = Task { await then.apply(task) }
        await entered.wait()
        h.workspace.mutate { $0.updateSignalTask(task) { record in
            record.pendingStages.append(SignalStage(signal: next, item: world.ticket().item, matchedAt: world.now,
                                                   configuration: world.state.signal(id: next)!, prompt: "/psg:review"))
        } }
        await #expect(throws: SignalTransitionError.workerIsWorking) { try await runner.finish(task, action: .advancePending) }
        #expect(launches == 0 && h.workspace.state.task(id: task)?.signalTask?.phase == .done)
        release.signal(); await closing.value
        #expect(launches == 1)
        #expect(h.workspace.state.task(id: task)?.signalTask?.current.signal == next)
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .working)
    }

    @Test func pendingWorkThatArrivesDuringCleanupPreventsThenAndContinuesTheSameTask() async throws {
        var world = SignalWorld(); let first = world.signal(then: .remove), next = world.signal(age: 1), task = world.workingTask(signal: first)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        h.workspace.mutate { $0.updateSignalTask(task) { $0.phase = .done } }
        let runner = stages(h, at: world.now)
        var removed = false
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, allowed in
                h.workspace.mutate { $0.updateSignalTask(task) { record in
                    record.pendingStages.append(SignalStage(signal: next, item: world.ticket().item, matchedAt: world.now,
                                                           configuration: world.state.signal(id: next)!, prompt: "/psg:review"))
                } }
                guard allowed() else { throw ActionUnavailable("A new stage waits.") }
                removed = true
            }))
        await then.apply(task)
        #expect(!removed && h.workspace.state.tasks.map(\.id) == [task])
        #expect(h.workspace.state.task(id: task)?.signalTask?.current.signal == next)
        #expect(h.workspace.state.task(id: task)?.signalTask?.phase == .working)
    }

    /// After AiTerm's merge the worker is told once, and the stage ends only when its Done query matches after that.
    @Test func theWorkerIsToldOnceAndTheStageEndsOnItsDoneQuery() async throws {
        var world = SignalWorld(); let signal = world.signal(then: .archive, merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now))
        await rig.watch.pass()
        #expect(rig.told == ["AiTerm merged !7 at m1abcde; carry on."] && h.workspace.state.task(id: id)?.signalTask?.phase == .working)
        await rig.watch.pass()
        #expect(rig.told.count == 1, "the line goes once")
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .working && rig.archived == 0, "merged alone no longer ends it")
        rig.doneMatches = true; await rig.watch.pass()
        #expect(rig.archived == 1 && rig.told.count == 1 && rig.merges == 1)
    }
    /// A Done query that already matched before the merge, as when the worker moved the ticket, ends the stage at the
    /// first read after the hand-back: the hand-back reads it afresh from not matching.
    @Test func aDoneQueryMatchingBeforeTheMergeEndsTheStageAfterTheHandBack() async throws {
        var world = SignalWorld(); let signal = world.signal(then: .archive, merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = true }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now)); rig.doneMatches = true
        await rig.watch.pass()
        #expect(rig.told.count == 1 && rig.archived == 0 && h.workspace.state.task(id: id)?.signalTask?.doneMatched == false)
        await rig.watch.pass()
        #expect(rig.archived == 1)
    }
    /// A merge whose answer or confirming read was lost, or that the host had not finished, is still AiTerm's once a read
    /// shows the request merged at the head it asked for.
    @Test(arguments: ["lost read", "lost answer", "waiting"]) func aMergeTheHostConfirmsLaterIsStillAiTerms(_ how: String) async throws {
        var world = SignalWorld(); let signal = world.signal(then: .archive, merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now))
        switch how {
        case "lost read": rig.readLostAfterMerge = true
        case "lost answer": rig.answerLost = true; rig.answer = .waiting("unused")
        default: rig.answer = .waiting("The merge is still running.")
        }
        await rig.watch.pass()
        #expect(rig.told.isEmpty && h.workspace.state.task(id: id)?.signalTask?.merge?.head == "aabbcc")
        rig.merged = true; await rig.watch.pass()
        #expect(rig.told == ["AiTerm merged !7 at m1abcde; carry on."] && rig.archived == 0)
    }
    /// Merged by someone else, with no merge of AiTerm's saved or after AiTerm's was refused or never sent, or closed:
    /// the stage ends as before and the worker is not told.
    @Test(arguments: ["no merge", "refused", "never sent", "closed"]) func aMergeBySomeoneElseOrACloseEndsTheStage(_ how: String) async throws {
        var world = SignalWorld(); let signal = world.signal(then: .archive, merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now))
        switch how {
        case "refused": rig.answer = .blocked("It has conflicts.")
        case "never sent": rig.reachesHost = false
        default: rig.oracleSays = false
        }
        await rig.watch.pass()
        #expect(rig.archived == 0 && h.workspace.state.task(id: id)?.signalTask?.merge == nil)
        if how == "closed" { rig.closed = true } else { rig.merged = true }
        await rig.watch.pass()
        #expect(rig.archived == 1 && rig.told.isEmpty)
    }
    /// With its worker gone the stage blocks, saying why; resuming it launches with the carry-on line, and a launch that
    /// fails before reaching the worker keeps the line for the next resume.
    @Test func aStageWhoseWorkerIsGoneBlocksAndResumeSendsTheLine() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false; $0.phase = .watching }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var prompts: [String] = [], fails = true
        let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, prepare: { task, _ in task }, launch: { _, prompt in
                prompts.append(prompt)
                if fails { fails = false; throw ActionUnavailable("Claude has not passed Messaging for its installed version.") }
                return "worker-window"
            }, restore: { $0 }))
        let rig = MergeRig(h, world: world, runner: runner); rig.hasWorker = false
        await rig.watch.pass()
        #expect(rig.told.isEmpty && h.workspace.state.task(id: id)?.signalTask?.phase == .blocked)
        #expect(h.workspace.state.task(id: id)?.signalTask?.blockedReason == "AiTerm merged !7 at m1abcde; its worker is gone.")
        try await runner.resume(id)
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .blocked && h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true)
        try await runner.resume(id)
        #expect(prompts.count == 2 && prompts.allSatisfy { $0.hasSuffix("\n\nAiTerm merged !7 at m1abcde; carry on.") })
        let journal = try TaskJournal.read(task: id, folder: h.folder.appendingPathComponent("journals"))
        #expect(journal.contains { $0.text == .ours("AiTerm merged !7 at m1abcde; carry on.") }, "the line is journaled as a hand-back's is")
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .working)
    }

    /// Reproduces the silent automatic-merge stall: repeated Oracle timeouts while the stage is still in `.working`
    /// must record explicit merge-wait telemetry (last attempt, blocker, error, bounded exponential backoff), surface
    /// in `run_status`, avoid hammering the Oracle before `nextRetryAt`, and recover automatically once the Oracle agrees
    /// — merging and handing back once.
    @Test func oracleTimeoutsRecordObservableBackoffAndRecoverAutomatically() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let clock = FixtureValue(world.now)
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now), now: { clock.value })
        var events: [(UUID, Bool, String)] = []
        rig.watch.onEvent = { task, failed, detail, _ in events.append((task, failed, detail)) }
        rig.oracleResult = .timedOut("The Oracle didn’t answer within 3 minutes.")

        // Attempt 1 -> 60s backoff
        await rig.watch.pass()
        #expect(rig.oracleCalls == 1 && rig.merges == 0)
        let first = try #require(rig.watch.mergeWait(for: id))
        #expect(first.blocker == .oracleTimeout && first.outcome == .oracleUnavailable)
        #expect(first.attempts == 1 && first.lastAttemptAt == clock.value)
        #expect(first.error == "The Oracle didn’t answer within 3 minutes.")
        #expect(first.nextRetryAt == clock.value.addingTimeInterval(60))
        #expect(events.count == 1 && events[0].1)

        // Surfaced in run_status (OperatorDigest)
        let digest = OperatorDigest(state: h.workspace.state, at: clock.value, oracleOn: true, mergeWaits: rig.watch.mergeWaits)
        #expect(digest.tasks.first?.mergeWait == first)

        // Before nextRetryAt: watch pass reads the host without re-running the Oracle
        clock.value = clock.value.addingTimeInterval(30)
        await rig.watch.pass()
        #expect(rig.oracleCalls == 1, "bounded backoff prevents hammering the Oracle every tick")

        // Attempt 2 at +60s -> 120s backoff, and identical issue does not spam activity events
        clock.value = first.nextRetryAt!
        await rig.watch.pass()
        #expect(rig.oracleCalls == 2)
        let second = try #require(rig.watch.mergeWait(for: id))
        #expect(second.attempts == 2 && second.nextRetryAt == clock.value.addingTimeInterval(120))
        #expect(events.count == 1, "repeated identical timeout does not spam activity log")

        // Verify exponential backoff is bounded at 15 minutes
        #expect(MergeWaitStatus.retryBackOff(forAttempts: 1) == 60)
        #expect(MergeWaitStatus.retryBackOff(forAttempts: 2) == 120)
        #expect(MergeWaitStatus.retryBackOff(forAttempts: 3) == 240)
        #expect(MergeWaitStatus.retryBackOff(forAttempts: 4) == 480)
        #expect(MergeWaitStatus.retryBackOff(forAttempts: 5) == 900)
        #expect(MergeWaitStatus.retryBackOff(forAttempts: 20) == 900)

        // Oracle recovers on the next due retry -> merges once, hands back once, clears mergeWait
        clock.value = second.nextRetryAt!
        rig.oracleResult = .agreed
        await rig.watch.pass()
        #expect(rig.oracleCalls == 3 && rig.merges == 1 && rig.told == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == true)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == false)
        #expect(rig.watch.mergeWait(for: id) == nil, "cleared once merged and handed back")

        // A later pass never merges twice or resumes the worker twice
        await rig.watch.pass()
        #expect(rig.merges == 1 && rig.told.count == 1)
    }

    /// Reproduces the `finish_stage(done)` busy race from the incident: when `RequestWatch` holds the task for an
    /// Oracle merge check, `finish_stage` refuses with `workerIsWorking` without writing a phantom journal entry.
    @Test func aBusyFinishStageRefusalDoesNotPolluteTheJournal() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = HeldMerge(h, world: world, ready: { ready(merged: $0) })
        let pass = Task { await rig.watch.pass() }
        await rig.entered.wait()
        let session = try #require(h.workspace.state.operatorSession)
        let answer = await rig.handler.respond(OperatorRequest(requestId: "done", operatorId: session.id.uuidString, tool: "finish_stage",
            arguments: ["task": .string(id.uuidString), "stage": 1, "ownership": 0, "key": "done-1", "outcome": "done",
                        "evidence": "Pre-merge checks complete."], generation: session.generation))
        #expect(answer.message == SignalTransitionError.workerIsWorking.localizedDescription)
        let entries = try TaskJournal.read(task: id, folder: h.folder.appendingPathComponent("journals"))
        #expect(entries.isEmpty, "a refused finish_stage must not record stage-result journal evidence")
        rig.release.signal(); await pass.value
    }

    /// An asynchronous `.waiting` merge response records pending merge observability, never submits a second merge for
    /// the same head while still open, and settles `accepted = true` and hands back once as soon as the host confirms merged.
    @Test func asyncWaitingMergeNeverMergesTwiceAndSettlesAcceptedOnConfirmation() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let clock = FixtureValue(world.now)
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now), now: { clock.value })
        rig.answer = .waiting("GitLab has not finished merging it")

        await rig.watch.pass()
        #expect(rig.merges == 1 && rig.told.isEmpty)
        let saved = try #require(h.workspace.state.task(id: id)?.signalTask?.merge)
        #expect(!saved.accepted && saved.handBackOwed)
        let wait = try #require(rig.watch.mergeWait(for: id))
        #expect(wait.blocker == .mergeWaiting && wait.mergePending && wait.handBackOwed)

        // Subsequent passes while still open at the same head poll reads without re-invoking Oracle or merge.
        clock.value = clock.value.addingTimeInterval(20)
        await rig.watch.pass()
        #expect(rig.merges == 1 && rig.oracleCalls == 1)

        // As soon as the host confirms merged, settle accepted = true and hand back once.
        rig.merged = true
        await rig.watch.pass()
        #expect(rig.merges == 1 && rig.told == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == true)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == false)
        #expect(rig.watch.mergeWait(for: id) == nil)
    }

    /// An already-accepted merge never sends a second merge RPC even if a stale host read momentarily reports open,
    /// and a failed hand-back retries until delivered without handing back twice.
    @Test func acceptedMergeNeverMergesTwiceAndHandBackRetriesIdempotently() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) {
            $0.doneMatched = false
            var merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
            merge.accepted = true; merge.commit = "m1abcdef9"
            $0.merge = merge
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now))

        // Stale host read still says open: must NOT call Oracle or merge again
        rig.merged = false
        await rig.watch.pass()
        #expect(rig.oracleCalls == 0 && rig.merges == 0)
        #expect(rig.watch.mergeWait(for: id)?.blocker == .mergeWaiting)

        // Host reports merged, but first hand-back fails -> stays owed, surfaces handBackError
        rig.merged = true
        rig.handBackFails = true
        await rig.watch.pass()
        #expect(rig.merges == 0 && rig.told.isEmpty)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true)
        #expect(rig.watch.mergeWait(for: id)?.blocker == .handBackError)
        #expect(rig.watch.mergeWait(for: id)?.error == "Worker tab was busy.")

        // Next pass delivers hand-back once and clears status
        rig.handBackFails = false
        await rig.watch.pass()
        #expect(rig.told == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == false)
        #expect(rig.watch.mergeWait(for: id) == nil)

        // Subsequent passes never hand back twice
        await rig.watch.pass()
        #expect(rig.told.count == 1)
    }

    /// When an unconfirmed merge (`accepted == false`) was saved for an old head and the branch moves to a new head
    /// while still open, the stale merge intent is cleared and the new head is evaluated immediately without old backoff.
    @Test func aNewHeadClearsStaleUnconfirmedMergeAndBackoff() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now))
        rig.answer = .waiting("GitLab has not finished merging it")
        await rig.watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.head == "aabbcc")
        #expect(rig.watch.mergeWait(for: id)?.blocker == .mergeWaiting)

        // New commit pushed to branch while still open -> stale intent cleared, new head merges immediately
        rig.head = "ddeeff"; rig.localHead = "ddeeff"
        rig.answer = .merged(commit: "m2abcdef9", head: "ddeeff")
        await rig.watch.pass()
        #expect(rig.merges == 2 && h.workspace.state.task(id: id)?.signalTask?.merge?.head == "ddeeff")
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == true)
    }

    /// Distinct Oracle outcomes (`off`, `vetoed`, `unclear`, `failed`) and host refusals surface their exact blocker
    /// and reason, and sleep/wake or network return clears transient backoff while preserving non-transient holds.
    @Test func oracleAndRefusalOutcomesAreClassifiedAndWakeClearsTransientBackoff() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let clock = FixtureValue(world.now)
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now), now: { clock.value })

        rig.oracleResult = .off
        await rig.watch.pass()
        #expect(rig.watch.mergeWait(for: id)?.blocker == .oracleOff)
        rig.watch.resetRetryBackoff(for: .wake)
        #expect(rig.watch.mergeWait(for: id)?.nextRetryAt != nil, "wake does not clear Oracle-off backoff")
        rig.watch.resetRetryBackoff(for: .settings)
        #expect(rig.watch.mergeWait(for: id)?.nextRetryAt == nil, "settings save clears Oracle-off backoff")

        rig.oracleResult = .vetoed("NO — missing migration guard")
        await rig.watch.pass()
        #expect(rig.watch.mergeWait(for: id)?.blocker == .oracleVeto)
        #expect(rig.watch.mergeWait(for: id)?.error == "NO — missing migration guard")

        rig.watch.resetRetryBackoff(for: .settings)
        rig.oracleResult = .timedOut("The Oracle didn’t answer within 3 minutes.")
        await rig.watch.pass()
        #expect(rig.watch.mergeWait(for: id)?.blocker == .oracleTimeout)
        #expect(rig.watch.mergeWait(for: id)?.nextRetryAt != nil)
        rig.watch.resetRetryBackoff(for: .network)
        #expect(rig.watch.mergeWait(for: id)?.nextRetryAt != nil, "routine network churn does not reset local Oracle-timeout backoff")
        rig.watch.resetRetryBackoff(for: .wake)
        #expect(rig.watch.mergeWait(for: id)?.nextRetryAt == nil, "wake clears transient Oracle timeout backoff")

        rig.oracleResult = .agreed
        rig.answer = .blocked("GitLab refused to merge it (HTTP 405)")
        await rig.watch.pass()
        #expect(rig.watch.mergeWait(for: id)?.blocker == .mergeRefused)
        #expect(rig.watch.mergeWait(for: id)?.error == "GitLab refused to merge it (HTTP 405)")
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge == nil)
    }

    /// Once AiTerm submits a merge for `(request, head)` and the host replies `.waiting` (unconfirmed), later passes
    /// must NEVER re-invoke the Oracle or send a second merge for the same head: they keep polling reads and hand back
    /// once when the host confirms.
    @Test func anUnconfirmedWaitingMergeNeverMergesTwiceAndHandsBackOnceConfirmed() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let clock = FixtureValue(world.now)
        let rig = MergeRig(h, world: world, runner: stages(h, at: world.now), now: { clock.value })

        // First attempt returns async `.waiting` -> saves unconfirmed `merge` intent
        rig.answer = .waiting("GitLab has not finished merging it")
        await rig.watch.pass()
        #expect(rig.merges == 1 && rig.oracleCalls == 1)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == false)
        #expect(rig.watch.mergeWait(for: id)?.blocker == .mergeWaiting)
        #expect(rig.watch.mergeWait(for: id)?.mergePending == true)

        // Advance well past any backoff while still open at the same head: NO second Oracle or merge call
        clock.value = clock.value.addingTimeInterval(3_600)
        await rig.watch.pass()
        #expect(rig.merges == 1 && rig.oracleCalls == 1, "must never submit a second merge for the same head")
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.head == "aabbcc")
        #expect(rig.watch.mergeWait(for: id)?.blocker == .mergeWaiting)
        #expect(rig.watch.mergeWait(for: id)?.error == "GitLab has not finished merging it")

        // First async merge now completes on GitLab -> AiTerm recognizes it as ours and hands back once
        rig.merged = true
        await rig.watch.pass()
        #expect(rig.merges == 1 && rig.oracleCalls == 1)
        #expect(rig.told == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == true)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == false)
    }

    /// A transient host-read error must not erase an active Oracle retry deadline, must back off repeated failing
    /// reads cleanly, and a clean host read when no merge request exists yet must clear any stale `.hostRead` status.
    @Test func transientHostReadPreservesOracleBackoffAndClearsWhenNoRequestExists() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let clock = FixtureValue(world.now)
        let readFails = FixtureValue(false), hasRequest = FixtureValue(true), oracleCalls = FixtureValue(0), reads = FixtureValue(0)
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { clock.value },
                              ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false }, read: { _ in
                reads.value += 1
                if readFails.value { throw ActionUnavailable("HTTP 503") }
                if !hasRequest.value {
                    return RequestWatch.Snapshot(reference: nil, facts: DoneCheck.Facts(), head: nil, localHead: nil,
                                                 approvals: false, greenChecks: false)
                }
                return ready()
            }, oracleMerge: { _, _ in
                oracleCalls.value += 1
                return .timedOut("The Oracle didn’t answer within 3 minutes.")
            }, merge: { _, _, _ in .blocked("unused") }), now: { clock.value })

        // Two Oracle timeouts establish a +120s Oracle retry deadline.
        await watch.pass()
        clock.value = try #require(watch.mergeWait(for: id)?.nextRetryAt)
        await watch.pass()
        #expect(oracleCalls.value == 2 && watch.mergeWait(for: id)?.blocker == .oracleTimeout)
        let oracleDeadline = try #require(watch.mergeWait(for: id)?.nextRetryAt)

        // Transient host-read failure at +10s surfaces `.hostRead` with its own bounded read retry (+60s) WITHOUT
        // erasing the longer Oracle deadline (+120s).
        clock.value = clock.value.addingTimeInterval(10)
        readFails.value = true
        await watch.pass()
        #expect(watch.mergeWait(for: id)?.blocker == .hostRead)
        let readRetryAt = try #require(watch.mergeWait(for: id)?.nextRetryAt)
        #expect(readRetryAt < oracleDeadline)

        // Before `readRetryAt`, repeated passes skip `ports.read` (bounded backoff).
        let readsAfterFirstFailure = reads.value
        clock.value = clock.value.addingTimeInterval(10)
        await watch.pass()
        #expect(reads.value == readsAfterFirstFailure, "failing host reads must back off until readRetryAt")

        // At `readRetryAt` (still before `oracleDeadline`), host read recovers: Oracle is NOT re-invoked and the
        // preserved `.oracleTimeout` wait with `oracleDeadline` is restored.
        clock.value = readRetryAt
        readFails.value = false
        await watch.pass()
        #expect(reads.value == readsAfterFirstFailure + 1)
        #expect(oracleCalls.value == 2 && watch.mergeWait(for: id)?.blocker == .oracleTimeout)
        #expect(watch.mergeWait(for: id)?.nextRetryAt == oracleDeadline)

        // On a task without a merge request yet, a clean host read after backoff/recovery clears stale `.hostRead`.
        watch.resetRetryBackoff(for: .settings)
        hasRequest.value = false
        readFails.value = true
        await watch.pass()
        #expect(watch.mergeWait(for: id)?.blocker == .hostRead)
        watch.resetRetryBackoff(for: .network)
        readFails.value = false
        await watch.pass()
        #expect(watch.mergeWait(for: id) == nil, "clean read without an open request clears stale host_read")
    }

    /// A slow Oracle check on one task must not starve unrelated tasks' host reads, Done triggers, or merges in the same pass.
    @Test func aSlowOracleDoesNotStarveUnrelatedTasksInTheSamePass() async throws {
        var world = SignalWorld()
        let mergeSignal = world.signal(merges: true), doneSignal = world.signal(age: 1)
        let slowTask = world.workingTask(signal: mergeSignal)
        let fastDone = world.workingTask(signal: doneSignal)
        world.state.updateSignalTask(slowTask) { $0.doneMatched = false }
        let secondItem = world.ticket("PAY-2").item
        world.state.updateSignalTask(fastDone) { $0.current.item = secondItem; $0.doneMatched = false; $0.phase = .watching }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now },
                              ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let enteredSlowOracle = TestLatch(), releaseSlowOracle = TestLatch()
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false },
            read: { task in task.id == slowTask ? ready() : done(true) },
            oracleMerge: { _, _ in
                enteredSlowOracle.signal()
                await releaseSlowOracle.wait()
                return .vetoed("NO")
            },
            merge: { _, _, _ in .blocked("unused") }), now: { world.now })

        let pass = Task { await watch.pass() }
        await enteredSlowOracle.wait()
        // While slowTask is blocked inside its Oracle check, fastDone has ALREADY finished in Phase 1.
        #expect(h.workspace.state.task(id: fastDone)?.signalTask?.phase == .done)
        releaseSlowOracle.signal()
        await pass.value
    }

    /// An Operator-decided stage with `merge.accepted == true && merge.handBackOwed == true` must stay watching instead
    /// of finishing and permanently dropping the worker hand-back.
    @Test func operatorDecidedFinishStageNeverDropsAnOwedMergeHandBack() async throws {
        var world = SignalWorld()
        let signal = world.signal(done: SignalTrigger(source: .operator, query: ""), merges: true)
        let id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) {
            var merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
            merge.accepted = true; merge.commit = "m1abcdef9"; merge.handBackOwed = true
            $0.merge = merge
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in .critique("YES") }
        let handler = SignalOperatorToolHandler(workspace: h.workspace, stages: runner,
            questions: QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult,
                ports: .init(question: { _, _ in nil }, deliver: { _, _, _ in })),
            choices: AgentChoiceRounds(workspace: h.workspace, now: { world.now }, oracle: oracle.consult,
                ports: .init(weeklyUsage: { [:] }, installedAgents: { [] })),
            journal: h.journal, now: { world.now },
            ports: .init(oracleEnabled: { true }, workerQuestion: { _, _ in false }, read: { _ in [:] },
                message: { _, _, _, _ in }, openTab: { _, _, _, _, _, _ in [:] }, jiraSearch: { _ in [] },
                consult: { _, _ in .agreed("YES", round: 1) },
                openRequest: { _ in Issue.record("No host check needed when handBackOwed is already true"); return false }))
        let session = try #require(h.workspace.state.operatorSession)
        let answer = await handler.respond(OperatorRequest(requestId: "done", operatorId: session.id.uuidString, tool: "finish_stage",
            arguments: ["task": .string(id.uuidString), "stage": 1, "ownership": 0, "key": "done-op-1", "outcome": "done",
                        "evidence": "All checks passed."], generation: session.generation))
        #expect(answer.message == nil && answer.value?["status"] == "watching")
        #expect(h.workspace.state.task(id: id)?.signalTask?.phase == .watching)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true)
    }

    /// Cold-start fallback `mergeWait` in `OperatorDigest` never fabricates an attempt timestamp or attempt count.
    @Test func coldStartDigestFallbackDoesNotFabricateAttemptTimestamps() throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) {
            $0.waitingOn = SignalWaitFacts(mergeBlockers: [.checks])
        }
        let digest = OperatorDigest(state: world.state, at: world.now, oracleOn: true)
        let wait = try #require(digest.tasks.first?.mergeWait)
        #expect(wait.blocker == .checks && wait.lastAttemptAt == nil && wait.attempts == 0)

        world.state.updateSignalTask(id) {
            $0.merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
        }
        let pending = try #require(OperatorDigest(state: world.state, at: world.now, oracleOn: true).tasks.first?.mergeWait)
        #expect(pending.blocker == .mergeWaiting && pending.mergePending && pending.handBackOwed)
        #expect(pending.lastAttemptAt == nil && pending.attempts == 0)
    }

    /// Wake and network-return events on `SignalOperatorController` clear transient merge backoff and trigger a fresh
    /// reconcile so recovery after sleep or an outage does not wait out stale backoff.
    @Test func wakeClearsTransientMergeBackoffAndReconciles() async throws {
        struct FixedHeadGit: GitRunning {
            func run(_ args: [String], in dir: String, timeout: TimeInterval, environment: [String: String]) throws -> String { "aabbcc" }
        }
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.tasks[0].branch = "work"
        world.state.tasks[0].mr = .init(iid: 7, title: "Work", url: "https://git.example/shop/web/-/merge_requests/7")
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world)
        var ports = OperatorPorts.scratch()
        ports.git = FixedHeadGit()
        var fireWake: (@MainActor () -> Void)?
        ports.wake = SystemWakeWatch { woke in fireWake = woke; return {} }
        defer { h.cleanUp(); try? FileManager.default.removeItem(at: ports.home) }

        let failing = Mutex(true)
        let stub = StubSession { request in
            if failing.withLock({ $0 }) { return (503, Data()) }
            let path = request.url!.path
            if path.hasSuffix("approvals") { return (200, Data(#"{"approved_by":[{"user":{"username":"alex"}}]}"#.utf8)) }
            if path.hasSuffix("discussions") { return (200, Data("[]".utf8)) }
            return (200, Data(#"{"iid":7,"title":"Work","source_branch":"work","target_branch":"main","web_url":"https://git.example/shop/web/-/merge_requests/7","state":"opened","sha":"aabbcc","head_pipeline":{"status":"running"},"detailed_merge_status":"ci_still_running"}"#.utf8))
        }
        let links = SignalConnections(gitLab: GitLabConfig(hostURL: URL(string: "https://git.example")!, token: "fake"), session: stub.session)
        let controller = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace),
            work: WorkInFlight(), ports: ports, daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        controller.readConnections = { links }
        controller.host.remote = { _, _ in "git@git.example:shop/web.git" }
        controller.sourceRegistrations = { _ in [] }
        controller.tabsKnown = true

        // First pass fails host read (HTTP 503), recording a transient host_read merge wait.
        controller.start(); defer { controller.stop() }
        await ports.work.settled()
        #expect(controller.watch.mergeWait(for: id)?.blocker == .hostRead)
        #expect(fireWake != nil)

        // Host recovers; firing wake clears hostDue/backoff and reconciles immediately without waiting 60s.
        failing.withLock { $0 = false }
        fireWake?()
        await ports.work.settled()
        #expect(controller.watch.mergeWait(for: id)?.blocker == .checks)
        #expect(controller.watch.mergeWait(for: id)?.error == "its pipeline is running")
    }

    /// Pending stages must not advance and discard `record.merge` while a post-merge hand-back is still owed,
    /// whether the merge is already confirmed (`accepted == true`) or still awaiting host confirmation (`accepted == false`).
    @Test(arguments: [true, false]) func pendingStageDoesNotAdvanceAndDiscardOwedMergeHandBack(accepted: Bool) throws {
        var world = SignalWorld()
        let first = world.signal(merges: true), second = world.signal(age: 1)
        let id = world.workingTask(signal: first)
        let nextStage = SignalStage(signal: second, item: world.ticket().item, matchedAt: world.now,
                                    configuration: world.state.signal(id: second)!, prompt: "/psg:review")
        var record = try #require(world.state.task(id: id)?.signalTask)
        var merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
        merge.accepted = accepted; merge.commit = accepted ? "m1abcdef9" : nil; merge.handBackOwed = true
        record.merge = merge
        record.pendingStages = [nextStage]

        // `.watch` with a pending stage keeps the current stage watching and preserves `merge` and `pendingStages`.
        let watching = try SignalTransitions.apply(.watch, to: record, at: world.now)
        #expect(watching.phase == .watching && watching.stage == record.stage)
        #expect(watching.merge?.handBackOwed == true && watching.pendingStages.count == 1)

        // `.advancePending` and `.matched` while watching with `handBackOwed == true` also keep `merge` intact.
        let stillWatching = try SignalTransitions.apply(.advancePending, to: watching, at: world.now)
        #expect(stillWatching.phase == .watching && stillWatching.stage == record.stage && stillWatching.merge?.handBackOwed == true)
        let matched = try SignalTransitions.apply(.matched(nextStage), to: watching, at: world.now)
        #expect(matched.phase == .watching && matched.stage == record.stage && matched.merge?.handBackOwed == true)
    }

    /// Blocking and resuming a stage while a merge intent is still UNCONFIRMED (`accepted == false, handBackOwed == true`)
    /// must launch with the stage prompt (never claiming "AiTerm merged ...") and must keep `handBackOwed == true`.
    @Test func resumingBlockedStageWithUnconfirmedMergeDoesNotAnnounceMergeOrClearHandBack() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) {
            $0.phase = .blocked
            $0.blockedReason = "Worker paused"
            // Unconfirmed merge intent: accepted == false, handBackOwed == true
            $0.merge = SignalMerge(request: SignalRequestRef(remote: "git@git.example:shop/web.git", number: 7), head: "aabbcc")
        }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        var prompts: [String] = []
        let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, prepare: { task, _ in task }, launch: { task, prompt in
                prompts.append(prompt)
                h.workspace.mutate { $0.updateSignalTask(task.id) {
                    if $0.merge?.accepted == true { $0.merge?.handBackOwed = false }
                } }
                return "worker-window"
            }, restore: { $0 }))
        try await runner.resume(id)
        #expect(prompts.count == 1)
        #expect(!prompts[0].contains("AiTerm merged"), "unconfirmed merge must never be announced as merged")
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.handBackOwed == true)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == false)
    }

    /// A definite non-merge refusal (HTTP 401/403/404) clears the saved merge intent and records `.mergeRefused`, so a
    /// subsequent external merge finishes the stage cleanly without falsely crediting AiTerm.
    @Test func definiteMergeAuthRefusalClearsIntentAndRecordsMergeRefused() async throws {
        var world = SignalWorld(); let signal = world.signal(then: .archive, merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        let archived = FixtureValue(0), merged = FixtureValue(false), told = FixtureValue([String]())
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { task, _ in
                archived.value += 1; h.workspace.mutate { $0.moveToArchive(taskId: task.id, branch: task.branch, at: world.now) }
            }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false },
            read: { _ in ready(merged: merged.value) },
            oracleMerge: { _, _ in .agreed },
            merge: { _, _, intend in
                try intend()
                throw GitLabError.unauthorized
            },
            handBack: { _, line in told.value.append(line) }), now: { world.now })

        await watch.pass()
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge == nil, "definite 401/403 refusal must clear merge intent")
        #expect(watch.mergeWait(for: id)?.blocker == .mergeRefused)
        #expect(watch.mergeWait(for: id)?.outcome == .hostRefused)

        // If a human later merges it, AiTerm ends the stage without claiming it merged the MR.
        merged.value = true
        await watch.pass()
        #expect(archived.value == 1 && told.value.isEmpty)
    }

    /// Operator-decided `finish_stage(done)` while the task's worker is busy must refuse WITHOUT appending a phantom
    /// `"Stage result (done): ..."` entry to the journal.
    @Test func operatorDecidedFinishStageWhileWorkerBusyDoesNotJournalPhantomResult() async throws {
        var world = SignalWorld()
        let signal = world.signal(done: SignalTrigger(source: .operator, query: ""))
        let id = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = StageRunner(workspace: h.workspace, journal: h.journal, now: { world.now }, ports: .init(
            workerIsWorking: { _ in true }, prepare: { task, _ in task }, launch: { _, _ in "w" }, restore: { $0 }))
        let oracle = ScriptedOracle(h.workspace, folder: h.folder, now: { world.now }) { _ in .critique("YES") }
        let handler = SignalOperatorToolHandler(workspace: h.workspace, stages: runner,
            questions: QuestionRounds(workspace: h.workspace, journal: h.journal, now: { world.now }, oracle: oracle.consult,
                ports: .init(question: { _, _ in nil }, deliver: { _, _, _ in })),
            choices: AgentChoiceRounds(workspace: h.workspace, now: { world.now }, oracle: oracle.consult,
                ports: .init(weeklyUsage: { [:] }, installedAgents: { [] })),
            journal: h.journal, now: { world.now },
            ports: .init(oracleEnabled: { true }, workerQuestion: { _, _ in false }, read: { _ in [:] },
                message: { _, _, _, _ in }, openTab: { _, _, _, _, _, _ in [:] }, jiraSearch: { _ in [] },
                consult: { _, _ in .agreed("YES", round: 1) }, openRequest: { _ in false }))
        let session = try #require(h.workspace.state.operatorSession)
        let answer = await handler.respond(OperatorRequest(requestId: "done-busy", operatorId: session.id.uuidString, tool: "finish_stage",
            arguments: ["task": .string(id.uuidString), "stage": 1, "ownership": 0, "key": "done-busy-1", "outcome": "done",
                        "evidence": "All checks passed."], generation: session.generation))
        #expect(answer.message?.contains("busy") == true)
        let entries = try TaskJournal.read(task: id, folder: h.folder.appendingPathComponent("journals"))
        #expect(!entries.contains { if case .ours(let s) = $0.text { s.contains("Stage result (done)") } else { false } },
                "busy refusal must not leave a phantom Stage result entry in the journal")
    }

    /// With `pass(awaitMerges: false)`, a slow Oracle on one task runs detached so subsequent passes continue observing
    /// and finishing unrelated tasks without waiting for the slow Oracle to return.
    @Test func detachedMergePassDoesNotStarveSubsequentPasses() async throws {
        var world = SignalWorld()
        let mergeSignal = world.signal(merges: true), doneSignal = world.signal(age: 1)
        let slowTask = world.workingTask(signal: mergeSignal)
        let otherTask = world.workingTask(signal: doneSignal)
        world.state.updateSignalTask(slowTask) { $0.doneMatched = false }
        let secondItem = world.ticket("PAY-2").item
        world.state.updateSignalTask(otherTask) { $0.current.item = secondItem; $0.doneMatched = false; $0.phase = .watching }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now },
                              ports: .init(workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let enteredSlowOracle = TestLatch(), releaseSlowOracle = TestLatch()
        let otherDone = FixtureValue(false)
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false },
            read: { task in task.id == slowTask ? ready() : done(otherDone.value) },
            oracleMerge: { _, _ in
                enteredSlowOracle.signal()
                await releaseSlowOracle.wait()
                return .vetoed("NO")
            },
            merge: { _, _, _ in .blocked("unused") }), now: { world.now })

        // Pass 1 starts slowTask's Oracle detached and returns immediately while otherTask is not yet done.
        await watch.pass(awaitMerges: false)
        await enteredSlowOracle.wait()
        #expect(h.workspace.state.task(id: otherTask)?.signalTask?.phase == .watching)

        // Pass 2 runs WHILE slowTask's Oracle is STILL blocked -> otherTask finishes cleanly!
        otherDone.value = true
        await watch.pass(awaitMerges: false)
        #expect(h.workspace.state.task(id: otherTask)?.signalTask?.phase == .done)

        releaseSlowOracle.signal()
        watch.stop()
    }

    /// A rate-limited merge (HTTP 429) clears the saved merge intent and retries cleanly after backoff instead of
    /// stalling permanently on that head.
    @Test func rateLimitedMergeClearsIntentAndRecoversAfterBackoff() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let clock = FixtureValue(world.now)
        let rateLimited = FixtureValue(true), merged = FixtureValue(false), mergeAttempts = FixtureValue(0), told = FixtureValue([String]())
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { clock.value }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false },
            read: { _ in ready(merged: merged.value) },
            oracleMerge: { _, _ in .agreed },
            merge: { _, _, intend in
                try intend()
                mergeAttempts.value += 1
                if rateLimited.value { throw GitLabError.badResponse(429) }
                merged.value = true
                return .merged(commit: "m1abcdef9", head: "aabbcc")
            },
            handBack: { task, line in
                told.value.append(line)
                h.workspace.mutate { $0.updateSignalTask(task.id) { $0.merge?.handBackOwed = false } }
            }), now: { clock.value })

        await watch.pass()
        #expect(mergeAttempts.value == 1)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge == nil, "HTTP 429 must clear merge intent")
        #expect(watch.mergeWait(for: id)?.blocker == .mergeRefused)
        let retryAt = try #require(watch.mergeWait(for: id)?.nextRetryAt)

        // Once the rate limit expires and backoff elapses, AiTerm retries and merges cleanly.
        rateLimited.value = false
        clock.value = retryAt
        await watch.pass()
        #expect(mergeAttempts.value == 2 && told.value == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == true)
    }

    /// After an async `.waiting` reply, if a subsequent host read reports a live `.blocked` failure (e.g. GitLab
    /// `broken_status` with `merge_error`), `RequestWatch` clears the failed unconfirmed intent, surfaces the refusal in
    /// `mergeWait` and the UI line, and recovers cleanly on the same head once the host returns to `mergeable`.
    @Test func unconfirmedWaitingMergeSurfacesSubsequentHostBlockedReason() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let clock = FixtureValue(world.now)
        let hostFailed = FixtureValue(false), merged = FixtureValue(false), merges = FixtureValue(0), told = FixtureValue([String]())
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { clock.value }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false },
            read: { _ in
                var snap = ready(merged: merged.value)
                if hostFailed.value {
                    snap.approvals = false
                    snap.hostReady = false
                    snap.hostBlocked = true
                    snap.hostReason = "Pre-receive hook declined the merge."
                }
                return snap
            },
            oracleMerge: { _, _ in .agreed },
            merge: { _, _, intend in
                try intend(); merges.value += 1
                if merges.value == 1 { return .waiting("GitLab has not finished merging it") }
                merged.value = true
                return .merged(commit: "m1abcdef9", head: "aabbcc")
            },
            handBack: { task, line in
                told.value.append(line)
                h.workspace.mutate { $0.updateSignalTask(task.id) { $0.merge?.handBackOwed = false } }
            }), now: { clock.value })

        await watch.pass()
        #expect(merges.value == 1 && watch.mergeWait(for: id)?.blocker == .mergeWaiting)

        // Host now reports broken_status + merge_error: clears failed unconfirmed intent and surfaces the refusal.
        hostFailed.value = true
        await watch.pass()
        #expect(merges.value == 1)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge == nil)
        let wait = try #require(watch.mergeWait(for: id))
        #expect(wait.blocker == .mergeRefused && wait.outcome == .hostRefused)
        #expect(wait.error == "Pre-receive hook declined the merge.")
        let retryAt = try #require(wait.nextRetryAt)
        let line = OperatorLine.waiting(for: world.state.signals[0].done, facts: SignalWaitFacts(mergeBlockers: [.host]),
                                        request: "!7", mergeWait: wait)
        #expect(line.text == "waiting to merge · merge refused")
        #expect(line.tooltip.contains("Pre-receive hook declined the merge."))

        // Once the hook is fixed and the MR returns to `mergeable`, AiTerm recovers on the same head after backoff.
        hostFailed.value = false
        clock.value = retryAt
        await watch.pass()
        #expect(merges.value == 2 && told.value == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == true)
    }

    /// A pre-connect transport failure (`GitLabError.unreachable` / `URLError.cannotConnectToHost`) clears the merge
    /// intent because no request reached the host, surfaces `.mergeError`, and recovers immediately when network returns.
    @Test func preConnectTransportFailureClearsIntentAndRecoversOnNetworkReturn() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let offline = FixtureValue(true), merged = FixtureValue(false), mergeAttempts = FixtureValue(0), told = FixtureValue([String]())
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false },
            read: { _ in ready(merged: merged.value) },
            oracleMerge: { _, _ in .agreed },
            merge: { _, _, intend in
                try intend()
                mergeAttempts.value += 1
                if offline.value { throw GitLabError.unreachable("Could not connect to the server.") }
                merged.value = true
                return .merged(commit: "m1abcdef9", head: "aabbcc")
            },
            handBack: { task, line in
                told.value.append(line)
                h.workspace.mutate { $0.updateSignalTask(task.id) { $0.merge?.handBackOwed = false } }
            }), now: { world.now })

        await watch.pass()
        #expect(mergeAttempts.value == 1)
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge == nil, "pre-connect failure must clear merge intent")
        #expect(watch.mergeWait(for: id)?.blocker == .mergeError)
        #expect(watch.mergeWait(for: id)?.clearsOnNetwork == true)

        // Network returns -> resets backoff immediately and merges cleanly on the same head.
        offline.value = false
        #expect(watch.resetRetryBackoff(for: .network))
        await watch.pass()
        #expect(mergeAttempts.value == 2 && told.value == ["AiTerm merged !7 at m1abcde; carry on."])
        #expect(h.workspace.state.task(id: id)?.signalTask?.merge?.accepted == true)
    }

    /// Saving an integration change in Settings › Integrations (without changing Operator settings) clears merge retry
    /// backoff and reconciles promptly so repairing an expired token does not wait out stale backoff.
    @Test func integrationSettingsSaveClearsMergeBackoffAndReconciles() async throws {
        struct FixedHeadGit: GitRunning {
            func run(_ args: [String], in dir: String, timeout: TimeInterval, environment: [String: String]) throws -> String { "aabbcc" }
        }
        var world = SignalWorld(); let signal = world.signal(merges: true), id = world.workingTask(signal: signal)
        world.state.tasks[0].branch = "work"
        world.state.tasks[0].mr = .init(iid: 7, title: "Work", url: "https://git.example/shop/web/-/merge_requests/7")
        world.state.updateSignalTask(id) { $0.doneMatched = false }
        let h = try SignalHarness(world)
        var ports = OperatorPorts.scratch()
        ports.git = FixedHeadGit()
        defer { h.cleanUp(); try? FileManager.default.removeItem(at: ports.home) }

        let unauthorized = Mutex(true)
        let stub = StubSession { request in
            if unauthorized.withLock({ $0 }) { return (401, Data()) }
            let path = request.url!.path
            if path.hasSuffix("approvals") { return (200, Data(#"{"approved_by":[{"user":{"username":"alex"}}]}"#.utf8)) }
            if path.hasSuffix("discussions") { return (200, Data("[]".utf8)) }
            return (200, Data(#"{"iid":7,"title":"Work","source_branch":"work","target_branch":"main","web_url":"https://git.example/shop/web/-/merge_requests/7","state":"opened","sha":"aabbcc","head_pipeline":{"status":"running"},"detailed_merge_status":"ci_still_running"}"#.utf8))
        }
        let links = SignalConnections(gitLab: GitLabConfig(hostURL: URL(string: "https://git.example")!, token: "fake"), session: stub.session)
        let controller = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace),
            work: WorkInFlight(), ports: ports, daemon: { nil }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        controller.readConnections = { links }
        controller.host.remote = { _, _ in "git@git.example:shop/web.git" }
        controller.sourceRegistrations = { _ in [] }
        controller.tabsKnown = true

        controller.start(); defer { controller.stop() }
        await ports.work.settled()
        #expect(controller.watch.mergeWait(for: id)?.blocker == .hostRead)
        #expect(controller.watch.mergeWait(for: id)?.nextRetryAt != nil)

        // Token repaired in Settings › Integrations -> posts IntegrationSettingsModel.didSave and reconciles immediately.
        unauthorized.withLock { $0 = false }
        NotificationCenter.default.post(name: IntegrationSettingsModel.didSave, object: ports.preferences)
        await ports.work.settled()
        #expect(controller.watch.mergeWait(for: id)?.blocker == .checks)
    }

    /// Tasks with automatic merging disabled keep per-pass Done polling without read backoff, so a transient read
    /// failure cannot cause a short-lived Done edge to be skipped on the next pass.
    @Test func failingHostReadDoesNotBackOffNonMergingDonePolling() async throws {
        var world = SignalWorld(); let signal = world.signal(merges: false), id = world.workingTask(signal: signal)
        world.state.updateSignalTask(id) { $0.doneMatched = false; $0.phase = .watching }
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let fails = FixtureValue(true), reads = FixtureValue(0)
        let runner = stages(h, at: world.now)
        let then = ThenRunner(workspace: h.workspace, journal: h.journal, stages: runner, now: { world.now }, ports: .init(
            workerIsWorking: { _ in false }, archive: { _, _ in }, remove: { _, _ in }))
        let watch = RequestWatch(workspace: h.workspace, stages: runner, then: then, ports: .init(
            workerIsWorking: { _ in false },
            read: { _ in
                reads.value += 1
                if fails.value { throw ActionUnavailable("HTTP 503") }
                return done(true)
            },
            oracleMerge: { _, _ in .vetoed("unused") },
            merge: { _, _, _ in .blocked("unused") }), now: { world.now })

        await watch.pass()
        #expect(reads.value == 1 && h.workspace.state.task(id: id)?.signalTask?.phase == .watching)

        // Very next pass at the same clock still reads and observes the Done edge immediately.
        fails.value = false
        await watch.pass()
        #expect(reads.value == 2 && h.workspace.state.task(id: id)?.signalTask?.phase == .done)
    }
}
