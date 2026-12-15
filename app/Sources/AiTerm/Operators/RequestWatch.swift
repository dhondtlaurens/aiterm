import Foundation
import AiTermCore

/// Reads each task's Done trigger and merge request once per observation pass, except for the explicit checks around a
/// merge. Done is an edge: the Done query matching where it did not at the last complete read, or the merge request
/// merged or closed. Unreadable facts never finish a stage. The host, not a successful merge RPC, confirms a merge.
/// A merge AiTerm made itself does not end the stage: its worker is told once and carries on until the Done query.
@MainActor final class RequestWatch {
    /// What the Oracle merge check answered, preserving the concrete reason for observability and retry backoff.
    enum OracleMergeResult: Equatable, Sendable {
        case agreed
        case vetoed(String)
        case off
        case timedOut(String)
        case failed(String)
        case unclear(String)
        case retry
    }

    /// Which external event requested resetting merge retry backoff.
    enum RecoveryTrigger {
        /// Network connectivity returned: clears only host/network blockers, not local Oracle timeouts or policy holds.
        case network
        /// System woke from sleep or Operator resumed: clears transient blockers including interrupted Oracle checks.
        case wake
        /// Settings saved: clears every retry backoff (including Oracle-off and Oracle-veto holds).
        case settings
    }

    struct Snapshot: Equatable, Sendable {
        var reference: SignalRequestRef?
        var facts: DoneCheck.Facts
        var head: String?, localHead: String?
        var approvals: Bool, greenChecks: Bool
        var link: MergeRequestRef? = nil
        /// The merge commit, when the host says the request merged and names it.
        var mergeCommit: String? = nil
        /// Whether the host itself would merge now (`MergeReadiness.ready`); `approvals` folds it in for `canMerge`.
        var hostReady = true
        /// Whether the host explicitly reported a `.blocked(why)` failure (as opposed to transient `.waiting(why)`).
        var hostBlocked = false
        /// The host's own reason when `hostReady` is false (`.blocked(why)` or `.waiting(why)`).
        var hostReason: String? = nil
        var canMerge: Bool {
            facts.hostReadComplete && approvals && greenChecks && facts.threadsResolved
                && head != nil && head == localHead && !facts.merged && !facts.closed
        }
        /// What of `canMerge` the request still lacks, for the waiting line.
        var mergeBlockers: [SignalWaitFacts.MergeBlocker] {
            // Approval as the request has it, not `approvals`, which also holds the host's readiness: running checks
            // must not read as an approval to come.
            let gates: [(Bool, SignalWaitFacts.MergeBlocker)] = [(facts.approved, .approval), (greenChecks, .checks), (facts.threadsResolved, .threads),
                                                                 (head != nil && head == localHead, .push)]
            let missing = gates.filter { !$0.0 }.map(\.1)
            // The host holding it back for a reason none of the others names: conflicts, a draft, its own rules.
            return missing.isEmpty && !hostReady ? [.host] : missing
        }
    }
    struct Ports {
        var workerIsWorking: @MainActor (UUID) -> Bool
        var read: @MainActor (TaskItem) async throws -> Snapshot
        /// Whether the Oracle agrees to merge the task now, or why it did not.
        var oracleMerge: @MainActor (TaskItem, Snapshot) async throws -> OracleMergeResult
        /// Merges at the snapshot's head and returns the host's answer. It calls `intend` after its own checks and
        /// with no await before the host call, so a failure it knows came first leaves no merge saved as AiTerm's.
        var merge: @MainActor (TaskItem, Snapshot, _ intend: @escaping @MainActor () throws -> Void) async throws -> MergeReadiness
        /// Types the carry-on line into the idle main worker, the stage going back to working, and saves the hand-back
        /// as done with the reply it waits for.
        var handBack: @MainActor (TaskItem, String) async throws -> Void = { _, _ in throw ActionUnavailable("No worker to tell.") }
        /// Whether the task still has its main worker tab.
        var hasWorker: @MainActor (TaskItem) -> Bool = { _ in true }
    }
    /// Separate per-task retry gate for expensive Oracle/merge attempts, preserved across transient host-read errors.
    private struct RetryGate: Equatable {
        var stage: Int
        var head: String?
        var attempts: Int
        var retryAt: Date
        var status: MergeWaitStatus
    }
    /// Per-task exponential backoff for repeated Phase-1 host-read failures.
    private struct ReadRetryGate: Equatable {
        var stage: Int
        var attempts: Int
        var retryAt: Date
    }
    /// A task ready for an Oracle+merge attempt, collected during Phase 1 so Phase 2 can run merges concurrently
    /// without stalling unrelated tasks' host reads, Done triggers, or hand-backs.
    private struct MergeCandidate: Sendable {
        var task: TaskItem
        var claim: SignalClaim
        var phase: TaskPhase
        var snapshot: Snapshot
        var before: Bool?
    }

    private let workspace: WorkspaceStore
    private let stages: StageRunner
    private let then: ThenRunner
    private let ports: Ports
    private let effects: OperatorInFlight
    /// Where the merge's Oracle veto and the merge show as the task's act.
    private let activity: OperatorActivityTracker
    private let now: () -> Date
    /// Runtime merge-wait status by task id: last attempt, actual blocker, error and next retry.
    private(set) var mergeWaits: [UUID: MergeWaitStatus] = [:]
    /// Active retry deadlines for merge/Oracle attempts, independent of transient host-read errors.
    private var retryGates: [UUID: RetryGate] = [:]
    /// Active retry deadlines for Phase-1 host reads that failed.
    private var readRetryGates: [UUID: ReadRetryGate] = [:]
    /// Per-task in-flight Oracle+merge tasks, detached from Phase 1 when `pass(awaitMerges: false)` is used.
    private var inFlightMerges: [UUID: Task<Void, Never>] = [:]
    /// Last logged diagnostic signature per task so repeated ticks do not spam identical activity entries.
    private var loggedIssue: [UUID: String] = [:]
    /// Spawns detached per-task merge work (wired to `OperatorPorts.work` by the controller so tests can settle it).
    var spawnMerge: (@escaping @MainActor () async -> Void) -> Task<Void, Never> = { Task(operation: $0) }
    var changed: (UUID, String) -> Void = { _, _ in }
    /// Called whenever `mergeWaits` changes so the sidebar and UI refresh promptly.
    var onStatusChanged: () -> Void = {}
    /// Called when a merge watch failure, refusal or Oracle veto is first observed or changes.
    var onEvent: (UUID, Bool, String, String) -> Void = { _, _, _, _ in }
    init(workspace: WorkspaceStore, stages: StageRunner, then: ThenRunner, ports: Ports, effects: OperatorInFlight = OperatorInFlight(),
         activity: OperatorActivityTracker = OperatorActivityTracker(), now: @escaping () -> Date = { Date() }) {
        self.workspace = workspace; self.stages = stages; self.then = then; self.ports = ports; self.effects = effects; self.activity = activity
        self.now = now
    }
    /// Cancels all detached per-task Oracle+merge tasks.
    func stop() {
        for task in inFlightMerges.values { task.cancel() }
        inFlightMerges.removeAll()
    }
    func mergeWait(for id: UUID) -> MergeWaitStatus? { mergeWaits[id] }
    /// Clears retry backoff for blockers matching `trigger`. Returns whether any task's backoff or wait status changed.
    @discardableResult func resetRetryBackoff(for trigger: RecoveryTrigger) -> Bool {
        func matches(_ status: MergeWaitStatus) -> Bool {
            switch trigger {
            case .network: status.clearsOnNetwork
            case .wake: status.clearsOnWake
            case .settings: true
            }
        }
        var updated = false
        var matched = false
        if !readRetryGates.isEmpty {
            readRetryGates.removeAll()
            updated = true; matched = true
        }
        for (id, gate) in retryGates where matches(gate.status) {
            retryGates.removeValue(forKey: id)
            updated = true; matched = true
        }
        for (id, status) in mergeWaits where matches(status) {
            matched = true
            if status.nextRetryAt != nil || status.attempts > 1 {
                var next = status
                next.nextRetryAt = nil
                next.attempts = min(status.attempts, 1)
                mergeWaits[id] = next
                updated = true
            }
        }
        if updated { onStatusChanged() }
        return matched
    }
    /// One pass over the working and watching tasks in two phases:
    /// 1. Fast host reads, `waitingOn` updates, Done checks and already-merged hand-backs for every eligible task.
    /// 2. Concurrent Oracle+merge attempts for ready tasks, so a slow Oracle never starves unrelated tasks.
    /// When `awaitMerges` is false, Phase 2 runs in per-task detached tasks tracked by `inFlightMerges` so later
    /// ticks can continue running Phase 1 for other tasks without waiting on a slow Oracle.
    func pass(awaitMerges: Bool = true) async {
        pruneMergeWaits()
        var cache: [String: Snapshot] = [:]
        var candidates: [MergeCandidate] = []
        let ids = workspace.state.tasks.filter { task in
            guard let record = task.signalTask else { return false }
            return Self.isRead(record.phase)
        }.map(\.id)
        for id in ids {
            guard let task = workspace.state.task(id: id), let claim = SignalClaim(task), claim.allows(in: workspace), let record = task.signalTask,
                  Self.isRead(record.phase),
                  inFlightMerges[id] == nil,
                  !ports.workerIsWorking(id), !effects.holds(id) else { continue }
            let phase = record.phase
            let signal = record.current.configuration
            let merges = signal.finish.mergesWhenReady && task.kind != .review
            let item = record.watchedRequest.flatMap { ItemRef.mergeRequest($0).identity } ?? record.current.item.identity ?? id.uuidString
            let key = item + "\n" + signal.done.source.rawValue + "\n" + signal.done.query
            let snapshot: Snapshot
            if let saved = cache[key] {
                snapshot = saved
                if merges { readRetryGates.removeValue(forKey: id) }
            } else {
                if merges, let readGate = readRetryGates[id], readGate.stage == record.stage, now() < readGate.retryAt {
                    continue
                }
                do {
                    let value = try await ports.read(task)
                    cache[key] = value
                    snapshot = value
                    if merges { readRetryGates.removeValue(forKey: id) }
                } catch {
                    Log.network.failed("Checking host status for task \(id)", error)
                    if merges, still(claim, in: phase) {
                        let readAttempts = (readRetryGates[id]?.stage == record.stage ? readRetryGates[id]!.attempts : 0) + 1
                        let readRetryAt = now().addingTimeInterval(MergeWaitStatus.retryBackOff(forAttempts: readAttempts))
                        readRetryGates[id] = ReadRetryGate(stage: record.stage, attempts: readAttempts, retryAt: readRetryAt)
                        let reason = OperationIssue.reason(of: error)
                        // Preserve any active Oracle/merge retry deadline (`updatesRetryGate: false`) while surfacing
                        // when the next bounded host-read retry will run.
                        let existingGate = retryGates[id]
                        recordWait(id: id, record: record, head: record.merge?.head ?? existingGate?.head ?? mergeWaits[id]?.head,
                                   outcome: .failed, blocker: .hostRead, blockers: record.waitingOn?.mergeBlockers ?? [],
                                   error: reason, backOff: .keepUntil(readRetryAt), updatesRetryGate: false)
                    }
                    continue
                }
            }
            // A message or choice can claim the task during the host read. Do not
            // consume a Done edge that StageRunner would refuse while it is held.
            guard still(claim, in: phase), !effects.holds(id), inFlightMerges[id] == nil else { continue }
            do {
                if let candidate = try await observe(snapshot, task: task, claim: claim, phase: phase, signal: signal) {
                    candidates.append(candidate)
                }
            } catch {
                Log.network.failed("Processing host check for task \(id)", error)
                if merges, let current = workspace.state.task(id: id)?.signalTask {
                    let reason = OperationIssue.reason(of: error)
                    recordWait(id: id, record: current, head: snapshot.head ?? current.merge?.head,
                               outcome: .failed, blocker: .mergeError, blockers: snapshot.mergeBlockers,
                               error: reason, backOff: .exponential)
                }
            }
        }
        guard !candidates.isEmpty else { return }
        if awaitMerges, candidates.count == 1 {
            let id = candidates[0].task.id
            guard inFlightMerges[id] == nil else { return }
            await runMergeCandidate(candidates[0])
            return
        }
        var launched: [Task<Void, Never>] = []
        for candidate in candidates {
            let id = candidate.task.id
            guard inFlightMerges[id] == nil else { continue }
            let mergeTask = spawnMerge { [weak self] in
                defer { self?.inFlightMerges.removeValue(forKey: id) }
                await self?.runMergeCandidate(candidate)
            }
            inFlightMerges[id] = mergeTask
            launched.append(mergeTask)
        }
        guard awaitMerges else { return }
        await withTaskCancellationHandler {
            for task in launched { await task.value }
        } onCancel: {
            for task in launched { task.cancel() }
        }
    }
    /// The phases a pass reads a task in, working and watching, and so the only ones a merge starts from.
    private static func isRead(_ phase: TaskPhase) -> Bool {
        if case .watching = phase { return true }
        return phase == .working
    }
    private func allowed(_ claim: SignalClaim) -> Bool {
        claim.allows(in: workspace) && !ports.workerIsWorking(claim.task)
    }
    /// `allowed`, with the stage still in `phase`, the phase this pass read it in.
    private func still(_ claim: SignalClaim, in phase: TaskPhase) -> Bool {
        allowed(claim) && workspace.state.task(id: claim.task)?.signalTask?.phase == phase
    }
    private func pruneMergeWaits() {
        var changed = false
        let tracked = Set(mergeWaits.keys).union(retryGates.keys).union(readRetryGates.keys)
        for id in tracked {
            let expectedStage = mergeWaits[id]?.stage ?? retryGates[id]?.stage ?? readRetryGates[id]?.stage
            guard let task = workspace.state.task(id: id), let record = task.signalTask,
                  Self.isRead(record.phase), record.current.configuration.finish.mergesWhenReady,
                  task.kind != .review, record.stage == expectedStage else {
                if mergeWaits.removeValue(forKey: id) != nil { changed = true }
                retryGates.removeValue(forKey: id)
                readRetryGates.removeValue(forKey: id)
                loggedIssue.removeValue(forKey: id)
                continue
            }
        }
        if changed { onStatusChanged() }
    }
    private enum RetryPolicy { case none, exponential, fixed(TimeInterval), keepUntil(Date) }
    private func recordWait(id: UUID, record: SignalTask, head: String?, outcome: MergeWaitStatus.Outcome,
                            blocker: MergeWaitStatus.Blocker, blockers: [SignalWaitFacts.MergeBlocker],
                            error: String?, backOff: RetryPolicy, updatesRetryGate: Bool = true) {
        let at = now()
        let previous = updatesRetryGate ? (retryGates[id]?.status ?? mergeWaits[id]) : mergeWaits[id]
        let sameContext = previous?.stage == record.stage && previous?.head == head && previous?.blocker == blocker
        let attempts: Int
        if outcome == .waitingOnGates {
            attempts = 1
        } else {
            attempts = sameContext ? (previous?.attempts ?? 0) + 1 : 1
        }
        let nextRetryAt: Date? = switch backOff {
        case .none: nil
        case .exponential: at.addingTimeInterval(MergeWaitStatus.retryBackOff(forAttempts: attempts))
        case .fixed(let seconds): at.addingTimeInterval(seconds)
        case .keepUntil(let date): date
        }
        let status = MergeWaitStatus(
            stage: record.stage,
            head: head,
            lastAttemptAt: at,
            attempts: attempts,
            outcome: outcome,
            blocker: blocker,
            blockers: blockers,
            error: error,
            nextRetryAt: nextRetryAt,
            mergePending: record.merge?.accepted == false,
            handBackOwed: record.merge?.handBackOwed == true
        )
        if updatesRetryGate {
            if let retryAt = nextRetryAt {
                retryGates[id] = RetryGate(stage: record.stage, head: head, attempts: attempts, retryAt: retryAt, status: status)
            } else {
                retryGates.removeValue(forKey: id)
            }
        }
        if mergeWaits[id] != status {
            mergeWaits[id] = status
            onStatusChanged()
        }
        if outcome != .waitingOnGates {
            let signature = "\(record.stage)|\(head ?? "")|\(blocker.rawValue)|\(error ?? "")"
            if loggedIssue[id] != signature {
                loggedIssue[id] = signature
                let detail = error ?? blocker.rawValue
                onEvent(id, outcome == .failed || outcome == .oracleUnavailable || outcome == .hostRefused || outcome == .oracleVetoed,
                        detail, "Merge wait (\(blocker.rawValue)): \(detail)")
            }
        } else {
            loggedIssue.removeValue(forKey: id)
        }
    }
    private func clearMergeWait(_ id: UUID) {
        loggedIssue.removeValue(forKey: id)
        retryGates.removeValue(forKey: id)
        readRetryGates.removeValue(forKey: id)
        if mergeWaits.removeValue(forKey: id) != nil {
            onStatusChanged()
        }
    }
    /// Errors from `ports.merge` that prove the host definitively rejected the request without merging it.
    private static func isDefiniteMergeRefusal(_ error: Error) -> Bool {
        switch error {
        case GitLabError.unauthorized, GitLabError.projectNotFound, GitLabError.noAPI, GitLabError.refused,
             GitLabError.badResponse(400), GitLabError.badResponse(429):
            return true
        case GitHubError.unauthorized, GitHubError.forbidden, GitHubError.repoNotFound, GitHubError.refused,
             GitHubError.badResponse(400), GitHubError.badResponse(429):
            return true
        default:
            return false
        }
    }
    /// Transport errors that occurred before any HTTP request bytes could reach the host (offline, DNS, refused TCP/TLS).
    private static func isDefinitePreConnectMergeError(_ error: Error) -> Bool {
        switch error {
        case GitLabError.unreachable, GitHubError.unreachable: return true
        default: return false
        }
    }
    /// Phase 1: apply the host read, settle Done or already-merged hand-back immediately, or return a `MergeCandidate`
    /// when this task is ready to run an Oracle+merge attempt in Phase 2.
    private func observe(_ snapshot: Snapshot, task: TaskItem, claim: SignalClaim, phase: TaskPhase, signal: Signal) async throws -> MergeCandidate? {
        // A review task never merges.
        let merges = signal.finish.mergesWhenReady && task.kind != .review
        let before = task.signalTask?.doneMatched
        workspace.mutate { state in
            state.updateSignalItem(task.id) { task in
                if let reference = snapshot.reference { task.signalTask?.watchedRequest = reference }
                if let link = snapshot.link { task.mr = link }
                if task.signalTask?.doneMatched != snapshot.facts.doneMatches { task.signalTask?.doneMatched = snapshot.facts.doneMatches }
                // Clear a stale unconfirmed merge intent once the branch moved past that commit or switched requests while still open.
                if merges, !snapshot.facts.merged, let pending = task.signalTask?.merge, !pending.accepted,
                   (snapshot.head.map { pending.head != $0 } == true || snapshot.reference.map { pending.request != $0 } == true) {
                    task.signalTask?.merge = nil
                }
                // While merge when ready holds the task, its line names what the merge lacks.
                let blockers = merges && snapshot.facts.hostReadComplete && !snapshot.facts.merged ? snapshot.mergeBlockers : nil
                let next = blockers.map { SignalWaitFacts(mergeBlockers: $0) }
                if task.signalTask?.waitingOn != next { task.signalTask?.waitingOn = next }
            }
        }
        guard let currentRecord = workspace.state.task(id: task.id)?.signalTask else { return nil }
        if merges, !snapshot.facts.merged, !snapshot.facts.closed {
            // Never merge a request twice: once a merge was submitted for this request and head (whether accepted or
            // still awaiting host confirmation), keep polling host reads to settle and hand back without re-submitting,
            // while still surfacing any live host refusal/failure reported on subsequent reads.
            if let pending = currentRecord.merge {
                let existing = mergeWaits[task.id]
                let head = snapshot.head ?? pending.head
                let liveBlockers = snapshot.facts.hostReadComplete ? snapshot.mergeBlockers : []
                let liveReason = snapshot.hostReason?.trimmingCharacters(in: .whitespacesAndNewlines)
                let outcome: MergeWaitStatus.Outcome
                let blocker: MergeWaitStatus.Blocker
                let detail: String
                if pending.accepted {
                    outcome = .hostWaiting
                    blocker = .mergeWaiting
                    detail = "Merge was accepted by the host; waiting for host confirmation."
                } else if snapshot.facts.hostReadComplete, snapshot.hostBlocked {
                    // The host explicitly reported the open request is blocked (e.g. GitLab `broken_status` with
                    // `merge_error` after an async `.waiting` attempt): the earlier merge failed and stopped, so clear
                    // the stale unconfirmed intent and allow recovery once the host returns to `mergeable`.
                    workspace.mutate { $0.updateSignalTask(task.id) { $0.merge = nil } }
                    workspace.flush()
                    let refreshed = workspace.state.task(id: task.id)?.signalTask ?? currentRecord
                    let reason = (liveReason?.isEmpty == false ? liveReason! : nil) ?? "The host blocked the merge."
                    recordWait(id: task.id, record: refreshed, head: head,
                               outcome: .hostRefused, blocker: .mergeRefused, blockers: liveBlockers,
                               error: reason, backOff: .exponential)
                    return nil
                } else if snapshot.facts.hostReadComplete, !snapshot.hostReady, let liveReason, !liveReason.isEmpty {
                    outcome = .hostWaiting
                    blocker = .mergeWaiting
                    detail = liveReason
                } else if existing?.head == head,
                          existing?.blocker == .mergeWaiting || existing?.blocker == .mergeError || existing?.blocker == .mergeRefused,
                          let prior = existing?.error, !prior.isEmpty {
                    outcome = .hostWaiting
                    blocker = .mergeWaiting
                    detail = prior
                } else {
                    outcome = .hostWaiting
                    blocker = .mergeWaiting
                    detail = "Merge was submitted to the host; waiting for host confirmation."
                }
                recordWait(id: task.id, record: currentRecord, head: head,
                           outcome: outcome, blocker: blocker, blockers: pending.accepted ? [] : liveBlockers,
                           error: detail, backOff: .none)
                return nil
            }
            guard snapshot.canMerge else {
                if snapshot.facts.hostReadComplete {
                    let blockers = snapshot.mergeBlockers
                    let primary = blockers.first.map(MergeWaitStatus.Blocker.init) ?? .host
                    let reason = snapshot.hostReady ? nil : snapshot.hostReason
                    recordWait(id: task.id, record: currentRecord, head: snapshot.head, outcome: .waitingOnGates,
                               blocker: primary, blockers: blockers, error: reason, backOff: .none)
                } else {
                    // Clean host read with no merge request opened yet: clear any stale `.hostRead` error.
                    clearMergeWait(task.id)
                }
                return nil
            }
            if workspace.state.operatorSession?.lifecycle.isChanging == true {
                recordWait(id: task.id, record: currentRecord, head: snapshot.head, outcome: .deferred,
                           blocker: .sessionChanging, blockers: [],
                           error: "Waiting for the Operator session to finish renewing.", backOff: .none,
                           updatesRetryGate: false)
                return nil
            }
            // Bounded backoff: preserve retry gate across transient host-read errors and restore its status once reads recover.
            if let gate = retryGates[task.id], gate.stage == currentRecord.stage,
               gate.head == snapshot.head, now() < gate.retryAt {
                if mergeWaits[task.id] != gate.status {
                    mergeWaits[task.id] = gate.status
                    onStatusChanged()
                }
                return nil
            }
            return MergeCandidate(task: task, claim: claim, phase: phase, snapshot: snapshot, before: before)
        }
        try await finishObserved(snapshot, task: task, claim: claim, merges: merges, before: before)
        return nil
    }
    /// Phase 2: execute one ready task's Oracle check, host merge, confirming read, and post-merge hand-back.
    private func runMergeCandidate(_ candidate: MergeCandidate) async {
        let task = candidate.task, claim = candidate.claim, phase = candidate.phase, snapshot = candidate.snapshot
        do {
            // The merge goes on only while the stage is still in the phase the pass read it in: a block stops it.
            guard still(claim, in: phase), effects.claim(task.id) else { return }
            let mergedSnapshot: Snapshot? = try await {
                defer { effects.release(task.id) }
                let generation = workspace.state.operatorSession?.generation
                let merging = { [self] in still(claim, in: phase) }
                var oracleOutcome: OracleMergeResult?
                let agreed: Snapshot? = try await activity.acting(task: task.id, act: "consulting the Oracle") { [snapshot] in
                    let verdict = try await ports.oracleMerge(task, snapshot)
                    oracleOutcome = verdict
                    guard case .agreed = verdict, merging(),
                          workspace.state.operatorSession?.generation == generation else { return nil }
                    let verified = try await ports.read(task)
                    guard merging() else { return nil }
                    guard verified.canMerge, verified.head == snapshot.head, verified.reference == snapshot.reference else {
                        if let record = workspace.state.task(id: task.id)?.signalTask {
                            if verified.facts.hostReadComplete && !verified.facts.merged {
                                let blockers = verified.mergeBlockers
                                workspace.mutate { $0.updateSignalTask(task.id) { $0.waitingOn = SignalWaitFacts(mergeBlockers: blockers) } }
                                if !blockers.isEmpty {
                                    let primary = MergeWaitStatus.Blocker(blockers[0])
                                    recordWait(id: task.id, record: record, head: verified.head, outcome: .waitingOnGates,
                                               blocker: primary, blockers: blockers, error: verified.hostReady ? nil : verified.hostReason,
                                               backOff: .none)
                                } else {
                                    recordWait(id: task.id, record: record, head: verified.head, outcome: .deferred,
                                               blocker: .changedBeforeMerge, blockers: [],
                                               error: "The request head or reference changed during Oracle review.", backOff: .none)
                                }
                            } else if !verified.facts.merged {
                                recordWait(id: task.id, record: record, head: verified.head, outcome: .deferred,
                                           blocker: .changedBeforeMerge, blockers: [],
                                           error: "The request changed during Oracle review.", backOff: .none)
                            }
                        }
                        return nil
                    }
                    return verified
                }
                if agreed == nil {
                    if let verdict = oracleOutcome, let record = workspace.state.task(id: task.id)?.signalTask, merging() {
                        switch verdict {
                        case .agreed:
                            break
                        case .vetoed(let reason):
                            Log.network.log(level: .info, "Oracle vetoed automatic merge for task \(task.id, privacy: .public): \(reason, privacy: .public)")
                            recordWait(id: task.id, record: record, head: snapshot.head, outcome: .oracleVetoed,
                                       blocker: .oracleVeto, blockers: [], error: reason, backOff: .exponential)
                        case .off:
                            recordWait(id: task.id, record: record, head: snapshot.head, outcome: .oracleUnavailable,
                                       blocker: .oracleOff, blockers: [],
                                       error: "The Oracle is off. Turn it on in Settings › Operator to allow automatic merges.",
                                       backOff: .fixed(MergeWaitStatus.oracleOffBackOff))
                        case .timedOut(let reason):
                            Log.network.log(level: .error, "Oracle timed out judging automatic merge for task \(task.id, privacy: .public): \(reason, privacy: .public)")
                            recordWait(id: task.id, record: record, head: snapshot.head, outcome: .oracleUnavailable,
                                       blocker: .oracleTimeout, blockers: [], error: reason, backOff: .exponential)
                        case .failed(let reason):
                            Log.network.log(level: .error, "Oracle failed judging automatic merge for task \(task.id, privacy: .public): \(reason, privacy: .public)")
                            recordWait(id: task.id, record: record, head: snapshot.head, outcome: .oracleUnavailable,
                                       blocker: .oracleFailed, blockers: [], error: reason, backOff: .exponential)
                        case .unclear(let reason):
                            Log.network.log(level: .error, "Oracle gave unclear merge verdict for task \(task.id, privacy: .public): \(reason, privacy: .public)")
                            recordWait(id: task.id, record: record, head: snapshot.head, outcome: .oracleUnavailable,
                                       blocker: .oracleUnclear, blockers: [], error: reason, backOff: .exponential)
                        case .retry:
                            recordWait(id: task.id, record: record, head: snapshot.head, outcome: .deferred,
                                       blocker: .oracleRetry, blockers: [],
                                       error: "Oracle settings changed during review; retrying.", backOff: .none)
                        }
                    }
                    return nil
                }
                guard let verified = agreed else { return nil }
                guard workspace.state.task(id: task.id)?.signalTask?.merge == nil else { return nil }
                return await activity.acting(task: task.id, act: "merging it") {
                    let answer: MergeReadiness
                    do {
                        answer = try await ports.merge(task, verified) { [self] in
                            guard merging(), let reference = verified.reference, let head = verified.head,
                                  workspace.state.task(id: task.id)?.signalTask?.merge == nil else {
                                throw ActionUnavailable("The task changed before merging.")
                            }
                            workspace.mutate { $0.updateSignalTask(task.id) { $0.merge = SignalMerge(request: reference, head: head) } }
                            guard workspace.flush() else {
                                workspace.mutate { $0.updateSignalTask(task.id) { $0.merge = nil } }
                                throw ActionUnavailable("The merge intent couldn’t be saved.")
                            }
                        }
                    } catch {
                        Log.network.failed("Merging request for task \(task.id)", error)
                        let definiteRefusal = Self.isDefiniteMergeRefusal(error)
                        let preConnectFailure = Self.isDefinitePreConnectMergeError(error)
                        if definiteRefusal || preConnectFailure {
                            workspace.mutate { $0.updateSignalTask(task.id) { $0.merge = nil } }
                            workspace.flush()
                        }
                        if let record = workspace.state.task(id: task.id)?.signalTask, merging() {
                            recordWait(id: task.id, record: record, head: verified.head,
                                       outcome: definiteRefusal ? .hostRefused : .failed,
                                       blocker: definiteRefusal ? .mergeRefused : .mergeError,
                                       blockers: [], error: OperationIssue.reason(of: error),
                                       backOff: .exponential)
                        }
                        return nil
                    }
                    settle(task.id, answer: answer)
                    guard merging() else { return nil }
                    switch answer {
                    case .blocked(let why):
                        if let record = workspace.state.task(id: task.id)?.signalTask {
                            Log.network.log(level: .error, "Host refused automatic merge for task \(task.id, privacy: .public): \(why, privacy: .public)")
                            recordWait(id: task.id, record: record, head: verified.head, outcome: .hostRefused,
                                       blocker: .mergeRefused, blockers: [], error: why, backOff: .exponential)
                        }
                        return nil
                    case .ready:
                        if let record = workspace.state.task(id: task.id)?.signalTask {
                            recordWait(id: task.id, record: record, head: verified.head, outcome: .failed,
                                       blocker: .mergeError, blockers: [], error: "The host did not merge the request.",
                                       backOff: .exponential)
                        }
                        return nil
                    case .waiting(let why):
                        do {
                            let confirmed = try await ports.read(task)
                            guard merging(), confirmed.reference == verified.reference else { return nil }
                            if confirmed.facts.merged { return confirmed }
                            if let record = workspace.state.task(id: task.id)?.signalTask {
                                recordWait(id: task.id, record: record, head: verified.head, outcome: .hostWaiting,
                                           blocker: .mergeWaiting, blockers: [], error: why, backOff: .none)
                            }
                            return nil
                        } catch {
                            Log.network.failed("Confirming async merge for task \(task.id)", error)
                            if let record = workspace.state.task(id: task.id)?.signalTask {
                                recordWait(id: task.id, record: record, head: verified.head, outcome: .hostWaiting,
                                           blocker: .mergeWaiting, blockers: [], error: OperationIssue.reason(of: error),
                                           backOff: .none)
                            }
                            return nil
                        }
                    case .merged:
                        do {
                            let confirmed = try await ports.read(task)
                            guard merging(), confirmed.reference == verified.reference else { return nil }
                            if !confirmed.facts.merged, let record = workspace.state.task(id: task.id)?.signalTask {
                                recordWait(id: task.id, record: record, head: verified.head, outcome: .hostWaiting,
                                           blocker: .mergeWaiting, blockers: [],
                                           error: "Merge was accepted by the host; waiting for host confirmation.", backOff: .none)
                            }
                            return confirmed
                        } catch {
                            Log.network.failed("Confirming merge for task \(task.id)", error)
                            if let record = workspace.state.task(id: task.id)?.signalTask {
                                recordWait(id: task.id, record: record, head: verified.head, outcome: .failed,
                                           blocker: .hostRead, blockers: [], error: OperationIssue.reason(of: error),
                                           backOff: .none, updatesRetryGate: false)
                            }
                            return nil
                        }
                    }
                }
            }()
            guard let mergedSnapshot else { return }
            try await finishObserved(mergedSnapshot, task: task, claim: claim, merges: true, before: candidate.before)
        } catch {
            Log.network.failed("Running automatic merge for task \(task.id)", error)
            if let current = workspace.state.task(id: task.id)?.signalTask {
                let reason = OperationIssue.reason(of: error)
                recordWait(id: task.id, record: current, head: snapshot.head ?? current.merge?.head,
                           outcome: .failed, blocker: .mergeError, blockers: snapshot.mergeBlockers,
                           error: reason, backOff: .exponential)
            }
        }
    }
    private func finishObserved(_ snapshot: Snapshot, task: TaskItem, claim: SignalClaim, merges: Bool, before: Bool?) async throws {
        // With merge when ready on, nothing finishes the stage before its merge request is merged, or closed for good.
        if merges, !snapshot.facts.merged, !snapshot.facts.closed { return }
        let ours = snapshot.facts.merged && workspace.state.task(id: task.id)?.signalTask?.merge?.merged(snapshot.reference, at: snapshot.head) == true
        if ours, workspace.state.task(id: task.id)?.signalTask?.merge?.handBackOwed == true {
            try await handBack(task.id, claim: claim, snapshot: snapshot)
            return
        }
        clearMergeWait(task.id)
        guard allowed(claim), DoneCheck.reached(snapshot.facts, before: before, mergedByAiTerm: ours) else { return }
        try await stages.finish(task.id, action: .finish)
        changed(task.id, "Its Done trigger was reached.")
        if claim.holds(in: workspace.state) { await then.apply(task.id) }
    }
    /// Saves what the host answered a merge: merged settles it as AiTerm's, a refusal clears it, and a merge the host
    /// has not finished leaves a later read to settle it.
    private func settle(_ id: UUID, answer: MergeReadiness) {
        workspace.mutate { $0.updateSignalTask(id) { record in
            switch answer {
            case .merged(let commit, _, _): record.merge?.accepted = true; if !commit.isEmpty { record.merge?.commit = commit }
            case .blocked, .ready: record.merge = nil
            case .waiting: break
            }
        } }
        workspace.flush()
    }
    /// Tells the worker AiTerm merged its request, once: the stage goes back to working and its Done query, read afresh
    /// from not matching, ends it after the worker's turn. With no worker left, the stage blocks; resuming it sends the
    /// line instead of the stage prompt.
    private func handBack(_ id: UUID, claim: SignalClaim, snapshot: Snapshot) async throws {
        // Held like the merge, so no stage result moves the stage on while the line is on its way.
        guard allowed(claim), effects.claim(id) else { return }
        defer { effects.release(id) }
        guard let task = workspace.state.task(id: id), task.signalTask?.merge?.handBackOwed == true else { return }
        workspace.mutate { $0.updateSignalTask(id) { record in
            record.merge?.accepted = true
            if record.merge?.commit == nil, let commit = snapshot.mergeCommit, !commit.isEmpty { record.merge?.commit = commit }
            record.doneMatched = false
            record.waitingOn = nil
        } }
        guard workspace.flush(), let current = workspace.state.task(id: id), let merge = current.signalTask?.merge, merge.handBackOwed else { return }
        guard ports.hasWorker(current) else {
            // A watching stage cannot block, so it goes back to work first: resuming it launches with the line.
            try workspace.mutate { state in
                try state.updateSignalItem(id) { task in
                    guard let record = task.signalTask else { return }
                    let working = try SignalTransitions.apply(.workRequested, to: record, at: now())
                    task.signalTask = try SignalTransitions.apply(.block(merge.workerGone), to: working, at: now())
                }
            }
            workspace.flush()
            clearMergeWait(id)
            changed(id, "AiTerm merged its request, but its worker is gone.")
            return
        }
        let line = merge.line
        do {
            try await ports.handBack(current, line)
            clearMergeWait(id)
            changed(id, "AiTerm merged its request and handed it back to its worker.")
        } catch {
            Log.network.failed("Handing merged request back to worker for task \(id)", error)
            if let record = workspace.state.task(id: id)?.signalTask {
                recordWait(id: id, record: record, head: snapshot.head ?? record.merge?.head, outcome: .failed,
                           blocker: .handBackError, blockers: [], error: OperationIssue.reason(of: error),
                           backOff: .none, updatesRetryGate: false)
            }
        }
    }
}
