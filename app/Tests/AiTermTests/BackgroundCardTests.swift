import AppKit
import SwiftUI
import AiTermUI
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// What a row says of its work: the groups its open pane shows, its words for VoiceOver, and the signals disc's card.
@MainActor
struct BackgroundCardTests {
    private let tests = BackgroundJob(kind: .shell, text: "scripts/test.sh all")
    private let server = BackgroundJob(kind: .shell, text: "npm run dev")
    private let ci = BackgroundJob(kind: .monitor, text: "Watch CI on !45 until the pipeline ends")

    @Test func theWaitingReasonDoesNotCountAsWorkOrHideSpokenJobs() {
        let reason = WaitReason(agent: .claude, text: "Allow **npm run dev**?")
        let alone = BackgroundCard(jobs: [], reason: reason)
        #expect(!alone.isEmpty && alone.agents == nil)
        #expect(alone.hasNow && alone.groups().isEmpty, "the question stands over the groups")
        let mixed = BackgroundCard(jobs: [tests, server], reason: reason)
        #expect(mixed.groups() == [.init(title: "Working", rows: [.job(tests), .job(server)])])
        #expect(mixed.accessibilityValue(status: .needsInput)
            == "Needs input. Allow **npm run dev**?. Background work: scripts/test.sh all, npm run dev")
    }

    @Test func itDescribesWorkWithoutClaimingTheTurnEnded() {
        #expect(BackgroundCard(jobs: [tests]).groups() == [.init(title: "Working", rows: [.job(tests)])])
        #expect(BackgroundCard(jobs: [tests, ci]).spoken
                == "Background work: scripts/test.sh all, Watch CI on !45 until the pipeline ends")
    }

    /// Proposal Background work with vendor avatars (A, B2, C1; 26 Nov 2026): agent work wears the vendor of the tab it
    /// runs in, everything else the terminal mark, every one at `Size.vendorMark`.
    @Test func agentWorkWearsItsVendorAndToolsTheTerminal() {
        #expect(BackgroundCard.mark(tests) == .shell && BackgroundCard.mark(ci) == .shell)
        #expect(BackgroundCard.mark(BackgroundJob(kind: .task, text: "Indexing the docs")) == .shell)
        #expect(BackgroundCard.mark(BackgroundJob(kind: .subagent, text: "Inspect fixture", agent: .codex)) == .codex)
        #expect(BackgroundCard.mark(BackgroundJob(kind: .agent, text: "Review changes", agent: .claude)) == .claude)
        // Only Claude Code sends agent work without a tab to name it: a fixture, or a test run.
        #expect(BackgroundCard.mark(BackgroundJob(kind: .subagent, text: "Review the fix")) == .claude)
        // An idle teammate keeps its vendor; its corner says it sleeps.
        #expect(BackgroundCard.mark(BackgroundJob(kind: .subagent, text: "Build skin A", idle: true)) == .claude)
    }

    /// From two agents at work the heading carries them as the task row's avatar group; idle teammates and tools
    /// do not count.
    @Test func theHeadingGroupsTwoOrMoreAgentsAtWork() {
        let claude = BackgroundJob(kind: .subagent, text: "Review the fix", agent: .claude)
        let codex = BackgroundJob(kind: .subagent, text: "Inspect fixture", agent: .codex)
        let workflow = BackgroundJob(kind: .agent, text: "Review changes", agent: .claude)
        let asleep = BackgroundJob(kind: .subagent, text: "Build skin A", idle: true, agent: .claude)
        #expect(BackgroundCard(jobs: [claude, tests, asleep]).agents == nil)
        #expect(BackgroundCard(jobs: [claude, codex, tests]).agents == AvatarGroup(marks: [.claude, .codex], overflow: 0))
        #expect(BackgroundCard(jobs: [claude, codex, workflow, asleep]).agents == AvatarGroup(marks: [.claude], overflow: 2))
    }

    /// The daemon sends agent work that is no counted child (a workflow, a cloud session, a dream) as `agent`; the card
    /// names each line's vendor from its tab, which status and the Operator never read.
    @Test func displayJobsCarryTheirTabsVendor() throws {
        var session = SessionInfo.make("s", agent: .codex, state: .done)
        session.work = try JSONDecoder().decode([WorkItem].self, from: Data(
            #"[{"kind":"agent","text":"Review changes","holdsTurn":true},{"kind":"subagent","text":"Inspect fixture","holdsTurn":true}]"#.utf8))
        #expect(session.work.map(\.kind) == [.agent, .subagent])
        #expect(SidebarModel.displayJobs(of: [session]).map(\.agent) == [.codex, .codex])
        #expect(SidebarModel.backgroundJobs(of: [session]).allSatisfy { $0.agent == nil })
    }

    /// Eight named teammates that delivered their reports and wait for messages: the daemon sends them idle, holding
    /// nothing. The row is done, its mark does not spin, and the card counts no running job but still lists them.
    @Test func onlyIdleTeammatesSpinNothingAndCountNoJob() throws {
        let items = (1...8).map { #"{"kind":"subagent","text":"Build skin \#($0)","holdsTurn":false,"idle":true}"# }
        var session = SessionInfo.make("s", state: .done)
        session.work = try JSONDecoder().decode([WorkItem].self, from: Data(("[" + items.joined(separator: ",") + "]").utf8))
        #expect(session.work.allSatisfy { $0.idle && !$0.holdsTurn })
        #expect(SidebarModel.backgroundJobs(of: [session]).isEmpty)
        #expect(SidebarModel.aggregate(tabs: [session]) == .done)
        let card = BackgroundCard(jobs: SidebarModel.displayJobs(of: [session]))
        #expect(card.working.isEmpty && card.idle.count == 8)
        #expect(card.groups() == [.init(rows: [.teammates(count: 8, since: nil)])])
    }

    /// Running work comes first; an idle teammate follows, under no heading of its own.
    @Test func idleTeammatesFollowTheRunningWork() {
        let reviewer = BackgroundJob(kind: .task, text: "Review the fix", idle: true)
        let card = BackgroundCard(jobs: [reviewer, tests, server])
        #expect(card.groups() == [.init(title: "Working", rows: [.job(tests), .job(server)]), .init(rows: [.job(reviewer)])])
        #expect(card.spoken == "Background work: scripts/test.sh all, npm run dev. Idle, can be messaged: Review the fix")
    }

    /// The case behind 1A: servers and finished teammates fold to a line each, and a review carries its reviewers.
    @Test func serversAndTeammatesFoldAndUnfoldOnTheirOwn() {
        let review = { var job = tests; job.startedAt = 900; job.reviewers = [.codex, .agy]; return job }()
        let stopped = { var job = BackgroundJob(kind: .agent, text: "Reviewers of a stopped round"); job.isStoppedRound = true
                        job.reviewers = [.codex, .agy]; return job }()
        let servers = [(3443, 200.0), (8081, 100), (3011, 300)].map { BackgroundJob(kind: .shell, text: "serve", startedAt: $0.1, port: $0.0) }
        let teammates = [50.0, 70].map { at in var job = BackgroundJob(kind: .subagent, text: "Build", idle: true); job.idleSince = at; return job }
        let card = BackgroundCard(jobs: [servers[0], stopped] + teammates + [servers[1], review, servers[2]])
        let working = BackgroundCard.Group(title: "Working", rows: [.job(review), .job(stopped)])
        let over = BackgroundCard.Group(rows: [.teammates(count: 2, since: 70)])
        let running = BackgroundCard.Group(title: "Left running", rows: [.servers(count: 3, ports: [3011, 3443, 8081], startedAt: 100)])
        #expect(card.groups() == [working, running, over])
        #expect(card.groups(unfolded: [.servers])
                == [working, .init(title: "Left running · 3 servers", folds: .servers, rows: servers.map { .job($0) }), over])
        #expect(card.groups(unfolded: [.teammates])
                == [working, running, .init(title: "2 teammates finished", folds: .teammates, since: 70, rows: teammates.map { .job($0) })])
        #expect(card.agents == nil, "the reviewers stand on their job's line")
        #expect(card.spoken.hasPrefix("Background work: scripts/test.sh all with Codex and Antigravity, Reviewers of a stopped round. "
                                      + "Left running: serve on port 3443, serve on port 8081"))
        #expect(BackgroundCard(jobs: [servers[0]]).groups() == [.init(title: "Left running", rows: [.job(servers[0])])], "one server is its own line")
        var unknown = teammates[0]; unknown.idleSince = nil
        #expect(BackgroundCard(jobs: [unknown, teammates[1]]).groups() == [.init(rows: [.teammates(count: 2, since: nil)])])
    }

    /// Tabs, folds and turned stops are the open pane's alone: a row opens afresh, and another row's does not take them.
    @Test func aClosedRowForgetsItsPane() throws {
        let controller = AppController(preferences: .scratch())
        try controller.workspace.load()
        defer { controller.shutdown() }
        let activity = controller.activity, row = RowSelection.task(UUID()), other = RowSelection.terminal(UUID())
        activity.toggle(row, on: .now)
        let asked = activity.asked
        activity.toggle(.servers); activity.toggle(stop: "s"); activity.select(.history)
        #expect(activity.unfolded == [.servers] && activity.toggledStops == ["s"] && activity.tab == .history)
        #expect(activity.asked == asked + 3, "each may need the list to scroll")
        activity.select(.history)
        #expect(activity.asked == asked + 3)
        activity.toggle(other, on: .now)
        #expect(!activity.isOpen(row) && activity.isOpen(other) && activity.open == other)
        #expect(activity.unfolded.isEmpty && activity.toggledStops.isEmpty && activity.tab == .now)
        activity.toggle(other, on: .now)
        #expect(activity.open == nil && !activity.isOpen(other))
    }

    /// A teammate a message woke holds the turn again: the row is back in the background, its card counts it.
    @Test func aWokenTeammateRunsAgain() throws {
        var session = SessionInfo.make("s", state: .done)
        session.work = try JSONDecoder().decode([WorkItem].self, from: Data(
            #"[{"kind":"subagent","text":"Build skin A","holdsTurn":true},{"kind":"subagent","text":"Build skin B","holdsTurn":false,"idle":true}]"#.utf8))
        #expect(SidebarModel.aggregate(tabs: [session]) == .background)
        #expect(SidebarModel.backgroundJobs(of: [session]) == [BackgroundJob(kind: .subagent, text: "Build skin A")])
        #expect(BackgroundCard(jobs: SidebarModel.displayJobs(of: [session])).working.map(\.text) == ["Build skin A"])
    }

    @Test func nativeDisplayLabelsLeaveWorkerTextAndReadinessAlone() throws {
        let data = Data(#"[{"kind":"shell","text":"scripts/test.sh","holdsTurn":true,"displayLabel":"Run the gate"},{"kind":"subagent","text":"default","holdsTurn":false,"displayLabel":"Review checkout"}]"#.utf8)
        var session = SessionInfo.make("s", state: .done)
        session.work = try JSONDecoder().decode([WorkItem].self, from: data)
        let jobs = SidebarModel.displayJobs(of: [session])
        #expect(BackgroundCard(jobs: jobs).spoken == "Background work: Run the gate, Review checkout")
        #expect(SidebarModel.backgroundJobs(of: [session]) == [BackgroundJob(kind: .shell, text: "scripts/test.sh")])
        #expect(session.work.map(\.text) == ["scripts/test.sh", "default"])
        #expect(SidebarModel.aggregate(tabs: [session]) == .background)
        #expect(BackgroundCard(jobs: jobs).accessibilityValue(status: .working, detail: "Running scripts/test.sh")
                == "Working. Running scripts/test.sh. Background work: Review checkout")
    }

    /// Lets every task the hover started run to its end.
    private func settle() async { for _ in 0..<10 { await Task.yield() } }

    @Test func accessibilityKeepsInputStatusAndNamesWorkOnce() {
        let card = BackgroundCard(jobs: [tests, ci])
        #expect(card.accessibilityValue(status: .needsInput, detail: "Permission requested")
                == "Needs input. Permission requested. Background work: scripts/test.sh all, Watch CI on !45 until the pipeline ends")
        #expect(card.accessibilityValue(status: .working, detail: card.spoken) == "Working. " + card.spoken)
    }

    @Test func itOpensOnTheMarkAndStaysWhileThePointerCrossesToIt() async {
        let hover = SignalCardHover(sleep: { _ in })
        hover.mark(true)
        await settle()
        #expect(hover.isOpen)
        // Off the mark and onto the card before the close lands: it stays open.
        hover.mark(false)
        hover.card(true)
        await settle()
        #expect(hover.isOpen)
        hover.card(false)
        await settle()
        #expect(!hover.isOpen)
    }

    @Test func aPointerPassingOverTheMarkOpensNothing() async {
        let hover = SignalCardHover(sleep: { _ in })
        hover.mark(true)
        hover.mark(false)
        await settle()
        #expect(!hover.isOpen)
    }

    /// A driven task that ended is yours again: work left running keeps its own mark, not the Operator's check.
    @Test func anEndedTaskInTheBackgroundKeepsItsMark() {
        let ended = OperatorLine("done", look: .ended)
        #expect(TaskRowMark(status: .background, line: ended) == .status(.background))
        #expect(TaskRowMark(status: .done, line: ended) == .ended)
    }

    /// A line says a description in the system face, its first letter raised; a raw command says its kind, "Shell",
    /// with the command as it ran in a chip, never recased. Each line's whole text is its help: a described shell's
    /// command, else the words.
    @Test func aLineSaysItsDescriptionOrItsKindAndItsCommand() {
        let command = BackgroundCard.line(BackgroundJob(kind: .shell, text: "pytest -q tests/integration"))
        #expect(command == BackgroundCard.Line(kind: "Shell", text: "pytest -q tests/integration", isCommand: true, help: "pytest -q tests/integration"))
        let described = BackgroundCard.line(BackgroundJob(kind: .shell, text: "scripts/test.sh all", displayLabel: "run full suite on the clean tree"))
        #expect(described == BackgroundCard.Line(kind: nil, text: "Run full suite on the clean tree", isCommand: false, help: "scripts/test.sh all"))
        let monitor = BackgroundJob(kind: .monitor, text: "tail -f deploy.log", displayLabel: "watching the deploy logs for errors")
        #expect(BackgroundCard.line(monitor).text == "Watching the deploy logs for errors")
        #expect(BackgroundCard.line(monitor).help == "Watching the deploy logs for errors")
        #expect(BackgroundCard.line(BackgroundJob(kind: .subagent, text: "Explore the daemon’s retry path")).text == "Explore the daemon’s retry path")
    }

    // -- the signal card (step 11) ---------------------------------------------------

    /// A row as `SidebarModel.taskRow` and `presentingOperator` would give it, its `status` and Operator `line`.
    private func row(_ id: UUID, status: TaskStatus = .working, line: OperatorLine? = nil) -> TaskRow {
        var row = TaskRow(id: id, title: "Work", jiraKey: nil, jiraUrl: nil, mr: nil, branch: .none,
                          avatars: AvatarGroup(marks: [.claude], overflow: 0), status: status, operatorLine: line)
        row.mark = .status(status)
        return row
    }

    private func card(_ world: SignalWorld, _ id: UUID, status: TaskStatus = .working, line: OperatorLine? = nil) throws -> SignalCard {
        let task = try #require(world.state.task(id: id))
        return try #require(SignalCard.make(task: task, row: row(id, status: status, line: line), state: world.state))
    }

    /// The Operator's task: its one step is its signal, and its last line the Operator's act, or what its line says,
    /// with the line's whole sentence as help, beside the row's own mark.
    @Test func anOperatorTasksCardSaysItsActOrItsLine() throws {
        var world = SignalWorld()
        let signal = world.signal(name: "Plan tickets")
        let id = world.workingTask(signal: signal)
        let acting = try card(world, id, line: OperatorLine("Operator answering its worker", look: .acting))
        #expect(acting.mark == .status(.working), "the work wears the row's mark")
        #expect(acting.steps == [SignalCard.Step(name: "Plan tickets", at: world.now, isCurrent: true)])
        #expect(acting.current == SignalCard.Current(text: "Operator answering its worker"))
        let waiting = try card(world, id, status: .waiting, line: .waiting(for: SignalTrigger(source: .jira, query: "status = Done"), facts: nil))
        #expect(waiting.current == SignalCard.Current(text: "status = Done", help: "Waiting for its Done trigger: status = Done"),
                "a Done trigger's query is never recased")
        #expect(try card(world, id, status: .idle, line: .paused).current.text == "Paused", "the card's lines start with a capital")
        #expect(try card(world, id, status: .needsInput).current.text == "Needs input", "a worker asking has no line")
        let mine = try #require(world.state.task(id: id).map { task -> TaskItem in var task = task; task.signalTask = nil; return task })
        #expect(SignalCard.make(task: mine, row: row(id), state: world.state) == nil, "a task you made has no card")
    }

    /// A project signal's task in each state: its prompt owed with no window, owed to a worker in its window (held, the
    /// helper's refusal as help), at work, and done, kept or archived, with why an archive did not happen.
    @Test func aProjectTasksCardSaysWhatItsWorkWaitsFor() throws {
        var world = SignalWorld()
        let signal = world.projectSignal(name: "Reviews for me", then: .archive)
        let id = world.markedTask(signal: signal)
        let index = try #require(world.state.tasks.firstIndex { $0.id == id })
        let item = try #require(world.state.tasks[index].signalOrigin?.item), now = world.now

        world.state.tasks[index].signalOrigin?.owed = OwedPrompt(text: "/review", at: now, kind: .launch)
        world.state.tasks[index].windowId = nil
        #expect(try card(world, id, status: .idle).current == SignalCard.Current(text: "Waiting for your pause to open its window"))

        world.state.tasks[index].windowId = "task-window"
        world.state.tasks[index].signalOrigin?.owed = OwedPrompt(text: "/review", at: now, kind: .delivery)
        #expect(try card(world, id, status: .done).current == SignalCard.Current(text: "Waiting for its worker to be idle"))
        world.state.signalSeen = [SignalSeen(signal: signal, item: item, disposition: .skipped, at: world.now,
                                             reason: "Its prompt couldn’t be typed: the session is read-only.")]
        #expect(try card(world, id, status: .done).current
                == SignalCard.Current(text: "Waiting for its worker to be idle", help: "Its prompt couldn’t be typed: the session is read-only."))

        world.state.tasks[index].signalOrigin?.owed = nil
        #expect(try card(world, id, status: .working).current == SignalCard.Current(text: "Working"))
        #expect(try card(world, id, status: .needsInput).current == SignalCard.Current(text: "Needs input"))

        world.state.tasks[index].signalOrigin?.doneAt = now
        #expect(try card(world, id, status: .done).current == SignalCard.Current(text: "Done · archived"))
        world.state.tasks[index].signalOrigin?.thenNote = "Its worktree has unsaved changes."
        #expect(try card(world, id, status: .done).current
                == SignalCard.Current(text: "Done · kept", help: "Its worktree has unsaved changes."))
        world.state.signals[0].finish.then = .keep
        world.state.tasks[index].signalOrigin?.thenNote = nil
        #expect(try card(world, id, status: .done).current == SignalCard.Current(text: "Done · kept"))
    }

    /// A chain of three, oldest first, each with when, the earlier ones not current; a signal since removed is named
    /// as removed, in the chain and as the heading; a task taken over keeps its chain and says its status.
    @Test func aChainOfThreeAndARemovedSignal() throws {
        var world = SignalWorld()
        let triage = world.signal(name: "Triage"), plan = world.signal(name: "Plan tickets")
        let reviews = world.projectSignal(name: "Reviews for me")
        let id = world.markedTask(signal: reviews)
        let index = try #require(world.state.tasks.firstIndex { $0.id == id }), now = world.now
        world.state.tasks[index].signalOrigin?.earlier = [SignalStep(signal: triage, name: "Triage then", at: now - 7200),
                                                         SignalStep(signal: plan, name: "Plan tickets", at: now - 3600)]
        world.state.removeSignal(id: triage)
        let chain = try card(world, id)
        #expect(chain.steps.last?.name == "Reviews for me")
        #expect(chain.steps == [SignalCard.Step(name: "Triage then (removed)", at: world.now - 7200, isCurrent: false),
                                SignalCard.Step(name: "Plan tickets", at: world.now - 3600, isCurrent: false),
                                SignalCard.Step(name: "Reviews for me", at: world.now, isCurrent: true)])
        world.state.removeSignal(id: reviews)
        #expect(try card(world, id).steps.last?.name == "Reviews for me (removed)")

        let held = world.workingTask(signal: plan)
        world.state.takeOver(held)
        let takenOver = try card(world, held, status: .idle)
        #expect(takenOver.steps.last?.name == "Plan tickets" && takenOver.steps.count == 1)
        #expect(takenOver.current == SignalCard.Current(text: "Idle"))
    }

    @Test func aStepSaysWhenItsSignalStartedOnTheTask() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_773_230_400)  // Wednesday 11 Mar 2026, 12:00 UTC
        #expect(SignalCard.when(now - 300, now: now, calendar: calendar) == "11:55")
        #expect(SignalCard.when(now - 86_400, now: now, calendar: calendar) == "Tue 12:00")
        #expect(SignalCard.when(now - 6 * 86_400, now: now, calendar: calendar) == "Thu 12:00")
        #expect(SignalCard.when(now - 7 * 86_400, now: now, calendar: calendar) == "4 Mar")
    }

    /// Resting on the disc opens its card after `openDelay`; leaving both closes it after `closeDelay`.
    @Test func theDiscsHoverOpensAndClosesOnItsOwnDelays() async {
        let slept = SleepLog()
        let disc = SignalCardHover(sleep: { await slept.record($0) })
        disc.mark(true)
        await settle()
        #expect(disc.isOpen)
        disc.mark(false)
        disc.card(true)
        await settle()
        #expect(disc.isOpen, "crossing to the card keeps it")
        disc.card(false)
        await settle()
        #expect(!disc.isOpen)
        let durations = await slept.durations
        #expect(durations.first == SignalCardHover.openDelay && durations.last == SignalCardHover.closeDelay)
        #expect(Set(durations) == [SignalCardHover.openDelay, SignalCardHover.closeDelay])
    }

    private actor SleepLog {
        var durations: [Duration] = []
        func record(_ duration: Duration) { durations.append(duration) }
    }

    /// A task row a signal started opens its card from the disc's seeded hover, over the row without growing it; a row
    /// you made has no disc and opens nothing.
    @Test(arguments: [false, true])
    func theDiscOpensTheSignalCardOverItsRow(started: Bool) async throws {
        var world = SignalWorld()
        let signal = world.projectSignal(name: "Reviews for me")
        let id = world.markedTask(signal: signal)
        let controller = AppController(preferences: .scratch())
        try controller.workspace.load()
        defer { controller.shutdown() }
        let state = world.state
        controller.workspace.mutate { $0 = state }
        if !started { controller.workspace.mutate { $0.tasks[0].signalOrigin = nil } }
        let row = try #require(controller.rows.sections.flatMap(\.tasks).first { $0.id == id })
        #expect((row.startedBySignal != nil) == started)
        let hover = SignalCardHover(isOpen: true)
        func image(_ open: Bool) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: TaskRowView(row: row, controller: controller)
                .environment(\.seededHover, open ? SeededHover(signalCard: hover) : nil)
                .environment(\.motionStill, .snapshot).frame(width: 320, height: 160, alignment: .top).background(Palette.sidebar))
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }
        let closed = try image(false), opened = try image(true)
        var changed = 0
        for y in 0..<closed.pixelsHigh {
            for x in 0..<closed.pixelsWide {
                let a = try #require(closed.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let b = try #require(opened.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                if abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
                    + abs(a.blueComponent - b.blueComponent) > 0.1 { changed += 1 }
            }
        }
        #expect(started ? changed > 1000 : changed == 0, "\(changed) pixels")
        let size = { (open: Bool) in
            NSHostingController(rootView: TaskRowView(row: row, controller: controller)
                .environment(\.seededHover, open ? SeededHover(signalCard: hover) : nil))
                .sizeThatFits(in: CGSize(width: 320, height: 400))
        }
        #expect(size(true) == size(false), "the open card leaves the row its size")
    }
}

/// The pane's tabs, the history's lines and the timeline's readings.
@MainActor struct BackgroundCardHistoryTests {
    private func prompt(_ id: String, _ at: Double) -> TaskEvent {
        var event = TaskEvent(.turnBegan, at: at, tab: "s", id: id, text: "prompt \(id)")
        event.by = .prompt
        return event
    }
    private func job(_ id: String, _ at: Double) -> TaskEvent { TaskEvent(.jobStarted, at: at, tab: "s", id: id, text: "run \(id)") }

    @Test func aWatcherOwnsItsCommandWithoutRecasingIt() throws {
        let data = Data(#"{"kind":"shell","text":"sleep 60","ownerLabel":"Watch release","holdsTurn":false}"#.utf8)
        let item = try JSONDecoder().decode(WorkItem.self, from: data)
        let raw = item.displayJob
        let line = BackgroundCard.line(raw)
        #expect(line.isCommand && line.kind == "Watch release" && line.text == "sleep 60")
        #expect(BackgroundCard(jobs: [raw]).spoken.contains("Watch release · sleep 60"))
        var described = raw
        described.displayLabel = "Wait for next check"
        #expect(BackgroundCard.line(described).text == "Watch release · Wait for next check")
        #expect(BackgroundCard.line(described).help == "sleep 60")
    }

    @Test func theCardOpensOnNowWhileAnythingRunsAndElseOnHistory() {
        let timeline = TaskTimeline([prompt("1", 1)]), tests = BackgroundJob(kind: .shell, text: "make test")
        #expect(BackgroundCard(jobs: [tests], hasHistory: true, timeline: timeline).firstTab == .now)
        #expect(BackgroundCard(jobs: [], reason: WaitReason(agent: .claude, text: "Sign in"), hasHistory: true, timeline: timeline).firstTab == .now)
        var finished = BackgroundJob(kind: .subagent, text: "Map the code"); finished.idle = true
        #expect(BackgroundCard(jobs: [finished], hasHistory: true, timeline: timeline).firstTab == .history, "finished teammates run nothing")
        let idle = BackgroundCard(jobs: [], hasHistory: true, timeline: timeline)
        #expect(idle.firstTab == .history && idle.groups().isEmpty && !idle.hasNow && !idle.isEmpty)
        #expect(BackgroundCard(jobs: [tests]).tabs.isEmpty, "a terminal's card keeps no history")
        #expect(BackgroundCard(jobs: []).isEmpty)
    }

    /// The third tab has a line per lane that held anything, the axis and the line under it.
    @Test(arguments: InterfaceScale.all)
    func theTimelineTakesALinePerLaneAndItsAxis(scale: InterfaceScale) {
        let busy = BackgroundCard(jobs: [], hasHistory: true, timeline: TaskTimeline([prompt("1", 1), job("a", 2)]))
        #expect(busy.tabs == [.now, .history, .timeline])
        let lanes = TaskTimeline([prompt("1", 1), job("a", 2)]).lanes
        #expect(TaskTimelineView.height(lanes, scale: scale) == 5 * scale(Size.control) + Hairline.thickness, "input, agents, commands, axis and details")
    }

    @Test func timelineElapsedAndDatesShareTheDisplayedInterval() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // Tuesday 22:26 UTC through Wednesday 14:11, viewed at 14:33.
        let start = 5 * 86400.0 + 22 * 3600 + 26 * 60, end = start + 945 * 60
        let events = [prompt("1", start), TaskEvent(.turnEnded, at: end, tab: "s", id: "1")]
        func chart(_ events: [TaskEvent], _ now: Double) -> TimelineChart {
            TimelineChart(lanes: TaskTimeline(events).lanes, now: Date(timeIntervalSince1970: now), calendar: calendar)
        }
        for now in [end, end + 22 * 60] {
            let finished = chart(events, now)
            #expect(finished.elapsed == "15h 45m elapsed")
            #expect(finished.start == "Tue 22:26" && finished.end == "Wed 14:11")
        }
        let live = chart([prompt("1", start)], end)
        #expect(live.end == "Wed · now" && live.elapsed == "15h 45m elapsed")
        #expect(chart([prompt("1", start)], start + 20).elapsed == "<1m elapsed")
        #expect(chart([TaskEvent(.recordingBegan, at: start)], end).elapsed == nil)
        #expect(chart(events, end + 14 * 86400).start == "6 Jan 22:26")
    }

    @Test func timelineReadoutUsesTheUnderlyingTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let lanes = TaskTimeline([prompt("1", 0), TaskEvent(.turnEnded, at: 60, tab: "s", id: "1"),
                                  prompt("2", 30660)]).lanes
        let chart = TimelineChart(lanes: lanes, now: Date(timeIntervalSince1970: 30720), calendar: calendar)
        let gap = try #require(chart.gaps.first)
        #expect(chart.hint == "1 quiet gap shortened (over 30 min)")
        #expect(chart.detail(.gap(gap)) == .init(label: "8h 30m quiet", time: "00:01–08:31"))
        let tick = try #require(lanes.bars(.input, on: .init(chart.axis, width: 100, squeezed: 12), now: chart.now, minimum: 2).last)
        #expect(chart.detail(.mark(tick)) == .init(label: "Prompt 2", time: "08:31"))
        let spans = (1...14).map { TaskLanes.Span(lane: .commands, at: Double($0 * 60), endedAt: Double($0 * 60 + 60), text: "run \($0)") }
        let bar = TaskLanes.Bar(x: 0, width: 4, spans: spans)
        let help = chart.help(bar).split(separator: "\n")
        #expect(help.count == 13 && help.first == "Run 1 · 00:01–00:02" && help.last == "2 more")
        #expect(chart.detail(.mark(bar)) == .init(label: "Run 1", time: "00:01–00:15", additional: 13))
    }

    /// The scrubbing line stands over the lanes only, reads the time under it, sits on a squeezed gap's dotted line with
    /// the gap's range, and reaches now at the plot's last point (proposal “Scrubbing the Timeline”, 17 Dec 2026).
    @Test(arguments: InterfaceScale.all)
    func scrubbingReadsTheTimeUnderTheLine(scale: InterfaceScale) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let lanes = TaskTimeline([prompt("1", 0), TaskEvent(.turnEnded, at: 60, tab: "s", id: "1"),
                                  prompt("2", 30660)]).lanes
        let chart = TimelineChart(lanes: lanes, now: Date(timeIntervalSince1970: 30720), calendar: calendar)
        let plot = TimelinePlot(chart: chart, width: scale(257), scale: scale)
        let gap = try #require(plot.breaks.first), y = scale(Size.control) / 2
        #expect(plot.scrub(at: CGPoint(x: plot.leading / 2, y: y)) == nil, "no line over the names")
        #expect(plot.scrub(at: CGPoint(x: plot.leading + 10, y: plot.height + 1)) == nil, "nor over the axis")
        let start = try #require(plot.scrub(at: CGPoint(x: plot.leading, y: y)))
        #expect(start.x == plot.leading && chart.moment(start.reading) == "00:00")
        let night = try #require(plot.scrub(at: CGPoint(x: gap.rect.minX + gap.rect.width / 4, y: y)))
        #expect(night == .init(x: gap.rect.midX, reading: .quiet(gap.stretch)))
        #expect(chart.moment(night.reading) == "00:01–08:31")
        let end = try #require(plot.scrub(at: CGPoint(x: plot.leading + plot.width - Hairline.thickness / 2, y: y)))
        #expect(end.reading == .time(30720) && chart.moment(end.reading) == "now")
    }

    @Test func aMomentOnTheAxisIsWrittenAsTheStartIs() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let start = 5 * 86400.0 + 22 * 3600 + 26 * 60, end = start + 945 * 60
        let finished = TimelineChart(lanes: TaskTimeline([prompt("1", start), TaskEvent(.turnEnded, at: end, tab: "s", id: "1")]).lanes,
                                     now: Date(timeIntervalSince1970: end + 60), calendar: calendar)
        #expect(finished.moment(.time(start + 3600)) == "Tue 23:26" && finished.moment(.time(end)) == "Wed 14:11")
        let live = TimelineChart(lanes: TaskTimeline([prompt("1", start)]).lanes, now: Date(timeIntervalSince1970: end), calendar: calendar)
        #expect(live.moment(.time(end - 20)) == "Wed · now" && live.moment(.time(end - 40)) == "Wed 14:10")
        // From seven days the date replaces the weekday, as on the start label.
        let week = TimelineChart(lanes: TaskTimeline([prompt("1", start), TaskEvent(.turnEnded, at: start + 8 * 86400, tab: "s", id: "1")]).lanes,
                                 now: Date(timeIntervalSince1970: start + 8 * 86400 + 60), calendar: calendar)
        #expect(week.moment(.time(start + 3600)) == "6 Jan 23:26" && week.start == "6 Jan 22:26")
    }

    /// The History rail (3B, 17 Dec 2026): stop to stop, a branch into each line under an open stop, an elbow into
    /// the last line of a card, and never past the last mark.
    @Test(arguments: InterfaceScale.all)
    func theHistoryRailBranchesIntoEachLineAndEndsInAMark(scale: InterfaceScale) throws {
        var done = TaskEvent(.jobChanged, at: 3, tab: "s", id: "a"); done.state = .done
        let timeline = TaskTimeline([TaskEvent(.taskOpened, at: 0), prompt("1", 1), job("a", 2), done,
                                     TaskEvent(.turnEnded, at: 4, tab: "s", id: "1"), prompt("2", 5), job("b", 6), job("c", 7)])
        let half = Hairline.thickness / 2
        func y(_ index: Int) -> CGFloat { (CGFloat(index) + 0.5) * scale(Size.control) }
        let rail = TaskHistoryRail.stopMark(scale), column = rail + scale(Size.vendorMark)
        let ring = scale(Size.statusMark) / 2 + scale(Space.hairline) + half
        func branches(_ strokes: [TaskHistoryStroke]) -> [CGFloat] { strokes.filter { $0.points.last!.x > rail }.map { $0.points.last!.y } }

        // The latest stop on top, open: each line under it branches off the rail, which carries on to the stop before it
        // and ends at the oldest's mark.
        let latest = TaskHistoryRow.rows(timeline)
        #expect(latest.map(\.isStop) == [true, false, false, true, true])
        let strokes = TaskHistoryRail.strokes(latest, scale: scale)
        #expect(branches(strokes) == [y(1), y(2)])
        #expect(strokes.flatMap(\.points).map(\.y).max() == y(4) - scale(Size.statusStop) / 2 - scale(Space.hairline) - half)

        // On a card of its own nothing follows, and the rail ends in an elbow into its last line, never past it.
        let alone = TaskHistoryRail.strokes(Array(latest.prefix(3)), scale: scale)
        #expect(branches(alone) == [y(1), y(2)] && alone.flatMap(\.points).map(\.y).max() == y(2))
        let elbow = try #require(alone.last)
        #expect(elbow.points == [CGPoint(x: rail, y: y(1)), CGPoint(x: rail, y: y(2)), CGPoint(x: column - ring, y: y(2))])
        #expect(elbow.corner == scale(Radius.chip) && elbow.ink == .acting && elbow.dotted, "the stretch to running work marches")
        #expect(try #require(alone.first).points.first == CGPoint(x: rail, y: y(0) + ring))

        // An earlier stop opened as well: its line branches off at rest.
        let middle = TaskHistoryRow.rows(timeline, toggled: [timeline.stops[1].id])
        #expect(middle.map(\.isStop) == [true, false, false, true, false, true])
        let both = TaskHistoryRail.strokes(middle, scale: scale)
        #expect(branches(both) == [y(1), y(2), y(4)])
        #expect(both.first { $0.points.last == CGPoint(x: column - ring, y: y(4)) }?.ink == .rest, "a finished line rests")

        // Folded stops have no branches; lines drawn without their stop hang from the top edge.
        let folded = TaskHistoryRail.strokes(TaskHistoryRow.rows(timeline, toggled: [timeline.stops[2].id]), scale: scale)
        #expect(branches(folded).isEmpty && folded.allSatisfy { $0.ink == .rest })
        #expect(TaskHistoryRail.strokes(Array(latest[1...2]), scale: scale).first?.points.first == CGPoint(x: rail, y: 0))
    }

    /// A question under the latest stop is reached in amber, still, over the work that marches before it.
    @Test func theRailReachesAQuestionInAmber() throws {
        let timeline = TaskTimeline([prompt("1", 1), job("a", 2), TaskEvent(.inputAsked, at: 3, tab: "s", id: "q", text: "Go on?")])
        let rows = TaskHistoryRow.rows(timeline)
        let marks = rows.compactMap { if case .item(let item, _) = $0 { item.mark } else { nil } }
        #expect(marks == [.running, .waiting])
        let strokes = TaskHistoryRail.strokes(rows, scale: .standard)
        #expect(strokes.map(\.ink) == [.acting, .acting, .asking], "the rail to both, the branch to the job, the elbow to the question")
    }

    @Test func aShortMarkOnTheEdgeOfAGapKeepsItsOwnTimeAndTarget() throws {
        let label = String(repeating: "Run long background command ", count: 10)
        var command = job("build", 60)
        command.job = .shell; command.label = label
        var ended = TaskEvent(.jobChanged, at: 60, tab: "s", id: "build")
        ended.state = .done
        let events = [prompt("1", 0), TaskEvent(.turnEnded, at: 60, tab: "s", id: "1"),
                      command, ended, prompt("2", 3660)]
        let lanes = TaskTimeline(events).lanes
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let chart = TimelineChart(lanes: lanes, now: Date(timeIntervalSince1970: 3720), calendar: calendar)
        let plot = TimelinePlot(chart: chart, width: 257, scale: .standard)
        let gap = try #require(plot.breaks.first)
        let mark = try #require(plot.rows.last?.bars.first)
        let y = plot.height - Size.control / 2
        #expect(plot.hit(at: CGPoint(x: gap.rect.minX + mark.width / 2, y: y)) == .mark(mark))
        #expect(plot.hit(at: CGPoint(x: gap.rect.midX, y: y)) == .gap(gap.stretch))
        #expect(chart.detail(.mark(mark)) == .init(label: label, time: "00:01"))
        #expect(chart.help(mark).contains(label))
    }

    @Test func earlierTurnsFoldAndAClickTurnsAStopTheOtherWay() {
        let timeline = TaskTimeline([prompt("1", 1), job("a", 2), job("b", 3), TaskEvent(.turnEnded, at: 4, tab: "s", id: "1"), prompt("2", 5), job("c", 6)])
        func texts(_ toggled: Set<String> = []) -> [String] {
            TaskHistoryRow.rows(timeline, toggled: toggled).map {
                switch $0 {
                case .stop(let stop, let folded): folded == 0 ? stop.text : "\(stop.text) +\(folded)"
                case .item(let item, _): "· " + item.text
                }
            }
        }
        #expect(texts() == ["prompt 2", "· run c", "prompt 1 +2"])
        #expect(texts([timeline.stops[0].id]) == ["prompt 2", "· run c", "prompt 1", "· run a", "· run b"])
        #expect(texts([timeline.stops[1].id]) == ["prompt 2 +1", "prompt 1 +2"])
    }

    @Test func theHistoryIsSpokenLatestFirst() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
        let timeline = TaskTimeline([prompt("1", 60), job("a", 70), TaskEvent(.turnEnded, at: 80, tab: "s", id: "1"), prompt("2", 3600)])
        #expect(timeline.spoken(now: Date(timeIntervalSince1970: 7200), calendar: utc)
                == "01:00, Prompt 2, running. 00:01, Prompt 1, done, 1 running: run a, running")
    }

    /// Up to two stops share one card; from three the latest has its own, in amber while it asks, over the earlier ones.
    @Test func theLatestStopStandsOnACardOfItsOwn() {
        let two = TaskHistoryGroup.groups(TaskTimeline([prompt("1", 1), TaskEvent(.turnEnded, at: 2, tab: "s", id: "1"), prompt("2", 3)]))
        #expect(two.map(\.title) == [nil] && two[0].rows.count == 2)
        let asking = [prompt("1", 1), TaskEvent(.turnEnded, at: 2, tab: "s", id: "1"), prompt("2", 3), TaskEvent(.turnEnded, at: 4, tab: "s", id: "2"),
                      prompt("3", 5), TaskEvent(.inputAsked, at: 6, tab: "s", id: "q", text: "Go on?")]
        let groups = TaskHistoryGroup.groups(TaskTimeline(asking))
        #expect(groups.map(\.title) == ["Latest", "Earlier"] && groups.map(\.asks) == [true, false] && groups.map(\.isLatest) == [true, false])
        #expect(groups.map(\.rows.count) == [2, 2], "the latest with its question, the other two folded")
        #expect(!TaskHistoryGroup.groups(TaskTimeline(Array(asking.dropLast())))[0].asks)
        #expect(TaskHistoryGroup.groups(TaskTimeline([])).isEmpty)
    }
}

private extension TaskHistoryRow {
    var isStop: Bool { if case .stop = self { true } else { false } }
}
