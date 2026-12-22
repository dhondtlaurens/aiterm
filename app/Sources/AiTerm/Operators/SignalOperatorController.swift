import Foundation
import Observation
import AiTermCore

/// The Operator, composed for AppController: it builds the Signal owners and the one Operator chat,
/// wires them, routes daemon events and Operator requests to them, and runs one ordered reconcile: the
/// Operator's tick, each minute and on the events that call it, whose steps each run when they are due.
@Observable @MainActor final class SignalOperatorController {
    let workspace: WorkspaceStore, live: LiveSessions, ports: OperatorPorts
    let daemon: @MainActor () -> (any DaemonCommands)?
    let frame: @MainActor () -> Frame
    let automatic: Bool
    let activity: OperatorActivityTracker
    /// The activity log and the Operator's issues.
    let log: ActivityWriter
    let native: SignalWorkerIO, host: SignalHostIO, journal: SignalJournal, poller: SignalPoller
    /// The tasks an Operator effect runs on, one effect per task, shared by every owner that acts on a task.
    let effects: OperatorInFlight
    var tabsKnown = false
    /// Each signal's failing source reads, the person's: an icon's issue and, at the third in a row, the banner.
    private(set) var readIssues = SignalReadIssues()
    /// Where a failing source's banner goes: the app's `Notices`, as a background report.
    struct ReadIssueBanner {
        /// The third failure in a row of a streak: shown, or held behind a question.
        var raise: @MainActor (OperationIssue) -> Void = { _ in }
        /// A later failure of a raised streak: the banner, if it is still up or held, says the newer error and retry time.
        var refresh: @MainActor (OperationIssue) -> Void = { _ in }
        /// A good read, or the signal no longer read: its banner goes, shown or held.
        var drop: @MainActor (UUID) -> Void = { _ in }
    }
    @ObservationIgnored var readIssueBanner = ReadIssueBanner()
    /// Where a persistent Operator wake failure's banner goes: the app's `Notices`, with actionable recovery buttons.
    struct WakeIssueBanner {
        /// The third wake failure in a row of a streak: shown, or held behind a question.
        var raise: @MainActor (OperationIssue) -> Void = { _ in }
        /// A later failure or worker-question count change: updates the banner if still shown or held.
        var refresh: @MainActor (OperationIssue) -> Void = { _ in }
        /// Wake recovered, acknowledged, retired or stopped: its banner goes, shown or held.
        var drop: @MainActor () -> Void = {}
    }
    @ObservationIgnored var wakeIssueBanner = WakeIssueBanner()
    @ObservationIgnored private var wakeBannerRaised = false
    /// Temporary banner override set by manual Retry Wake (waiting for `TYPING_QUIET` or live blocker reason)
    /// so intermediate `changed()` refreshes do not overwrite it with an older minute-tick error.
    @ObservationIgnored private var wakeBannerOverride: String?
    /// Delayed follow-up wake retry scheduled when a manual Retry Wake hits `TYPING_QUIET` (e.g. right after Ctrl-U).
    @ObservationIgnored private var retryQuietTask: Task<Void, Never>?
    /// Wait before retrying after a manual Retry Wake hits `TYPING_QUIET` (daemon quiet window is 10s). Overridable in tests.
    @ObservationIgnored var retryQuietDelay: Duration = .milliseconds(10_500)
    /// The calendar the banner's retry time is said on.
    @ObservationIgnored var calendar: Calendar = .autoupdatingCurrent
    private(set) var profile = OperatorProfile(model: "", reasoning: nil)
    /// Current application issue preventing the Operator from working normally: an attention-level issue,
    /// then the session's own. Distinct from pending user decisions (`AppState.currentOperatorQuestions`).
    var statusIssue: String? {
        guard !isStopped else { return nil }
        return log.issues.attention?.sentence ?? chat.sessionIssue
    }
    /// Whether Operator wake delivery is currently blocked (a persistent wake failure or a session issue
    /// preventing the chat from taking wakes). Distinct from unrelated activity-log or reply failures.
    var wakeBlocked: Bool {
        guard !isStopped else { return false }
        return log.issues.current.contains(where: { ($0.source == .wake || $0.source == .session) && $0.needsYou }) || chat.sessionIssue != nil
    }
    /// Whether the person can trigger an immediate manual wake retry (from the wake banner or row menu).
    /// Requires the Operator's chat tab to be idle (`turnEnded`) so it is not offered mid-turn when a retry
    /// cannot deliver, and excludes an already-delivered wake waiting for `run_status` (`waker.awaitingAcknowledgement`).
    var canRetryWake: Bool {
        guard !isStopped, tabsKnown, workspace.state.operatorHasWork,
              workspace.state.operatorSession?.paused != true,
              chat.operatorTab()?.state.turnEnded == true else { return false }
        if case .pending = waker.state { return true }
        if waker.hasUncertainPaste { return true }
        if log.issues.current.contains(where: { $0.source == .wake }) { return true }
        return !waker.awaitingAcknowledgement && !unreferredWorkerQuestions().isEmpty
    }
    /// Detected confirmed worker questions whose `(task, tab)` does not yet have an active unapproved Operator
    /// worker-question referral. Filtering per tab (and excluding non-worker native decisions such as `.completion`
    /// and `.shell`) ensures neither a pending decision on a sibling tab nor a task-level completion decision hides
    /// an unanswered worker question, and excluding approved-once receipts keeps a worker waiting behind a blocked
    /// wake visible in the banner.
    func unreferredWorkerQuestions() -> [UUID: [String]] {
        let approved = userDecisions.available
        let nonWorkerDecisions = Set((workspace.state.operatorSession?.latestUserDecisions ?? [])
            .filter { $0.kind != .worker }.map(\.id))
        let active = workspace.state.currentOperatorQuestions.filter {
            !approved.contains($0.id) && !nonWorkerDecisions.contains($0.id)
        }
        var result: [UUID: [String]] = [:]
        for (taskId, entries) in native.detectedWorkerQuestions() {
            let unreferred = entries.compactMap { entry -> String? in
                let covered = active.contains { question in
                    question.task == taskId && (question.tab == nil || question.tab == entry.tab)
                }
                return covered ? nil : entry.text
            }
            if !unreferred.isEmpty { result[taskId] = unreferred }
        }
        return result
    }
    private func unreferredWorkerQuestionCount() -> Int {
        unreferredWorkerQuestions().values.reduce(0) { $0 + $1.count }
    }
    /// Immediately retries waking the Operator without waiting for the next minute tick.
    /// Never duplicates an already-delivered wake awaiting `run_status`. When a recent keystroke
    /// (such as Ctrl-U clearing a draft) triggers `TYPING_QUIET`, schedules an automatic follow-up
    /// retry once the quiet window passes and updates the banner immediately.
    func retryWake() async {
        guard !isStopped, tabsKnown, workspace.state.operatorHasWork,
              workspace.state.operatorSession?.paused != true else { return }
        let hasWakeIssue = log.issues.current.contains(where: { $0.source == .wake })
        if waker.state == .none {
            // Never manufacture a duplicate wake while an already-delivered wake awaits `run_status`.
            guard !waker.awaitingAcknowledgement || hasWakeIssue else { return }
            if let taskId = unreferredWorkerQuestions().keys.first {
                waker.wake(.workerEnded, id: taskId)
            } else if waker.hasUncertainPaste || hasWakeIssue, let sessionId = workspace.state.operatorSession?.id {
                waker.wake(.sessionRecovered, id: sessionId)
            } else {
                return
            }
        }
        retryQuietTask?.cancel(); retryQuietTask = nil
        let outcome = await waker.retryNow()
        switch outcome {
        case .delivered:
            wakeBannerOverride = nil
        case .waitingForQuiet:
            wakeBannerOverride = "Waiting a few seconds after your recent keystrokes in the Operator's chat, then retrying the wake automatically."
            let delay = retryQuietDelay
            retryQuietTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, !self.isStopped,
                      self.workspace.state.operatorSession?.paused != true else { return }
                self.retryQuietTask = nil
                await self.retryWake()
            }
        case .blocked(let reason):
            if wakeBannerRaised || log.issues.current.contains(where: { $0.source == .wake && $0.needsYou }) {
                wakeBannerOverride = reason
            } else {
                wakeBannerOverride = nil
            }
        case .unavailable:
            wakeBannerOverride = nil
        }
        changed()
    }
    private func acknowledgeWake() {
        retryQuietTask?.cancel(); retryQuietTask = nil
        wakeBannerOverride = nil
        waker.acknowledge()
        syncWakeBanner()
    }
    private func syncWakeBanner() {
        guard !isStopped, workspace.state.operatorSession?.paused != true else {
            if wakeBannerRaised {
                wakeBannerRaised = false
                wakeIssueBanner.drop()
            }
            return
        }
        let reason = wakeBannerOverride
            ?? log.issues.current.first(where: { $0.source == .wake && $0.needsYou })?.text
        guard let reason else {
            if wakeBannerRaised {
                wakeBannerRaised = false
                wakeIssueBanner.drop()
            }
            return
        }
        let banner = OperationIssue.operatorWake(reason: reason,
                                                 waitingWorkerQuestions: unreferredWorkerQuestionCount(),
                                                 canRetry: canRetryWake)
        if !wakeBannerRaised {
            wakeBannerRaised = true
            wakeIssueBanner.raise(banner)
        } else {
            wakeIssueBanner.refresh(banner)
        }
    }
    @ObservationIgnored private(set) var isStopped = true
    /// How many times the accounts were saved since launch: what was read with the ones before is out of date.
    private(set) var connectionChanges = 0
    /// Told after each: the forms open beside Settings read with them too.
    @ObservationIgnored var connectionsChanged: @MainActor () -> Void = {}
    @ObservationIgnored var readConnections: @Sendable () -> SignalConnections = { SignalConnections() }
    @ObservationIgnored var sourceRegistrations: (@MainActor ([Signal]) async -> [SignalPoller.Registration])?
    @ObservationIgnored var archive: @MainActor (TaskItem, @escaping @MainActor () -> Bool) async throws -> Void = { _, _ in throw ActionUnavailable("Archive is unavailable.") }
    @ObservationIgnored var remove: @MainActor (TaskItem, @escaping @MainActor () -> Bool) async throws -> Void = { _, _ in throw ActionUnavailable("Remove is unavailable.") }
    /// An archived task's worktree recreated and its row back in the sidebar: the app's restore.
    @ObservationIgnored var restore: @MainActor (UUID) async throws -> TaskItem = { _ in throw ActionUnavailable("Restore is unavailable.") }
    /// A task's worker checkout, saved on the task, refused once the second argument says no: the app's.
    @ObservationIgnored var checkout: @MainActor (TaskItem, @escaping @MainActor () -> Bool) async throws -> TaskItem = { _, _ in throw ActionUnavailable("Checkout is unavailable.") }
    @ObservationIgnored private var loop: PollLoop?
    @ObservationIgnored private var configuration = UUID()
    @ObservationIgnored private var lastSignals: [Signal] = []
    @ObservationIgnored private var registrationKeys: [String] = []
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var reconciling = false
    /// A wake raised while a reconcile ran: one more attempt when it ends, in case it came after that pass's delivery.
    @ObservationIgnored private var deliverAfterReconcile = false
    /// A worker turn-end or settled report observed while a reconcile ran: run one more reconcile when it ends.
    @ObservationIgnored private var reconcileAfterReconcile = false
    /// Debounced worker-edge reconcile timer (not tracked in `ports.work`, like `toolsDeadline`, when sleeping).
    @ObservationIgnored private var workerEdgeTask: Task<Void, Never>?
    /// Whether the Operator's chat tab had ended its turn at the last session event: a pending wake goes out on the edge.
    @ObservationIgnored private var operatorTurnEnded = false
    @ObservationIgnored private var hostDue = Date.distantPast
    /// The host watch's pass still running; the next starts only once it ended.
    @ObservationIgnored private var hostPass: Task<Void, Never>?
    @ObservationIgnored private var projectWatchDue = Date.distantPast
    /// The project signals' Done watch pass still running; the next starts only once it ended.
    @ObservationIgnored private var projectWatchPass: Task<Void, Never>?
    @ObservationIgnored private var settingsDue = Date.distantPast
    @ObservationIgnored private var hooks: [() -> Void] = []
    @ObservationIgnored private var savedObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var integrationsObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var stopNetworkWatch: (@MainActor () -> Void)?
    @ObservationIgnored private var stopWakeWatch: (@MainActor () -> Void)?
    @ObservationIgnored private var lastNote: OperatorNote?
    @ObservationIgnored lazy var oracle: OracleConsult = makeOracle()
    private func makeOracle() -> OracleConsult {
        OracleConsult(workspace: workspace, folder: OperatorLaunch.folder(home: ports.home), activity: activity, now: ports.now, ports: .init(
            settings: { [weak self] in
                self?.oracleSettings ?? .init(oracle: OracleSetting(isOn: false, agent: OracleSetting.standard.agent, model: "", reasoning: nil), instructions: "", revision: 0)
            }, ask: { [weak self] setting, prompt in
                guard let self else { return .unanswered("The Operator stopped.") }
                return await self.ports.oracle.ask(setting, prompt: prompt, folder: OperatorLaunch.folder(home: self.ports.home),
                                                   projects: self.workspace.state.projects.map(\.path))
            }, running: { [weak self] in self?.isStopped == false }))
    }
    @ObservationIgnored lazy var chat: OperatorChat = OperatorChat(workspace: workspace, live: live, ports: ports, daemon: daemon, frame: frame,
        activity: activity, log: log, context: .init(running: { [weak self] in self?.isStopped == false },
            tabsKnown: { [weak self] in self?.tabsKnown == true },
            profile: { [weak self] in self?.profile ?? OperatorProfile(model: "", reasoning: nil) },
            wakeUnread: { [weak self] in self?.waker.unread == true },
            launching: { [weak self] generation, fresh in self?.launching(generation: generation, fresh: fresh) }))
    @ObservationIgnored lazy var waker: OperatorWaker = OperatorWaker(workspace: workspace, daemon: daemon, activity: activity, log: log,
        tab: { [weak self] in
            guard let self, let session = self.workspace.state.operatorSession,
                  session.launchPolicy == OperatorLaunch.userDecisionPolicy,
                  session.agent == self.profile.agent else { return nil }
            return self.chat.operatorTab()
        }, running: { [weak self] in self?.isStopped == false }, now: ports.now)
    /// Delivers a just-launched chat's pending wake once its tools had `OperatorTiming.toolsConnectWait` to connect.
    @ObservationIgnored private var toolsDeadline: Task<Void, Never>?
    @ObservationIgnored lazy var pause = SignalPauseSignaller(workspace: workspace, live: live, native: native,
        enabled: { [weak self] in self?.isStopped == false }, now: ports.now)
    @ObservationIgnored lazy var router = ItemRouter(workspace: workspace, now: ports.now,
        workerIsWorking: { [native, effects] id in native.busy(id) || effects.holds(id) })
    @ObservationIgnored lazy var scheduler: SignalScheduler = {
        let scheduler = SignalScheduler(workspace: workspace, router: router, now: ports.now)
        // A project signal's schedule runs whatever the Operator's pause; an Operator signal's waits for Resume.
        scheduler.canSchedule = { [weak self] signal in
            self.map { !$0.isStopped && (signal.isProject || $0.workspace.state.operatorSession?.paused != true) } ?? false
        }
        scheduler.pending = { [weak self] in self?.projectSignals.pendingRuns ?? [] }
        return scheduler
    }()
    /// A project signal's pick-ups, from the decided match to the task's first window. Its ports are the app's.
    @ObservationIgnored lazy var projectSignals: ProjectSignals = {
        let signals = ProjectSignals(workspace: workspace, live: live, work: ports.work, pause: ports.pause,
            now: ports.now, context: .init(running: { [weak self] in self?.isStopped == false },
                                           ready: { [weak self] in self.map { $0.tabsKnown && $0.daemon() != nil } ?? false }))
        signals.readDone = { [weak self] task, done, item in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            return try await self.doneFacts(task, done, item)
        }
        signals.notifications = ports.notifications
        return signals
    }()
    /// A project signal's Done read for a task, from the connected host.
    @ObservationIgnored lazy var doneFacts: @MainActor (TaskItem, SignalTrigger, ItemRef) async throws -> DoneCheck.Facts = { [host] task, done, item in
        try await host.doneFacts(for: task, done: done, item: item)
    }
    /// A project signal's Done edge and Then for the tasks it marked, whatever the Operator's pause.
    @ObservationIgnored lazy var projectWatch = ProjectSignalWatch(workspace: workspace, live: live, now: ports.now, ports: .init(
        facts: { [weak self] task, done, item in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            return try await self.doneFacts(task, done, item)
        }, archive: { [weak self] task, allowed in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            try await self.archive(task, allowed)
        }, remove: { [weak self] task, allowed in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            try await self.remove(task, allowed); await self.host.deleteMergedBranch(ofProjectTask: task)
        }, inputHeld: { [weak self] task in
            guard let self else { return true }
            return await ProjectSignalWatch.inputHeld(task, sessions: self.live.sessions, daemon: self.daemon())
        }))
    @ObservationIgnored lazy var stages = StageRunner(workspace: workspace, journal: journal, now: ports.now,
        ports: .init(workerIsWorking: native.busy, prepare: { [weak self] task, signal in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            return try await self.activity.during("preparing " + OperatorActivityTracker.name(task) + "’s worker") {
                let allowed: @MainActor () -> Bool = { [weak self] in self?.native.allows(task) == true }
                guard allowed() else { throw ActionUnavailable("The task changed hands or the Operator is paused.") }
                return try await self.checkout(task, allowed)
            }
        }, launch: { [weak self] task, prompt in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            // StageRunner launches with the carry-on line only when a confirmed merge owes a hand-back, so only then
            // does launching settle `handBackOwed`.
            return try await self.activity.during("starting " + OperatorActivityTracker.name(task) + "’s worker") {
                try await self.native.launch(task, prompt: prompt, saving: {
                    if $0.merge?.accepted == true { $0.merge?.handBackOwed = false }
                })
            }
        }, restore: { [weak self] task in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            return try await self.activity.during("restoring " + OperatorActivityTracker.name(task) + "’s checkout") {
                guard self.native.allows(task) else { throw ActionUnavailable("The task changed hands or the Operator is paused.") }
                return try await self.restore(task.id)
            }
        }, doneMatches: { [weak self] task in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            return try await self.activity.during("reading " + OperatorActivityTracker.name(task) + "’s Done trigger") { try await self.host.doneMatches(task) }
        }), effects: effects, activity: activity)
    @ObservationIgnored lazy var then = ThenRunner(workspace: workspace, journal: journal, stages: stages, now: ports.now,
        ports: .init(workerIsWorking: native.busy, archive: { [weak self] task, allowed in
            guard let self else { return }
            try await self.activity.during("archiving " + OperatorActivityTracker.name(task)) { try await self.archive(task, allowed) }
        }, remove: { [weak self] task, allowed in
            guard let self else { return }
            try await self.activity.during("removing " + OperatorActivityTracker.name(task)) {
                try await self.remove(task, allowed); await self.host.deleteMergedBranch(of: task)
            }
        }), effects: effects, activity: activity)
    @ObservationIgnored lazy var watch: RequestWatch = RequestWatch(workspace: workspace, stages: stages, then: then,
        ports: .init(workerIsWorking: native.busy, read: { [weak self] task in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            return try await self.activity.during("checking " + OperatorActivityTracker.name(task) + "’s completion") { try await self.host.read(task) }
        }, oracleMerge: { [weak self] task, snapshot in
            guard let self else { return .failed("The Operator stopped.") }
            let status = OperatorDigest(state: self.workspace.state, at: self.ports.now(), oracleOn: self.oracle.isOn,
                                        task: task.id, mergeWaits: self.watch.mergeWaits)
            switch await self.oracle.consult(.mergeVeto(head: snapshot.head, status: status), binding: .init(claim: SignalClaim(task))) {
            case .agreed: return .agreed
            case .critique(let reason, _, _), .person(let reason): return .vetoed(reason)
            case .unavailable(.off): return .off
            case .unavailable(.failed(let reason)):
                return reason.contains("didn’t answer within") || reason.localizedCaseInsensitiveContains("timed out")
                    ? .timedOut(reason) : .failed(reason)
            case .unavailable(.unclear(let reason)): return .unclear(reason)
            case .retry: return .retry
            }
        }, merge: { [weak self] task, snapshot, intend in
            guard let self else { throw ActionUnavailable("The Operator stopped.") }
            return try await self.activity.during("merging " + OperatorActivityTracker.name(task)) {
                try await self.host.merge(task, snapshot: snapshot, intend: intend)
            }
        }, handBack: { [weak self] task, line in
            guard let self, let claim = SignalClaim(task) else { throw ActionUnavailable("The Operator stopped.") }
            try await self.native.message(task, text: line, tab: "main", allowed: { [weak self] in
                guard let self else { return false }
                return !self.isStopped && claim.holds(in: self.workspace.state)
            }, saving: { $0.merge?.handBackOwed = false })
            try await self.journal.append(.ours(line), task: task.id)
        }, hasWorker: { [weak self] task in
            // Until iTerm2's tabs are known, a missing worker is no evidence it is gone.
            guard let self else { return true }
            return !self.tabsKnown || self.native.hasMainWorker(task)
        }), effects: effects, activity: activity, now: ports.now)
    @ObservationIgnored lazy var userDecisions = OperatorUserDecisions(workspace: workspace, now: ports.now, context: { [weak self] in
        guard let self else { return "stopped" }
        return OperatorUserDecisions.Candidate.key(["instructions": .string(self.currentInstructions),
            "oracle": (try? JSONValue(encoding: self.currentOracle)) ?? .null,
            "revision": .int(OperatorProfileStore.oracleRevision(self.ports.preferences))])
    }, binding: { [weak self] id, tab in
        guard let self else { return .absent }
        // Until iTerm2's tabs are known, a missing worker is no evidence; until its transcript is read, nor is a missing question.
        guard self.tabsKnown else { return .unknown }
        guard let record = self.workspace.state.task(id: id)?.signalTask else { return .absent }
        if let question = self.native.question(id, tab: tab) {
            return .bound(QuestionRounds.binding(task: id, stage: record.stage, ownership: record.ownership, question: question))
        }
        return self.native.questionUnread(id, tab: tab) ? .unknown : .absent
    })
    @ObservationIgnored lazy var decisionPanel = OperatorDecisionPanelPresenter(decisions: userDecisions)
    func reviewDecisions() { decisionPanel.show() }

    @ObservationIgnored lazy var questions = QuestionRounds(workspace: workspace, journal: journal, now: ports.now, oracle: oracle,
        ports: .init(question: native.question, deliver: { [weak self] task, question, text in
                guard let self, let claim = SignalClaim(task) else { throw ActionUnavailable("The Operator stopped.") }
                let scope = "worker:" + QuestionRounds.binding(task: task.id, stage: claim.stage, ownership: claim.ownership, question: question)
                try await self.native.message(task, text: text, tab: question.tab, allowed: {
                    !self.isStopped && claim.allows(in: self.workspace)
                        && self.native.stillAnswering(task.id, question: question)
                        && (!self.userDecisions.hasReferral(scope) || self.userDecisions.effectIsCurrent(scope: scope))
                })
            }), effects: effects, activity: activity, decisions: userDecisions)
    @ObservationIgnored lazy var choices = AgentChoiceRounds(workspace: workspace, now: ports.now, oracle: oracle, ports: .init(
        weeklyUsage: { [weak self] in self.map { SidebarModel.weeklyUsage($0.live.usage, now: $0.ports.now()) } ?? [:] },
        installedAgents: { [weak self] in self?.ports.installedAgents() ?? [] }), effects: effects, activity: activity)
    @ObservationIgnored lazy var tools: SignalOperatorToolHandler = makeTools()
    private func makeTools() -> SignalOperatorToolHandler {
        return SignalOperatorToolHandler(workspace: workspace, stages: stages, questions: questions, choices: choices,
        journal: journal, now: ports.now, ports: .init(oracleEnabled: { [weak self] in self?.oracle.isOn == true },
            workerQuestion: { [weak self] id, tab in self?.native.question(id, tab: tab) != nil },
            workerQuestionStatus: { [weak self] id, tab in self?.native.questionStatus(id, tab: tab) },
            read: { [weak self] task in
                guard let self else { throw ActionUnavailable("The Operator stopped.") }
                let workers = try await self.native.read(task)
                let source: JSONValue
                do { source = try await self.host.details(task) }
                catch { source = ["sourceError": .string(OperationIssue.reason(of: error))] }
                return ["workers": workers, "source": source]
            }, message: { [weak self] task, text, tab, allowed in
                guard let self else { throw ActionUnavailable("The Operator stopped.") }
                try await self.native.message(task, text: text, tab: tab, allowed: allowed)
            }, openTab: { [weak self] task, key, choice, prompt, why, allowed in
                guard let self else { throw ActionUnavailable("The Operator stopped.") }
                return try await self.native.openTab(task, key: key, choice: choice, prompt: prompt, why: why, allowed: allowed)
            }, jiraSearch: { [weak self] query in
                guard let self else { throw ActionUnavailable("The Operator stopped.") }
                let links = await self.connections()
                let read = try await links.reader(for: SignalTrigger(source: .jira, query: query)).poll(since: nil, full: true)
                guard read.complete else { throw IncompleteRead("Jira search") }
                return .array(read.items.map { ["title": .string($0.title), "description": $0.description.map(JSONValue.string) ?? .null,
                                               "item": (try? JSONValue(encoding: $0.item)) ?? .null] })
            }, consult: { [weak self] task, question in
                guard let self else { return .unavailable(.off) }
                return await self.oracle.consult(question, binding: .init(claim: task.flatMap(SignalClaim.init)))
            }, actionsAllowed: { [weak self] in
                self?.isStopped == false && self?.chat.versionCompatible == true
                    && self?.workspace.state.operatorSession?.launchPolicy == OperatorLaunch.userDecisionPolicy
            },
            sessions: { [weak self] in self?.live.sessions ?? [] }, instructions: { [weak self] in self?.currentInstructions }, usage: { [weak self] in self?.live.usage ?? .empty },
            installedAgents: { [weak self] in self?.ports.installedAgents() ?? [] },
            issues: { [weak self] in self?.log.issues.current ?? [] },
            wakeUnread: { [weak self] in self?.waker.unread == true }, acknowledgeWake: { [weak self] in self?.acknowledgeWake() },
            openRequest: { [weak self] task in try await self?.host.hasOpenRequest(task) ?? false },
            mergeWaits: { [weak self] in self?.watch.mergeWaits ?? [:] }), effects: effects)
    }
    @ObservationIgnored lazy var gate = SignalShellGate(workspace: workspace, folder: OperatorLaunch.folder(home: ports.home),
        now: ports.now, validate: { [weak self] request in
            guard let self, !self.isStopped else { throw ActionUnavailable("The Operator stopped.") }
            try self.tools.requireSession(request, mutating: true)
        }, consult: { [weak self] question in
            guard let self else { return .retry }
            guard self.currentOracle.isOn || OperatorProfileStore.saved(self.ports.preferences)?.oracle.isOn == false else {
                return .unavailable(.failed("Configure a reviewer or save Settings › Operator with the Oracle off to choose unchecked execution."))
            }
            return await self.oracle.consult(question, binding: .none)
        }, decisions: userDecisions)
    init(workspace: WorkspaceStore, live: LiveSessions, work: WorkInFlight, ports: OperatorPorts,
         daemon: @escaping @MainActor () -> (any DaemonCommands)?, frame: @escaping @MainActor () -> Frame, automatic: Bool = true) {
        self.workspace = workspace; self.live = live; self.ports = ports; self.daemon = daemon; self.frame = frame; self.automatic = automatic
        let activity = OperatorActivityTracker(); self.activity = activity
        let effects = OperatorInFlight(); self.effects = effects
        log = ActivityWriter(folder: OperatorLaunch.folder(home: ports.home), work: ports.work, now: ports.now, activity: activity)
        native = SignalWorkerIO(workspace: workspace, live: live, work: work, ports: ports, daemon: daemon, frame: frame, effects: effects)
        host = SignalHostIO(workspace: workspace, git: ports.git, connections: { SignalConnections() })
        journal = SignalJournal(workspace: workspace, folder: OperatorLaunch.folder(home: ports.home).appendingPathComponent("journals"), now: ports.now)
        poller = SignalPoller(work: ports.work, now: ports.now)
        poller.canPoll = { [weak self] in self.map { !$0.isStopped && $0.workspace.canChangeWorkspace } ?? false }
        poller.mayRead = { [weak self] id in self?.mayRead(id) ?? false }
        native.enabled = { [weak self] in self?.isStopped == false }
        native.additionalContext = { [weak self] task in try await self?.host.additionalContext(task) ?? "" }
        host.connections = { [weak self] in await self?.connections() ?? SignalConnections() }
        host.now = ports.now
        host.enabled = { [weak self] in self?.isStopped == false }
        native.onBlocked = { [weak self] id in self?.waker.wake(.taskBlocked, id: id) }
        native.onTurn = { [weak self] id in self?.waker.wake(.workerEnded, id: id) }
        native.onReportSettled = { [weak self] in self?.reconcileSoon(delay: .zero) }
        native.onWorkerEdge = { [weak self] in self?.reconcileSoon(delay: self?.ports.workerEdgeDelay ?? .zero) }
        native.onFlushRetry = { [weak self] in
            guard let self, self.ports.workerEdgeDelay > .zero else { return }
            self.reconcileSoon(delay: self.ports.workerEdgeDelay)
        }
        native.whilePausing = { [weak activity] words, wait in
            if let activity { await activity.during(words, wait) } else { await wait() }
        }
        activity.changed = { [weak self] in self?.reconcileIfIdle(); self?.changed() }
        log.enabled = { [weak self] in self?.isStopped == false }
        log.changed = { [weak self] in self?.changed() }
        chat.finished = { [weak self] in
            guard let self else { return }
            // These failures belonged to the retired chat. Other sources still clear only on
            // their own next success.
            self.log.succeed(.wake); self.log.succeed(.reply)
            self.activity.pulse()
        }
        router.claimed = { [weak self] in self?.projectSignals.claimed ?? [] }
        router.changed = { [weak self] id, event in
            guard let self else { return }
            self.log.record(tool: "signal_match", task: self.workspace.state.signalItem(id: id)?.id,
                            arguments: ["owner": .string(id.uuidString)], outcome: .ok, result: event, line: event)
            self.waker.wakeIfWaiting(id)
        }
        stages.launchSoon = { [weak self] id in self?.schedule { [weak self] in await self?.stages.run(id) } }
        stages.changed = { [weak self] id, _ in
            guard let self else { return }
            self.waker.wakeIfWaiting(id)
            self.changed()
        }
        watch.spawnMerge = { [weak self] body in
            self?.ports.work.start(body) ?? Task(operation: body)
        }
        watch.changed = { [weak self] _, _ in self?.activity.pulse() }
        watch.onStatusChanged = { [weak self] in self?.changed() }
        watch.onEvent = { [weak self] id, failed, detail, line in
            self?.log.record(tool: "merge_watch", task: id, arguments: ["task": .string(id.uuidString)],
                             outcome: failed ? .failed : .ok, result: detail, line: line)
        }
        // The Operator's own question and decision calls redraw: their reply told it already. Only the person's side of
        // a decision wakes it.
        questions.changed = { [weak self] in self?.changed() }
        userDecisions.changed = { [weak self] in self?.changed() }
        userDecisions.decided = { [weak self] in
            guard let self else { return }; self.waker.wake(.questionWaiting, id: self.workspace.state.operatorSession?.id ?? UUID()); self.changed()
        }
        waker.deliverSoon = { [weak self] in self?.deliverSoon() }
        operatorTurnEnded = chat.operatorTab()?.state.turnEnded == true
        live.onSessionsChanged { [weak self] _ in
            guard let self else { return }
            self.operatorSessionChanged()
            if self.native.handleLiveSessionsChanged() {
                self.userDecisions.refresh()
                self.changed()
            }
        }
        tools.changed = { [weak self] in self?.changed() }
        tools.recorded = { [weak self] request, answer in
            guard let self else { return }
            let task = request.arguments["task"]?.stringValue.flatMap(UUID.init(uuidString:))
            let result = answer.value.flatMap { try? $0.canonicalJSON() } ?? answer.message ?? ""
            self.log.record(tool: request.tool, task: task, arguments: request.arguments,
                            outcome: answer.message == nil ? .ok : .failed, result: result,
                            line: request.tool + (task.map { " " + $0.uuidString } ?? ""))
        }
        poller.onPass = { [weak self] observations in
            guard let self, !self.isStopped else { return }
            // Each signal as it may read now: an Operator signal paused since its read hears nothing of it.
            let observations = observations.compactMap { observation -> SignalObservation? in
                let signals = observation.signals.filter(self.mayRead)
                return signals.isEmpty ? nil : SignalObservation(signals: signals, read: observation.read)
            }
            var cleared = false
            for observation in observations { for id in observation.signals {
                if self.readIssues.issue(for: id) != nil {
                    self.readIssues.succeed(id); self.readIssueBanner.drop(id); cleared = true
                }
                if self.workspace.state.operatorSession?.sourceFailures?[id.uuidString] != nil {
                    self.workspace.mutate { $0.operatorSession?.sourceFailures?[id.uuidString] = nil }
                }
            } }
            if cleared { self.changed() }
            guard !observations.isEmpty else { return }
            let routed = self.router.route(observations: observations)
            self.projectSignals.drop(notListed: observations)
            for pickup in routed.pickups { self.projectSignals.enqueue(pickup) }
            for id in routed.rematches { self.projectSignals.deliverSoon(id) }
            for id in routed.launches { self.schedule { await self.stages.run(id) } }
            if !routed.launches.isEmpty { self.schedule { await self.reconcile() } }
        }
        poller.onFailure = { [weak self] ids, reason in
            guard let self, !self.isStopped else { return }
            let at = self.ports.now()
            for id in ids {
                let raises = self.readIssues.fail(id, reason, at: at)
                guard self.readIssues.issue(for: id)?.raised == true, let banner = self.readBanner(id) else { continue }
                if raises { self.readIssueBanner.raise(banner) } else { self.readIssueBanner.refresh(banner) }
            }
            self.changed()
            // A project signal's failure is the person's alone: no saved session, no activity record, no wake.
            let operatorSignals = ids.filter { self.workspace.state.signal(id: $0)?.isProject != true }
            for id in operatorSignals where self.workspace.state.operatorSession?.sourceFailures?[id.uuidString] != reason {
                self.workspace.mutate { state in
                    if state.operatorSession == nil { state.operatorSession = OperatorSession(createdAt: self.ports.now(), agent: self.profile.agent) }
                    if state.operatorSession?.sourceFailures == nil { state.operatorSession?.sourceFailures = [:] }
                    state.operatorSession?.sourceFailures?[id.uuidString] = reason
                }
                self.log.record(tool: "signal_read", task: nil, arguments: ["signal": .string(id.uuidString)], outcome: .failed,
                    result: reason, line: "A signal source could not be read.")
                self.waker.wake(.signalFailed, id: id)
            }
        }
        workspace.onChange { [weak self] in
            guard let self, !self.isStopped else { return }
            if self.normalized(self.workspace.state.signals) != self.lastSignals { self.schedule { await self.configure(); self.poller.tick() } }
            self.reconcileIfIdle()
            self.changed()
        }
    }
    func onChange(_ hook: @escaping () -> Void) { hooks.append(hook) }
    /// One uncounted delivery attempt for a pending wake, where the tick would make one: running, with iTerm2's tabs
    /// known. A running reconcile delivers itself, and one more attempt follows it.
    private func deliverSoon() {
        guard !isStopped, tabsKnown, case .pending = waker.state else { return }
        if reconciling { deliverAfterReconcile = true; return }
        schedule { [weak self] in
            guard let self, !self.isStopped, self.tabsKnown else { return }
            if self.reconciling { self.deliverAfterReconcile = true; return }
            await self.waker.deliver(counting: false)
        }
    }
    /// Schedules one uncounted reconcile on a worker turn-end or settled-report edge, optionally debounced by `delay`
    /// so batched CLI transcript writes land on disk before `refreshTurns()` reads them.
    private func reconcileSoon(delay: Duration = .zero) {
        guard !isStopped, tabsKnown else { return }
        if delay > .zero {
            workerEdgeTask?.cancel()
            workerEdgeTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, !self.isStopped, self.tabsKnown else { return }
                self.workerEdgeTask = nil
                self.reconcileSoon(delay: .zero)
            }
            return
        }
        if reconciling { reconcileAfterReconcile = true; return }
        schedule { [weak self] in
            guard let self, !self.isStopped, self.tabsKnown else { return }
            if self.reconciling { self.reconcileAfterReconcile = true; return }
            await self.reconcile(countingWakes: false)
        }
    }
    /// The chat's window is about to open: its wakes wait for its tools, or for the deadline. Not tracked as work: a test
    /// that settles its work does not wait out the deadline.
    private func launching(generation: Int, fresh: Bool) {
        waker.launching(generation: generation, fresh: fresh)
        toolsDeadline?.cancel()
        toolsDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(OperatorTiming.toolsConnectWait))
            guard !Task.isCancelled else { return }
            self?.deliverSoon()
        }
    }
    /// The Operator's tab ending its turn delivers a pending wake. Only the edge: session events come several a second,
    /// and a wake refused while the tab stays idle waits for the tick.
    private func operatorSessionChanged() {
        let ended = chat.operatorTab()?.state.turnEnded == true
        defer { operatorTurnEnded = ended }
        if ended && !operatorTurnEnded { deliverSoon() }
    }
    /// The banner for `id`'s failing source: its name, the source, the latest error and when the poller reads it again.
    func readBanner(_ id: UUID) -> OperationIssue? {
        guard let issue = readIssues.issue(for: id), let signal = workspace.state.signal(id: id) else { return nil }
        return .signalRead(signal: id, name: signal.name, source: signal.start.source.label, reason: issue.text,
                           retry: SignalReadIssues.retry(after: issue, backOff: SignalPoller.failureBackOff, calendar: calendar))
    }
    /// Whether `id`'s source may be read now: a project signal's whatever the Operator's pause, an Operator signal's only
    /// while it is not paused.
    private func mayRead(_ id: UUID) -> Bool {
        workspace.state.signal(id: id)?.isProject == true || workspace.state.operatorSession?.paused != true
    }
    private func changed() {
        if !isStopped {
            syncWakeBanner()
            let note = SignalQuestionNotification.make(state: workspace.state, approvedDecisions: userDecisions.available)
            if note != lastNote {
                if let note { ports.notifications.requestAuthorization(); ports.notifications.post(note) }
                else { ports.notifications.withdraw(ids: [SignalQuestionNotification.id]) }
                lastNote = note
            }
        }
        for hook in hooks { hook() }
    }
    func connections() async -> SignalConnections { let read = readConnections; return await BackgroundWork.run(read) }
    private func normalized(_ signals: [Signal]) -> [Signal] { signals.map { var value = $0; value.collapsed = false; return value } }
    /// TaskTeardown saves the archive before Git runs. If the app quit there, the row is
    /// already archived and neither sidebar watch will ever settle its Then. Record that
    /// outcome before scheduling or opening a chat, without replaying any checkout work.
    private func recoverArchives() {
        guard workspace.canChangeWorkspace, !workspace.state.archive.isEmpty else { return }
        let at = ports.now()
        let changed = workspace.mutate { state in
            var changed = false
            for index in state.archive.indices {
                let task = state.archive[index].task
                guard !effects.holds(task.id) else { continue }
                if let record = task.signalTask {
                    guard record.current.configuration.finish.then == .archive, record.thenApplied != true,
                          var next = try? SignalTransitions.apply(.archive, to: record, at: at) else { continue }
                    next.thenApplied = true
                    state.archive[index].task.signalTask = next
                } else {
                    guard let origin = task.signalOrigin, origin.doneAt != nil, origin.thenApplied != true,
                          origin.owed == nil, let signal = state.signal(id: origin.signal),
                          signal.isProject, signal.finish.then == .archive else { continue }
                    state.archive[index].task.signalOrigin?.thenApplied = true
                }
                changed = true
            }
            return changed
        }
        if changed { workspace.flush() }
    }

    func start() {
        guard isStopped else { return }; isStopped = false; stages.start()
        recoverArchives()
        savedObserver = NotificationCenter.default.addObserver(forName: OperatorProfileStore.didSave, object: nil, queue: .main) { [weak self] notification in
            let owner = (notification.object as? UserDefaults).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, owner == ObjectIdentifier(self.ports.preferences) else { return }
                self.userDecisions.invalidate()
                self.watch.resetRetryBackoff(for: .settings)
                self.hostDue = .distantPast
                if let id = self.workspace.state.operatorSession?.id { self.waker.wake(.settingsChanged, id: id) }
                self.schedule { [weak self] in
                    guard let self else { return }
                    await self.loadProfile()
                    let agentChanged = self.workspace.state.operatorSession.map {
                        $0.agent != self.profile.agent && ($0.lifecycle.isOpen || $0.lifecycle == .opening)
                    } == true
                    if agentChanged || !self.watch.mergeWaits.isEmpty {
                        await self.reconcile()
                    }
                }
            }
        }
        integrationsObserver = NotificationCenter.default.addObserver(forName: IntegrationSettingsModel.didSave, object: nil, queue: .main) { [weak self] notification in
            let owner = (notification.object as? UserDefaults).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, owner == ObjectIdentifier(self.ports.preferences) else { return }
                self.connectionChanges += 1
                self.connectionsChanged()
                let reset = self.watch.resetRetryBackoff(for: .settings)
                self.hostDue = .distantPast
                self.schedule { [weak self] in
                    guard let self else { return }
                    await self.configure()
                    self.poller.tick()
                    if reset || !self.watch.mergeWaits.isEmpty {
                        await self.reconcile()
                    }
                }
            }
        }
        if automatic { loop = PollLoop(interval: ports.reconcileInterval) { [weak self] in
            guard let self, !self.isStopped else { return nil }; await self.reconcile(); return self.ports.reconcileInterval
        } }
        stopNetworkWatch = ports.network.start { [weak self] in
            guard let self, !self.isStopped else { return }
            self.poller.networkReturned()
            if self.watch.resetRetryBackoff(for: .network) {
                self.hostDue = .distantPast
                self.schedule { await self.reconcile() }
            }
        }
        stopWakeWatch = ports.wake.start { [weak self] in
            guard let self, !self.isStopped else { return }
            self.poller.networkReturned()
            self.watch.resetRetryBackoff(for: .wake)
            self.hostDue = .distantPast
            self.projectWatchDue = .distantPast
            self.schedule { await self.reconcile() }
        }
        waker.restore()
        schedule {
            let delivered = await self.ports.notifications.readDelivered()
            if delivered.contains(SignalQuestionNotification.id) {
                self.lastNote = SignalQuestionNotification.make(state: self.workspace.state)
                if self.lastNote == nil { self.ports.notifications.withdraw(ids: [SignalQuestionNotification.id]) }
            }
            await self.loadProfile(); await self.configure(); await self.reconcile(); self.changed()
        }
    }
    func stop() {
        userDecisions.stop(); decisionPanel.close()
        retryQuietTask?.cancel(); retryQuietTask = nil
        wakeBannerOverride = nil
        if wakeBannerRaised { wakeBannerRaised = false; wakeIssueBanner.drop() }
        isStopped = true; configuration = UUID(); loop?.cancel(); loop = nil; poller.stop(); stages.stop(); chat.stop(); watch.stop(); hostPass?.cancel(); hostPass = nil
        toolsDeadline?.cancel(); toolsDeadline = nil
        workerEdgeTask?.cancel(); workerEdgeTask = nil
        projectWatchPass?.cancel(); projectWatchPass = nil
        projectSignals.stop()
        for job in jobs.values { job.cancel() }; jobs.removeAll()
        if let savedObserver { NotificationCenter.default.removeObserver(savedObserver); self.savedObserver = nil }
        if let integrationsObserver { NotificationCenter.default.removeObserver(integrationsObserver); self.integrationsObserver = nil }
        stopNetworkWatch?(); stopNetworkWatch = nil
        stopWakeWatch?(); stopWakeWatch = nil
    }
    private func schedule(_ body: @escaping @MainActor () async -> Void) {
        guard !isStopped else { return }; let id = UUID()
        jobs[id] = ports.work.start { [weak self] in await body(); self?.jobs[id] = nil }
    }
    func loadProfile() async {
        let read = ports.profile, value = await BackgroundWork.run(read)
        guard !isStopped else { return }; profile = value
    }
    func configure(refresh requested: Set<UUID> = []) async {
        guard !isStopped, workspace.canChangeWorkspace else { return }
        let key = UUID(), expected = normalized(workspace.state.signals); configuration = key
        let registrations: [SignalPoller.Registration]
        if let sourceRegistrations { registrations = await sourceRegistrations(expected) }
        else { let links = await connections(); registrations = links.registrations(for: expected) }
        guard !isStopped, configuration == key, normalized(workspace.state.signals) == expected else { return }
        let edited = Set(expected.filter { value in lastSignals.first(where: { $0.id == value.id }) != value }.map(\.id)).union(requested)
        let keys = registrations.map { $0.id.uuidString + ":" + $0.sourceHost + ":" + $0.readKey }.sorted()
        if keys != registrationKeys || !edited.isEmpty { poller.replace(registrations, refresh: edited); registrationKeys = keys }
        lastSignals = expected
        // A signal removed or switched off is read no more: its failing reads, and their banner, go with it.
        let read = Set(expected.filter(\.isRunnable).map(\.id))
        if readIssues.current.contains(where: { !read.contains($0.signal) }) {
            for issue in readIssues.prune(keeping: read) { readIssueBanner.drop(issue.signal) }
            changed()
        }
    }
    /// `editing` one that was there: removed meanwhile, it is refused rather than added again.
    func save(_ signal: Signal, editing: Bool = false) async throws {
        guard workspace.canChangeWorkspace, signal.isValid else { throw ActionUnavailable("This signal cannot be saved.") }
        guard !editing || workspace.state.signal(id: signal.id) != nil else { throw ActionUnavailable("This signal was removed.") }
        var signal = signal
        signal.scheduledFrom = Self.scheduledFrom(signal, saved: workspace.state.signal(id: signal.id), now: ports.now())
        workspace.mutate { state in
            if let index = state.signals.firstIndex(where: { $0.id == signal.id }) { state.signals[index] = signal }
            else { state.signals.append(signal) }
        }
        guard workspace.flush() else { throw ActionUnavailable("The signal could not be saved.") }
        // The edited signal reads now, even while a tick runs and would drop this call's reconcile.
        await pause.reconcile(); await configure(refresh: [signal.id]); poller.tick(); await reconcile()
    }
    /// A schedule's earliest time to fire as it is saved: now when it is created, switched on, or its cron changes, so
    /// no time from before then starts a run; otherwise what it had. Nil for a signal that starts from items.
    static func scheduledFrom(_ signal: Signal, saved: Signal?, now: Date) -> Date? {
        guard signal.isScheduled else { return nil }
        guard let saved, saved.isScheduled, saved.start.query == signal.start.query, saved.enabled || !signal.enabled,
              let from = saved.scheduledFrom else { return now }
        return from
    }
    func daemonAttached() { tabsKnown = false; settingsDue = .distantPast }
    func handle(_ event: DaemonEvent) {
        guard !isStopped else { return }
        switch event {
        case .snapshot(let snapshot):
            tabsKnown = snapshot.connected; userDecisions.refresh()
            if snapshot.connected { schedule { await self.reconcile() } }
        case .itermDisconnected: tabsKnown = false
        case .operatorRequest(let request): schedule { await self.respond(request) }
        case .operatorConnected(let connected):
            guard connected.operatorId == workspace.state.operatorSession?.id.uuidString else { return }
            waker.toolsConnected(generation: connected.generation)
        case .workerReport(let report):
            schedule { [weak self] in
                guard let self else { return }
                if await self.native.receiveReport(report) {
                    self.userDecisions.refresh()
                    if self.tabsKnown { await self.reconcile(countingWakes: false) }
                }
            }
        default: break
        }
    }
    private func respond(_ request: OperatorRequest) async {
        guard let daemon = daemon() else { return }
        let task = request.arguments["task"]?.stringValue.flatMap(UUID.init(uuidString:)).flatMap { workspace.state.signalItem(id: $0) }
        await activity.during(OperatorActivityTracker.words(for: request, task: task)) {
            // The call's act shows on its task's row while it is answered.
            if let task, let act = OperatorTool(rawValue: request.tool)?.act {
                await activity.acting(task: task.id, act: act) { await answer(request, using: daemon) }
            } else {
                await answer(request, using: daemon)
            }
        }
        await reconcile()
    }
    private func answer(_ request: OperatorRequest, using daemon: any DaemonCommands) async {
        do {
            if request.tool == "gate_command" {
                let result = await gate.respond(request)
                log.record(tool: "shell", task: nil, arguments: request.arguments,
                    outcome: result["decision"]?.stringValue == "allow" ? .ok : .refused,
                    result: (try? result.canonicalJSON()) ?? "", line: "Checked an Operator shell command.")
                try await daemon.replyToOperator(requestId: request.requestId, result: result, error: nil)
            }
            else {
                switch await tools.respond(request) {
                case .result(let value): try await daemon.replyToOperator(requestId: request.requestId, result: value, error: nil)
                case .error(let reason): try await daemon.replyToOperator(requestId: request.requestId, result: nil, error: reason)
                }
            }
            if !isStopped, workspace.state.operatorSession?.id.uuidString == request.operatorId,
               workspace.state.operatorSession?.generation == request.generation { log.succeed(.reply) }
        } catch {
            // Not resent: the Operator retries its timed-out call, and a keyed call replays its ledger result.
            if !isStopped, workspace.state.operatorSession?.id.uuidString == request.operatorId,
               workspace.state.operatorSession?.generation == request.generation {
                log.fail(.reply, "An answer could not be sent back to the Operator: " + OperationIssue.reason(of: error))
            }
        }
    }
    func reconcile(countingWakes: Bool = true) async {
        guard !isStopped, !reconciling, workspace.canChangeWorkspace else { return }
        reconciling = true
        defer {
            reconciling = false; changed()
            if reconcileAfterReconcile {
                reconcileAfterReconcile = false
                deliverAfterReconcile = false
                reconcileSoon()
            } else if deliverAfterReconcile {
                deliverAfterReconcile = false
                deliverSoon()
            }
        }
        let now = ports.now()
        if now >= settingsDue {
            settingsDue = now.addingTimeInterval(OperatorTiming.reconcileInterval)
            workspace.mutate { $0.pruneOperator(at: ports.now()) }
            await loadProfile(); await configure()
        }
        // Polling and schedules need no iTerm2. Both skip while stopped; an Operator signal's schedule and reads also while
        // paused.
        poller.tick()
        let runs = scheduler.tick()
        for id in runs.launches { schedule { await self.stages.run(id) } }
        for pickup in runs.pickups { projectSignals.enqueue(pickup) }
        // Project pick-ups carry on while the Operator is paused; their runners wait for the helper and the tabs.
        projectSignals.tick()
        guard !isStopped, tabsKnown else { return }
        // A project signal's Done and Then, each reconcile interval, whatever the Operator's pause.
        if now >= projectWatchDue, projectWatchPass == nil {
            projectWatchDue = now.addingTimeInterval(OperatorTiming.reconcileInterval)
            projectWatchPass = ports.work.start { [weak self] in await self?.projectWatch.pass(); self?.projectWatchPass = nil }
        }
        if workspace.mutate({ $0.withdrawObsoleteQuestions(at: ports.now()) }) { workspace.flush() }
        // A durable retirement must complete before a new generation can serve a later match, and a
        // renewal whose work ended retires.
        if let lifecycle = workspace.state.operatorSession?.lifecycle,
           lifecycle.isRetiring || (!workspace.state.operatorHasWork && lifecycle.isChanging && !lifecycle.isRetiring) {
            await chat.finishIfIdle()
        }
        if workspace.state.operatorHasWork || chat.needsLegacyRenewal { await chat.ensure() }
        guard !isStopped else { return }
        chat.remember()
        native.recoverLaunches()
        await native.refreshTurns()
        userDecisions.refresh()
        await pause.reconcile()
        guard !isStopped else { return }
        if workspace.state.operatorSession?.paused == true {
            await finishChatWhenNoWork()
            return
        }
        for task in workspace.state.allSignalTasks {
            if task.signalTask?.phase == .launching { schedule { await self.stages.run(task.id) } }
            else if let record = task.signalTask, record.phase.canContinue, !record.pendingStages.isEmpty,
                    !(record.phase == .watching && record.merge?.handBackOwed == true) {
                schedule { try? await self.stages.finish(task.id, action: .advancePending) }
            }
        }
        for task in workspace.state.tasks where task.signalTask?.canRunThen == true && task.signalTask?.thenApplied != true {
            schedule { await self.activity.during("finishing " + OperatorActivityTracker.name(task)) { await self.then.apply(task.id) } }
        }
        if now >= hostDue, hostPass == nil, !isStopped {
            hostDue = now.addingTimeInterval(OperatorTiming.reconcileInterval)
            hostPass = ports.work.start { [weak self] in await self?.watch.pass(awaitMerges: false); self?.hostPass = nil }
        }
        waker.dropWhenNoWork()
        // A wake raised before this step is this step's; only one raised after it gets another attempt when the tick ends.
        deliverAfterReconcile = false
        if countingWakes && retryQuietTask == nil { wakeBannerOverride = nil }
        await waker.deliver(counting: countingWakes)
        await finishChatWhenNoWork()
        if workspace.state.operatorHasWork { await chat.freshIfDue() }
    }
    /// Completion, removal and Take Over can finish between minute ticks. Both state writes
    /// and the end of tracked I/O recheck this, so the last closeout retires promptly.
    private func reconcileIfIdle() {
        guard !isStopped, !reconciling, !activity.isRunning, !workspace.state.operatorHasWork else { return }
        switch workspace.state.operatorSession?.lifecycle {
        case .open?, .closing?: schedule { await self.reconcile() }
        default: break
        }
    }
    /// With no work left, the chat retires once it is idle (`OperatorChat.isIdle`).
    private func finishChatWhenNoWork() async { await chat.finishWhenNoWork() }
    private var currentInstructions: String { OperatorProfileStore.saved(ports.preferences)?.instructions ?? profile.instructions }
    private var currentOracle: OracleSetting { OperatorProfileStore.saved(ports.preferences)?.oracle ?? profile.oracle }
    /// The Oracle's setting, the standing instructions and the settings revision, as each check reads them.
    private var oracleSettings: OracleConsult.Settings {
        .init(oracle: currentOracle, instructions: currentInstructions, revision: OperatorProfileStore.oracleRevision(ports.preferences))
    }
    func setPaused(_ paused: Bool) async {
        guard !isStopped, workspace.canChangeWorkspace else { return }
        workspace.mutate { state in
            if state.operatorSession == nil { state.operatorSession = OperatorSession(createdAt: ports.now()) }
            state.operatorSession?.paused = paused
        }
        guard workspace.flush() else { return }
        if paused { retryQuietTask?.cancel(); retryQuietTask = nil; wakeBannerOverride = nil }
        syncWakeBanner()
        await pause.reconcile()
        if !paused {
            watch.resetRetryBackoff(for: .wake)
            hostDue = .distantPast
            await configure(refresh: Set(workspace.state.signals.filter(\.enabled).map(\.id))); poller.tick(); await reconcile()
        }
    }
}
