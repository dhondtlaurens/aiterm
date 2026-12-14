import Foundation
import AiTermCore

/// Persist stage and launch intents before effects. A stage never reaches a worker mid-turn and
/// every await is followed by an ownership check, so Take Over, which removes the record, invalidates late completions.
@MainActor final class StageRunner {
    struct Ports {
        var workerIsWorking: @MainActor (UUID) -> Bool
        /// The task's worker checkout, saved on the task.
        var prepare: @MainActor (TaskItem, Signal) async throws -> TaskItem
        var launch: @MainActor (TaskItem, String) async throws -> String
        /// The archived task's worktree recreated and its row back in the sidebar.
        var restore: @MainActor (TaskItem) async throws -> TaskItem
        /// Whether the stage's Done query matches its item now: the baseline its done edge is read against.
        var doneMatches: @MainActor (TaskItem) async throws -> Bool = { _ in false }
    }
    private let workspace: WorkspaceStore
    private let journal: SignalJournal
    private let now: () -> Date
    private let ports: Ports
    private let effects: OperatorInFlight
    /// Where a launch shows as its task's act.
    private let activity: OperatorActivityTracker
    private var isStopped = false
    private var generation = UUID()
    /// A stage whose Done trigger could not be read waits until then before it is read again.
    private var heldUntil: [UUID: (stage: Int, until: Date)] = [:]
    /// How long a held launch waits before its Done trigger is read again: as long as a source's failed read.
    static let heldBackOff = SignalPoller.failureBackOff
    func start() { isStopped = false }
    func stop() { isStopped = true; generation = UUID() }
    var changed: (UUID, String) -> Void = { _, _ in }
    /// Starts a stage that `resume`, `choose` or `finish` left launching as a job of its own, so an Operator tool call
    /// that resumed it answers at once: its launch may wait for your pause (`PauseGate`) far longer than the
    /// Operator's request. Nil runs the launch inline.
    var launchSoon: (@MainActor (UUID) -> Void)?
    init(workspace: WorkspaceStore, journal: SignalJournal, now: @escaping () -> Date, ports: Ports,
         effects: OperatorInFlight = OperatorInFlight(), activity: OperatorActivityTracker = OperatorActivityTracker()) {
        self.workspace = workspace; self.journal = journal; self.now = now; self.ports = ports; self.effects = effects; self.activity = activity
    }
    /// Whether `id`'s worker is at work or another Operator effect holds the task.
    private func atWork(_ id: UUID) -> Bool { ports.workerIsWorking(id) || effects.holds(id) }
    /// Launches a launching stage, holding the task from its restore through its launch. A stage whose signal no longer
    /// matches its item is dropped instead, and the next pending stage launches in its place.
    func run(_ id: UUID) async {
        while await launchOnce(id) {}
    }
    /// One launch attempt; whether a stale stage was dropped and the next one is launching.
    private func launchOnce(_ id: UUID) async -> Bool {
        guard !isStopped, !ports.workerIsWorking(id),
              let initial = workspace.state.signalItem(id: id), let claim = SignalClaim(initial), claim.allows(in: workspace),
              let record = initial.signalTask, record.phase == .launching, record.current.configuration.isRunnable,
              effects.claim(id) else { return false }
        let signal = record.current.configuration
        let launchGeneration = generation
        defer { effects.release(id) }
        do {
            // The row comes back to the sidebar with its worktree, even when the claim was lost meanwhile.
            if workspace.state.archived(id: id) != nil {
                _ = try await ports.restore(initial)
                guard holds(claim, generation: launchGeneration) else { return false }
            }
            guard holds(claim, generation: launchGeneration), !ports.workerIsWorking(id) else { return false }
            // A stale stage is dropped also while its Done trigger cannot be read, so it holds up nothing behind it.
            guard try await baseline(id, claim: claim, generation: launchGeneration) else {
                return holds(claim, generation: launchGeneration) && isStale(id) ? try await drop(id) : false
            }
            var stale = false
            let launched: String? = try await activity.acting(task: id, act: "starting its worker") {
                // Checked with the launch intent, with no await between, so a full read published meanwhile counts.
                if isStale(id) { stale = true; return nil }
                let attempt = LaunchAttempt(number: (record.launch?.number ?? 0) + 1, requestedAt: now(), workerPending: true)
                workspace.mutate { state in
                    state.updateSignalItem(id) { task in
                        task.firstPrompt = task.signalTask?.current.prompt ?? signal.work.prompt
                        task.signalTask?.launch = attempt
                    }
                }
                guard workspace.flush() else { return nil }
                try await journal.append(.ours("Starting stage \(record.stage) from \(signal.name)."), task: id)
                if let line = workspace.state.task(id: id)?.signalTask?.merge.flatMap({ $0.accepted && $0.handBackOwed ? $0.line : nil }) {
                    try await journal.append(.ours(line), task: id)
                }
                guard holds(claim, generation: launchGeneration), let before = workspace.state.task(id: id) else { return nil }
                // The checkout saves itself on the task, even once the claim is lost.
                if !before.hasCheckout { _ = try await ports.prepare(before, signal) }
                guard holds(claim, generation: launchGeneration), !ports.workerIsWorking(id), let task = workspace.state.task(id: id) else { return nil }
                // A stage AiTerm confirmed merged whose worker was gone resumes with the carry-on line, not its prompt again.
                let owed = task.signalTask?.merge.flatMap { $0.accepted && $0.handBackOwed ? $0.line : nil }
                let prompt = WorkerPrompt.worktreeLine(branch: task.branch) + "\n\n" + (owed ?? task.firstPrompt ?? signal.work.prompt)
                return try await ports.launch(task, prompt)
            }
            if stale { return try await drop(id) }
            guard let window = launched, holds(claim, generation: launchGeneration) else { return false }
            let at = now()
            try workspace.mutate { state in
                try state.updateSignalItem(id) { task in
                    guard let record = task.signalTask else { return }
                    task.signalTask = try SignalTransitions.apply(.workerStarted, to: record, at: at)
                    task.signalTask?.launch?.openedAt = at
                    task.windowId = window
                }
            }
            workspace.flush()
            changed(id, "Its stage started.")
            return false
        } catch is SignalWorkerIO.LaunchDeferred {
            // Clear `workerPending` while leaving `.launching` so `recoverLaunches()` does not mistake a busy
            // companion tab for an interrupted launch; the stage retries automatically once that work ends.
            workspace.mutate { $0.updateSignalTask(id) { if $0.launch?.openedAt == nil { $0.launch?.workerPending = false } } }
            workspace.flush()
            return false
        } catch {
            guard !isStopped, generation == launchGeneration, claim.allows(in: workspace),
                  let record = workspace.state.signalItem(id: id)?.signalTask,
                  let next = try? SignalTransitions.apply(.launchFailed(OperationIssue.reason(of: error)), to: record, at: now()) else { return false }
            workspace.mutate { $0.updateSignalTask(id) { $0 = next } }
            workspace.flush()
            changed(id, "Its worker could not start.")
            return false
        }
    }
    /// Whether the launching stage came after another, has never launched, and the latest full read of its signal no
    /// longer matched its item. No evidence, such as an incremental read alone, keeps it.
    private func isStale(_ id: UUID) -> Bool {
        let state = workspace.state
        guard let record = state.signalItem(id: id)?.signalTask, record.phase == .launching, record.launch == nil,
              record.previousStage != nil, let item = record.current.item.identity else { return false }
        return state.signalSeen.contains { $0.signal == record.current.signal && $0.item.identity == item && !$0.isMatching }
    }
    /// Drops the stale stage, the task going back to the stage before it, and journals it. Whether the next pending stage
    /// is now launching.
    private func drop(_ id: UUID) async throws -> Bool {
        guard let record = workspace.state.signalItem(id: id)?.signalTask else { return false }
        let next = try SignalTransitions.apply(.dropped, to: record, at: now())
        let name = workspace.state.signal(id: record.current.signal)?.name ?? record.current.configuration.name
        let earlier = record.previousStage?.agent
        workspace.mutate { state in
            state.updateSignalItem(id) { task in
                // The earlier stage's agent row comes back before any next stage sets its own.
                if let earlier { task.agent = earlier.agent; task.model = earlier.model; task.reasoning = earlier.reasoning }
                task.signalTask = next
                if next.phase == .launching { task.prepareLaunch(candidates: nil, at: now()) }
            }
        }
        guard workspace.flush() else { throw ActionUnavailable("The stage couldn’t be saved.") }
        try await journal.append(.ours("Dropped stage \(record.stage) from \(name): \(record.current.item.identity ?? "its item") no longer matches it."), task: id)
        changed(id, "A pending stage no longer matched its item and was dropped.")
        return workspace.state.signalItem(id: id)?.signalTask?.phase == .launching
    }
    /// Reads and saves the stage's Done baseline once per stage, before its launch intent. An unreadable trigger holds
    /// the launch, the stage still launching with the reason, until the back-off ends. Whether the launch goes on.
    private func baseline(_ id: UUID, claim: SignalClaim, generation expected: UUID) async throws -> Bool {
        guard let task = workspace.state.task(id: id), let record = task.signalTask else { return false }
        if record.doneMatched != nil { return true }
        if let held = heldUntil[id], held.stage == record.stage, now() < held.until { return false }
        let matches: Bool
        do { matches = try await ports.doneMatches(task) }
        catch {
            guard holds(claim, generation: expected) else { return false }
            heldUntil[id] = (record.stage, now().addingTimeInterval(Self.heldBackOff))
            let reason = "Its Done trigger could not be read: " + OperationIssue.reason(of: error)
            workspace.mutate { $0.updateSignalTask(id) { $0.blockedReason = reason } }
            workspace.flush()
            changed(id, "Its Done trigger could not be read.")
            return false
        }
        guard holds(claim, generation: expected) else { return false }
        heldUntil[id] = nil
        workspace.mutate { $0.updateSignalTask(id) { $0.doneMatched = matches; $0.blockedReason = nil } }
        guard workspace.flush() else { throw ActionUnavailable("The stage couldn’t be saved.") }
        return true
    }
    /// Resumes a blocked stage on its decided row and project. Changing either is a choice, made
    /// through `choose` after the Operator and the Oracle agree.
    func resume(_ id: UUID, project: UUID? = nil, agent: AgentChoice? = nil) async throws {
        if workspace.state.signalItem(id: id)?.signalTask?.phase == .choosing {
            throw ActionUnavailable("This stage waits for its agent choice. Use choose_agent.")
        }
        guard !atWork(id), !isStopped,
              let task = workspace.state.signalItem(id: id), let claim = SignalClaim(task), claim.allows(in: workspace), let record = task.signalTask,
              record.phase == .blocked, record.current.configuration.isRunnable else {
            throw ActionUnavailable("Only a blocked task of the Operator can be resumed.")
        }
        let signal = record.current.configuration
        let current = AgentChoice(agent: task.agent, model: task.model, reasoning: task.reasoning)
        if let project, project != task.projectId { throw ActionUnavailable("resume_task keeps the task's project. Use choose_agent to change it.") }
        if let agent, agent != current { throw ActionUnavailable("resume_task keeps the decided agent row. Use choose_agent to change it.") }
        guard signal.agents.contains(current), AgentCommand.workerAgents.contains(current.agent), !current.model.isEmpty else {
            throw ActionUnavailable("Its agent row is no longer permitted. Use choose_agent to choose one.")
        }
        let next = try SignalTransitions.apply(.resume, to: record, at: now())
        workspace.mutate { $0.updateSignalItem(id) { task in task.signalTask = next; task.signalTask?.candidateProjects = nil } }
        guard workspace.flush() else { throw ActionUnavailable("The resume intent couldn’t be saved.") }
        await launch(id)
    }
    /// Applies a decided row (or its weekly-usage switch) and project to a choosing stage, or to a
    /// blocked stage that resumes on a new row, journals the choice and starts the stage. The caller
    /// validated the choice.
    func choose(_ id: UUID, choice: AgentChoiceRecord) async throws {
        guard !atWork(id), !isStopped,
              let task = workspace.state.signalItem(id: id), let claim = SignalClaim(task), claim.allows(in: workspace), let record = task.signalTask,
              record.phase == .choosing || record.phase == .blocked, record.current.configuration.isRunnable else {
            throw ActionUnavailable("Only a choosing or blocked task of the Operator takes an agent choice.")
        }
        if let project = choice.project, project != task.projectId {
            guard workspace.state.project(id: project) != nil else { throw ActionUnavailable("That project is no longer in the sidebar.") }
            guard !task.hasCheckout else { throw ActionUnavailable("A task with a checkout cannot move repositories.") }
        }
        let next = try SignalTransitions.apply(record.phase == .choosing ? .chosen : .resume, to: record, at: now())
        workspace.mutate { $0.updateSignalItem(id) { task in
            task.signalTask = next; task.signalTask?.candidateProjects = nil; task.signalTask?.choice = choice
            if let project = choice.project { task.projectId = project }
            task.useAgentRow(choice.launchSwitch ?? choice.row)
        } }
        guard workspace.flush() else { throw ActionUnavailable("The agent choice couldn’t be saved.") }
        try await journal.append(.ours(choice.journalLine), task: id)
        if let row = choice.launchSwitch { try await journal.append(.ours(AgentChoiceRecord.switchLine(row)), task: id) }
        changed(id, "The Operator chose its agent.")
        await launch(id)
    }
    /// Checks whether `finish(_:action:)` can run right now without mutating workspace state, so callers can avoid
    /// journaling a stage result that will be refused because the worker or another Operator effect holds the task.
    /// Pass `ignoringClaim: true` when the caller itself already holds `effects.claim(id)`.
    func validateFinish(_ id: UUID, action: SignalAction, ignoringClaim: Bool = false) throws {
        guard !isStopped, let task = workspace.state.signalItem(id: id), let claim = SignalClaim(task), claim.allows(in: workspace), let record = task.signalTask else {
            throw ActionUnavailable("The task is no longer the Operator’s.")
        }
        let held = ignoringClaim ? false : effects.holds(id)
        guard !held else { throw SignalTransitionError.workerIsWorking }
        let busy = ports.workerIsWorking(id) || held
        _ = try SignalTransitions.apply(action, to: record, at: now(), workerIsWorking: busy)
    }
    /// Records a stage result. Any result, a block included, is refused while another Operator effect holds the task.
    func finish(_ id: UUID, action: SignalAction) async throws {
        guard !isStopped, let task = workspace.state.signalItem(id: id), let claim = SignalClaim(task), claim.allows(in: workspace), let record = task.signalTask else {
            throw ActionUnavailable("The task is no longer the Operator’s.")
        }
        guard !effects.holds(id) else { throw SignalTransitionError.workerIsWorking }
        let next = try SignalTransitions.apply(action, to: record, at: now(), workerIsWorking: atWork(id))
        workspace.mutate { state in
            state.updateSignalItem(id) { task in
                task.signalTask = next
                if next.phase == .launching { task.prepareLaunch(candidates: nil, at: now()) }
            }
        }
        guard workspace.flush() else { throw ActionUnavailable("The stage couldn’t be saved.") }
        try await journal.append(.ours("Stage \(record.stage) left working."), task: id)
        if workspace.state.signalItem(id: id)?.signalTask?.phase == .launching { await launch(id) }
        else if workspace.state.signalItem(id: id)?.signalTask?.phase == .choosing { changed(id, "The Operator chooses this stage's agent.") }
        else if workspace.state.signalItem(id: id)?.signalTask?.phase == .blocked { changed(id, "This stage cannot start.") }
    }
    private func launch(_ id: UUID) async {
        if let launchSoon { launchSoon(id) } else { await run(id) }
    }
    private func holds(_ claim: SignalClaim, generation expected: UUID) -> Bool {
        !isStopped && generation == expected && claim.allows(in: workspace)
            && workspace.state.signalItem(id: claim.task)?.signalTask?.phase == .launching
    }
}
