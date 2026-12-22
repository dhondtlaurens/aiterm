import SwiftUI
import AiTermUI
import AiTermCore

#if DEBUG
/// The sidebar's rows at every size, its footer and the Mac's rows in every mode, the marks, and
/// the sidebar's other states: a folded project, its banners, rows on their way out, a selected
/// header, and no project at all.
@MainActor
enum SidebarSnapshots {
    /// The sidebar and its footer, drawn first.
    static var rows: [Snapshot] {
        [
            // The real `SidebarView`, list and all; the images after it stack the list's rows by hand.
            Snapshot("sidebar-native.png", hostedOnly: true) {
                SidebarView(controller: Fixture().controller()).frame(width: Size.sidebarMinWidth, height: 760)
            },
            // The rows and the footer at each size, as tall as they are: a frame of a fixed height
            // clipped the `PROJECTS` heading off the top once the rows outgrew it.
            scaled("sidebar.png", .standard),
            // The two larger sizes, for judging the scale by eye.
            scaled("sidebar-large.png", .large),
            scaled("sidebar-extra-large.png", .extraLarge),
            // Settings › Interface › Sidebar badges with Brand colours on: the marks in their vendors'
            // colours, everything else as `sidebar.png`.
            scaled("sidebar-brand-colours.png", .standard, brandColours: true),
            // A task stacking two providers draws only its active tab's provider.
            Snapshot("sidebar-footer-agents.png") {
                let fixture = Fixture(), controller = fixture.controller()
                controller.focus.browse(.task(fixture.working.id))
                return footer(controller).frame(width: Size.sidebarWidth).background(Palette.sidebar).surface(.sidebar)
            },
            // Codex not installed, so its row is gone; Antigravity installed without AiTerm's status-line shim (3 Dec 2026).
            Snapshot("sidebar-footer-installed.png") {
                let fixture = Fixture(), controller = fixture.controller()
                controller.focus.browse(.task(fixture.working.id))
                // A Codex with no live reading: one still reporting keeps its row whatever the lookup says.
                controller.live.usage[.codex] = nil
                controller.live.usage[.agy] = nil
                return footer(controller, installed: [.claude, .agy], agyFeed: false).frame(width: Size.sidebarWidth)
                    .background(Palette.sidebar).surface(.sidebar)
            },
            // A window's reset, raised under the pointer over the Claude row's weekly reading.
            Snapshot("sidebar-footer-reset.png") {
                let fixture = Fixture(), controller = fixture.controller()
                controller.focus.browse(.task(fixture.working.id))
                var footer = footer(controller)
                footer.hovering = .fiveHour
                return footer.frame(width: Size.sidebarWidth).background(Palette.sidebar).surface(.sidebar)
            },
            // Codex holding three usage-limit resets: `3 resets` in its third column (proposal 1A).
            Snapshot("sidebar-footer-resets.png") {
                let fixture = Fixture(), controller = fixture.controller()
                controller.focus.browse(.task(fixture.working.id))
                return footer(controller, resets: [.codex: resets()]).frame(width: Size.sidebarWidth)
                    .background(Palette.sidebar).surface(.sidebar)
            },
            // Codex holding none: `0 resets`, the same badge washed out, so the lanes keep their shape (round 2).
            Snapshot("sidebar-footer-no-resets.png") {
                let fixture = Fixture(), controller = fixture.controller()
                controller.focus.browse(.task(fixture.working.id))
                let none = UsageResets(available: 0, items: [], detailsKnown: true, readAt: Int(Snapshots.clock.now.timeIntervalSince1970))
                return footer(controller, resets: [.codex: none]).frame(width: Size.sidebarWidth)
                    .background(Palette.sidebar).surface(.sidebar)
            },
            // The card the count opens, at the footer's ink width: three resets, the first within a day in amber
            // (2A); a list the vendor capped; a count with no details.
            Snapshot("usage-resets-card.png") {
                let width = Size.sidebarWidth - 2 * (Space.inset + Space.base)
                let now = Snapshots.clock.now, calendar = Snapshots.clock.calendar
                let full = resets(), capped = UsageResets(available: 3, items: Array(full.items.prefix(2)), detailsKnown: true,
                                                         readAt: full.readAt)
                let countOnly = UsageResets(available: 2, items: [], detailsKnown: false, readAt: full.readAt)
                return VStack(spacing: Space.block) {
                    ForEach([full, capped, countOnly].indices, id: \.self) { index in
                        UsageResetsCardView(summary: SidebarModel.resetsSummary([full, capped, countOnly][index], vendor: .codex,
                                                                                 now: now, calendar: calendar),
                                            vendor: .codex, width: width, openUsagePage: {})
                    }
                }
                .padding(Space.block)
                .background(Palette.sidebarFooter)
            },
            // The Mac's row in every mode — its readings, and Backpack Mode's status on the System
            // heading in its one colour — with macOS's warnings on the last, for judging the inks by eye.
            Snapshot("sidebar-footer-mac.png") {
                let modes: [MacMode] = [.desk, .turningOn, .on, .needsYou(.lostHotspot), .needsYou(.lowBattery(level: 13)), .turningOff]
                return VStack(spacing: 0) {
                    ForEach(modes.indices, id: \.self) { index in
                        let mode = modes[index]
                        SidebarFooter(task: nil, rows: [], machine: machine(mode),
                                      mac: MacModePresentation.line(mode: mode, hotspot: "Laurens’s iPhone", wifi: "Office-WiFi"))
                    }
                }
                .frame(width: Size.sidebarWidth)
                .background(Palette.sidebar)
                .surface(.sidebar)
            },
        ]
    }

    /// Every round mark side by side at every size it is drawn at, plus one large row, so their
    /// optical balance can be judged against each other rather than one screen at a time.
    static var marks: Snapshot {
        Snapshot("marks.png") {
            VStack(alignment: .leading, spacing: Space.base) {
                ForEach([Size.vendorMark, Size.avatar, Size.control, 96], id: \.self) { size in
                    HStack(spacing: Space.base) {
                        ForEach([SessionAgent.claude, .codex, .agy, .pi, .shell], id: \.self) { VendorMark(agent: $0, size: size) }
                        IntegrationMark(service: .jira, size: size)
                        IntegrationMark(service: .gitlab, size: size)
                        IntegrationMark(service: .github, size: size)
                    }
                }
            }
            .padding(Space.inset)
            .background(Palette.sidebar)
        }
    }

    /// A project's heading alone, as the sidebar draws it.
    /// The project's heading folded with a chip for every status and the finished chip: the widest its right side gets.
    @ViewBuilder private static func everyStatus(of projectId: UUID, in controller: AppController) -> some View {
        ForEach(controller.rows.entries.indices, id: \.self) { index in
            if case .project(let section) = controller.rows.entries[index], section.project.id == projectId {
                HeadingRow(value: {
                    var value = HeadingValue(section)
                    value.counts = [TaskStatus.idle, .working, .needsInput, .waiting, .done].map { StatusCount(status: $0, count: 2) }
                    value.finished = 3
                    return value
                }(), controller: controller)
            }
        }
    }

    @ViewBuilder private static func heading(of projectId: UUID, in controller: AppController) -> some View {
        ForEach(controller.rows.entries.indices, id: \.self) { index in
            if case .project(let section) = controller.rows.entries[index], section.project.id == projectId {
                HeadingRow(value: HeadingValue(section), controller: controller)
            }
        }
    }

    /// The sidebar's other states, each on a workspace changed for it alone.
    static var states: [Snapshot] {
        [
            // A folded project, with a task in every status, so the header's count chips have all
            // four to draw.
            Snapshot("sidebar-collapsed.png") {
                let fixture = Fixture(), controller = fixture.controller(), project = fixture.project
                let idle = TaskItem(id: UUID(), projectId: project.id, title: "Rename the settings pane", branch: "chore/settings",
                                    worktreePath: "/r/.worktrees/z", baseBranch: "main", jira: nil, agent: .claude, model: "opus",
                                    reasoning: nil, firstPrompt: nil, appendTicket: false, createdAt: Snapshots.clock.now, windowId: nil)
                let done = TaskItem(id: UUID(), projectId: project.id, title: "Ship the usage footer", branch: "feat/usage-footer",
                                    worktreePath: "/r/.worktrees/w", baseBranch: "main", jira: nil, agent: .claude, model: "opus",
                                    reasoning: nil, firstPrompt: nil, appendTicket: false, createdAt: Snapshots.clock.now, windowId: "w4")
                controller.workspace.mutate { $0.tasks = [fixture.working, fixture.other, idle, done] }
                controller.live.sessions += [Fixture.session("s6", "w4", done.id, "claude", "done", 0)].compactMap { $0 }
                controller.workspace.mutate { $0.updateProject(id: project.id) { $0.collapsed = true } }
                return SnapshotColumn(height: 76) {
                    SectionHeading(controller: controller, kind: .projects)
                    SidebarView.rows(of: controller.rows.entries[0], in: controller.rows, controller: controller)
                    Spacer()
                }
            },
            // A project's SSH connections on its heading, open and folded: dev on, acc failed, prd connecting, and dr
            // off behind +1; then open again with acc hovered, its reason on its line over the parts after it.
            Snapshot("sidebar-ssh-connections.png") {
                let fixture = Fixture(), controller = fixture.controller(), project = fixture.project
                let connections = ["dev", "acc", "prd", "dr"].map { SSHConnection(id: UUID(), name: $0, host: "search-" + $0, auth: .config) }
                controller.workspace.mutate { $0.updateProject(id: project.id) { $0.sshConnections = connections } }
                for (connection, state) in zip(connections, [TunnelState.on, .failed("ssh: connect to host search-acc port 22: Operation timed out"), .connecting]) {
                    controller.tunnels.seedSnapshotState(state, of: connection.id, in: project.id)
                }
                let folded = fixture.controller()
                folded.workspace.mutate { $0.updateProject(id: project.id) { $0.sshConnections = connections; $0.collapsed = true } }
                folded.tunnels.seedSnapshotState(.on, of: connections[0].id, in: project.id)
                return SnapshotColumn(height: 128) {
                    SectionHeading(controller: controller, kind: .projects)
                    heading(of: project.id, in: controller)
                    heading(of: project.id, in: folded)
                    heading(of: project.id, in: controller).environment(\.seededHover, SeededHover(tunnel: connections[1].id))
                    Spacer()
                }
            },
            // Headings at the narrowest sidebar (the List's rows, inside its inset) with long tunnel names: open, the name
            // whole and one tunnel; folded, `+4` beside the whole name; and folded with a chip for every status, the
            // Jira count switched on and a tunnel on, where even `+1` leaves no room for the name's floor, so the name
            // cuts past it and the row still fits.
            Snapshot("sidebar-ssh-narrow.png") {
                let fixture = Fixture(), project = fixture.project
                let connections = ["staging-eu-west", "production-eu-west", "disaster-recovery", "dev"]
                    .map { SSHConnection(id: UUID(), name: $0, host: "search-" + $0, auth: .config) }
                let open = fixture.controller()
                open.workspace.mutate { $0.updateProject(id: project.id) { $0.sshConnections = connections } }
                open.tunnels.seedSnapshotState(.on, of: connections[1].id, in: project.id)
                let folded = fixture.controller()
                folded.workspace.mutate { $0.updateProject(id: project.id) { $0.sshConnections = connections; $0.collapsed = true } }
                folded.tunnels.seedSnapshotState(.failed("ssh: Could not resolve hostname search-dev: nodename nor servname provided, or not known"),
                                                 of: connections[0].id, in: project.id)
                let preferences = InterfacePreferences(defaults: ScratchDefaults.make())
                preferences.badgeDetails.jiraProject = true
                let full = fixture.controller(preferences: preferences)
                full.workspace.mutate { $0.updateProject(id: project.id) { $0.sshConnections = [connections[3]]; $0.collapsed = true } }
                full.tunnels.seedSnapshotState(.on, of: connections[3].id, in: project.id)
                return SnapshotColumn(width: Size.sidebarMinWidth, height: 96) {
                    heading(of: project.id, in: open)
                    heading(of: project.id, in: folded)
                    everyStatus(of: project.id, in: full)
                    Spacer()
                }
            },
            // Every banner the sidebar can raise: the three Notices, then the grey connecting line.
            // Their text shares one leading edge.
            Snapshot("sidebar-hook-upgrade.png") {
                IssueBanner(issue: AgentIntegrations.upgradeIssue([.claude, .codex, .agy, .pi], operatorNeedsReload: true)!,
                            perform: { _ in }, dismiss: {})
                    .frame(width: Size.sidebarWidth + 20)
                    .background(Palette.sidebar)
            },
            Snapshot("sidebar-banners.png") {
                VStack(spacing: 0) {
                    SidebarBanner {
                        Notice(title: "Couldn’t save the workspace: the disk is full.", description: nil) { Button("Retry Saving") {} }
                    }
                    IssueBanner(issue: OperationIssue.pullRefused(WorktreeError.branchDiverged("main", local: 2, remote: 3), in: UUID()),
                                perform: { _ in }, dismiss: {})
                    ForEach(0..<4) { index in
                        let states: [ItermConnection] = [.itermNotRunning, .refused("not allowed"),
                                                        .helperFailing("exit 1"), .waitingForIterm]
                        SidebarConnectionBanner(banner: states[index].banner(waited: true)!, openIterm: {}, openSettings: {})
                    }
                }
                .frame(width: Size.sidebarWidth + 20)
                .background(Palette.sidebar)
            },
            // Rows on their way out — removing, closing, and a removal that stopped short of the
            // row with its note — unselected, and selected, where the note yields its amber.
            removal("sidebar-removal.png", selecting: nil),
            removal("sidebar-removal-selected.png", selecting: \.other),
            removal("sidebar-ownership-refusal.png", selecting: nil, ownershipRefused: true),
            // A project header on the arrow path, selected: open over its rows, and folded with its
            // count chips.
            selectedHeader("sidebar-header-selected.png", collapsed: false),
            selectedHeader("sidebar-header-selected-collapsed.png", collapsed: true),
            // No project yet: the block under `PROJECTS`, at ×1 and at the largest size.
            empty("sidebar-empty.png", .standard),
            empty("sidebar-empty-extra-large.png", .extraLarge),
            // Reviews and their merge requests' threads: none yet, some resolved, all resolved, and a
            // GitHub pull request selected, its badge on the selection's stronger wash.
            reviewThreads("sidebar-review-threads.png"),
            gitLabIssues("sidebar-gitlab-issues.png"),
            Snapshot("banner-pull-diverged.png") {
                issueBanner(.pullRefused(WorktreeError.branchDiverged("main", local: 1, remote: 3), in: UUID()))
            },
            Snapshot("banner-rebase-conflicted.png") { issueBanner(mainConflict) },
        ]
    }

    /// New images append after the existing regression set, whose rendering order stays fixed.
    static var backgroundWorkCards: [Snapshot] {
        [workCards("sidebar-work-cards-closed.png", open: false, scale: .standard),
         workCards("sidebar-work-cards-open.png", open: true, scale: .standard),
         workCards("sidebar-work-cards-large.png", open: true, scale: .extraLarge),
         workCards("sidebar-work-cards-scroll.png", open: true, scale: .standard, many: true),
         workCards("sidebar-work-cards-idle.png", open: true, scale: .standard, idle: true),
         workCards("sidebar-work-cards-idle-only.png", open: true, scale: .standard, idleOnly: true),
         workCards("sidebar-work-cards-agents.png", open: true, scale: .standard, agents: true),
         ownTaskReview("sidebar-work-cards-own-review.png"),
         ownTaskReviewers("sidebar-work-cards-own-reviewers.png"),
         waitingCard("sidebar-waiting.png", withJobs: false),
         waitingCard("sidebar-waiting-jobs.png", withJobs: true),
         bigTask("sidebar-work-cards-big.png", scale: .standard),
         bigTask("sidebar-work-cards-big-folded-large.png", scale: .extraLarge),
         bigTask("sidebar-work-cards-big-servers.png", unfolded: [.servers], scale: .standard),
         bigTask("sidebar-work-cards-big-large.png", unfolded: [.servers], scale: .extraLarge),
         bigTask("sidebar-work-cards-history.png", tab: .history, scale: .standard),
         bigTask("sidebar-work-cards-history-large.png", tab: .history, scale: .extraLarge),
         bigTask("sidebar-work-cards-history-begun.png", tab: .history, story: begun, scale: .standard),
         bigTask("sidebar-work-cards-history-begun-large.png", tab: .history, story: begun, scale: .extraLarge),
         bigTask("sidebar-work-cards-history-driven.png", tab: .history, story: driven, scale: .standard),
         bigTask("sidebar-work-cards-history-driven-large.png", tab: .history, story: driven, scale: .extraLarge),
         bigTask("sidebar-work-cards-timeline.png", tab: .timeline, scale: .standard),
         bigTask("sidebar-work-cards-timeline-large.png", tab: .timeline, scale: .extraLarge),
         bigTask("sidebar-work-cards-timeline-driven.png", tab: .timeline, story: driven, scale: .standard),
         bigTask("sidebar-work-cards-timeline-driven-large.png", tab: .timeline, story: driven, scale: .extraLarge),
         bigTask("sidebar-watcher.png", tab: .now, watcher: true, scale: .standard),
         bigTask("sidebar-watcher-large.png", tab: .now, watcher: true, scale: .extraLarge),
         bigTask("sidebar-watcher-history.png", tab: .history, watcher: true, scale: .standard),
         bigTask("sidebar-watcher-history-large.png", tab: .history, watcher: true, scale: .extraLarge),
         bigTask("sidebar-watcher-history-branches.png", tab: .history, watcher: true, opening: 1, scale: .standard),
         bigTask("sidebar-watcher-history-branches-large.png", tab: .history, watcher: true, opening: 1, scale: .extraLarge)]
        + timelineCards
    }

    /// The narrow card at both ends of the sidebar scale, with no neighbouring rows to clip it.
    private static var timelineCards: [Snapshot] {
        let now = Snapshots.clock.now.timeIntervalSince1970, start = now - 967 * 60
        let overnight = [prompt("1", start, "Run the checks"),
                         TaskEvent(.turnEnded, at: start + 1200, tab: "a", id: "1"),
                         prompt("2", now - 4200, "Fix the layout"),
                         TaskEvent(.turnEnded, at: now - 1320, tab: "a", id: "2")]
        var monitor = TaskEvent(.jobStarted, at: now - 5800, tab: "a", id: "monitor", text: "Watch the build")
        monitor.job = .monitor
        var tool = TaskEvent(.jobStarted, at: now - 2300, tab: "a", id: "other", text: "Check dependencies")
        tool.job = .task
        let dense = (twoDays + [monitor, tool]).sorted { $0.at < $1.at }
        let stories = [("overnight", overnight), ("dense", dense), ("sparse", begun), ("empty", Array(begun.prefix(1)))]
        // A pointer held over the plot, in points at the standard scale: between bars, over a bar, in the overnight gap,
        // and between bars in the two-row card the bottom of the sidebar leaves (proposal “Scrubbing the Timeline”).
        let pointers: [(String, [TaskEvent], CGPoint, Int?)] = [
            ("dense-scrub", dense, CGPoint(x: 150, y: 26), nil), ("dense-bar", dense, CGPoint(x: 270, y: 48), nil),
            ("overnight-gap", overnight, CGPoint(x: 131, y: 8), nil), ("dense-two-rows", dense, CGPoint(x: 150, y: 8), 2)]
        let cards = stories.map { ($0.0, $0.1, CGPoint?.none, Int?.none) } + pointers.map { ($0.0, $0.1, CGPoint?.some($0.2), $0.3) }
        return cards.flatMap { name, events, pointer, rows in
            [InterfaceScale.standard, .extraLarge].map { scale in
                Snapshot("timeline-\(name)\(scale == .standard ? "" : "-large").png") {
                    let card = BackgroundCard(jobs: [], hasHistory: true, timeline: TaskTimeline(events))
                    let height = rows.map { BackgroundCardView.height(rows: $0, scale: scale) + BackgroundCardView.tabsHeight(scale: scale) }
                    return SnapshotColumn(width: scale(Size.sidebarMinWidth), horizontalInset: scale(Space.inset), verticalInset: scale(Space.base)) {
                        BackgroundCardView(card: card, tab: .timeline, height: height,
                                           timelinePointer: pointer.map { CGPoint(x: scale($0.x), y: scale($0.y)) })
                            .padding(.trailing, scale(Size.slot) + scale(Space.tight))
                    }
                    .surface(.sidebar).interfaceScale(scale)
                }
            }
        }
    }

    /// A two-day task behind the grouped card (1A, 15 Dec 2026): a review with its two reviewers, a driver that shows no
    /// port, the reviewers of a round that was stopped, seven servers and twelve finished teammates.
    private static func bigTask(_ file: String, unfolded: Set<BackgroundCard.Fold> = [], tab: BackgroundCard.Tab? = nil,
                                story: [TaskEvent]? = nil, watcher: Bool = false, opening: Int? = nil, scale: InterfaceScale) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller(), id = fixture.working.id
            let now = Snapshots.clock.now.timeIntervalSince1970
            func item(_ job: String, _ label: String, minutes: Double, port: Int? = nil) -> WorkItem {
                WorkItem(kind: .shell, text: "npm run \(job)", holdsTurn: port == nil, displayLabel: label, id: job,
                         startedAt: now - minutes * 60, port: port)
            }
            let servers = [("Local test proxy", 3443, 109.0), ("Second API, live mode off", 8081, 109), ("Appium server", 4723, 84),
                           ("Production build", 3011, 62), ("Preview server", 3446, 32), ("Mock mail server", 8025, 31), ("Docs site", 4000, 12)]
            let finished = now - 26 * 3600
            var main = Fixture.session("big", "w1", id, "claude", "idle", 0, cwd: fixture.working.worktreePath, active: true)!
            main.work = [item("review", "Run the second review round on the plan", minutes: 2)]
                + servers.map { item("serve-\($0.1)", $0.0, minutes: $0.2, port: $0.1) }
                + [item("driver", "Start the Safari WebDriver server", minutes: 96)]
                + (1...12).map { WorkItem(kind: .subagent, text: "Build part \($0)", holdsTurn: false, idle: true, id: "t\($0)",
                                          startedAt: finished - 900, idleSince: finished) }
            let review = ParentJob(id: "review", startedAt: now - 120, live: true), stopped = ParentJob(id: "old", startedAt: now - 180, live: false)
            let helpers = [("codex", review), ("agy", review), ("codex", stopped), ("agy", stopped)].enumerated().map { n, helper in
                var tab = Fixture.session("h\(n)", "w1", id, helper.0, "working", n + 1, cwd: fixture.working.worktreePath, tabKey: "psg-review-\(n)")!
                tab.parentJob = helper.1
                return tab
            }
            controller.live.sessions.removeAll { $0.taskUUID == id }
            if watcher {
                main.work = [
                    WorkItem(kind: .shell, text: "sleep 60", holdsTurn: false, displayLabel: "Wait for next check",
                             id: "check", startedAt: now - 60, ownerLabel: "Watch release"),
                    WorkItem(kind: .shell, text: "npm run test:integration", holdsTurn: false,
                             id: "test", startedAt: now - 30, ownerLabel: "Check the build and integration tests"),
                    WorkItem(kind: .subagent, text: "Check the build and integration tests", holdsTurn: false, id: "agent", startedAt: now - 35)
                ]
            }
            controller.live.sessions += [main] + (watcher ? [] : helpers)
            let timeline = TaskTimeline(watcher ? watcherHistory : story ?? twoDays)
            let hover = BackgroundCardHover(isOpen: true, unfolded: unfolded, tab: tab)
            // An earlier stop opened by a click, beside the latest.
            if let opening { hover.toggle(stop: timeline.stops[opening].id) }
            controller.focus.browse(.task(id))
            controller.refreshRows()
            let rows = controller.rows.sections.flatMap(\.tasks)
            return SnapshotColumn(width: scale(watcher ? Size.sidebarMinWidth : Size.sidebarWidth) + 2 * scale(Space.inset), spacing: Space.base,
                                  horizontalInset: scale(Space.inset), verticalInset: scale(Space.base)) {
                VStack(spacing: scale(Space.base)) {
                    TaskRowView(row: rows.first { $0.id == id }!, controller: controller)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.seededHover, SeededHover(backgroundCard: hover, timeline: timeline))
                        .zIndex(1)
                    ForEach(rows.filter { $0.id != id }.prefix(3)) { row in TaskRowView(row: row, controller: controller) }
                    // The unfolded card is taller than the rows it floats over.
                    if !unfolded.isEmpty { Color.clear.frame(height: scale(Size.row)) }
                }
            }
            .surface(.sidebar).interfaceScale(scale)
        }
    }

    private static var watcherHistory: [TaskEvent] {
        let now = Snapshots.clock.now.timeIntervalSince1970
        func start(_ id: String, _ ago: Double, _ text: String, agent: Bool = false) -> TaskEvent {
            var event = TaskEvent(.jobStarted, at: now - ago, tab: "a", id: id, text: text)
            event.job = agent ? .subagent : .shell
            return event
        }
        func end(_ id: String, _ ago: Double) -> TaskEvent {
            var event = TaskEvent(.jobChanged, at: now - ago, tab: "a", id: id)
            event.state = .done
            return event
        }
        return [prompt("1", now - 900, "Prepare the release"), start("plan", 850, "Check release notes"), end("plan", 730),
                TaskEvent(.turnEnded, at: now - 720, tab: "a", id: "1"),
                prompt("2", now - 120, "Watch the release"), start("watch", 110, "Watch release", agent: true),
                start("check", 60, "Watch release · Wait for next check"), end("watch", 58),
                TaskEvent(.turnEnded, at: now - 55, tab: "a", id: "2"),
                prompt("3", now - 45, "Check the build"), start("agent", 35, "Check the build and integration tests", agent: true),
                start("test", 30, "Run integration tests"), TaskEvent(.turnEnded, at: now - 22, tab: "a", id: "3"),
                prompt("4", now - 15, "What changed?")]
    }

    /// A history that began with an update, its task still at work.
    private static var begun: [TaskEvent] {
        let now = Snapshots.clock.now.timeIntervalSince1970
        return [TaskEvent(.recordingBegan, at: now - 240), prompt("1", now - 200, "Check the totals on the order page")]
    }

    /// A task the Operator runs, waiting on your decision in its last stage.
    private static var driven: [TaskEvent] {
        let now = Snapshots.clock.now.timeIntervalSince1970
        func event(_ kind: TaskEvent.Kind, _ minutes: Double, _ id: String? = nil, _ text: String? = nil, tab: String? = nil) -> TaskEvent {
            TaskEvent(kind, at: now - minutes * 60, tab: tab, id: id, text: text)
        }
        func job(_ id: String, _ from: Double, _ to: Double, _ label: String, _ state: JobRun.State = .done) -> [TaskEvent] {
            var start = event(.jobStarted, from, id, label, tab: "a"), end = event(.jobChanged, to, id, tab: "a")
            start.job = .shell; start.startedAt = start.at; end.state = state
            return [start, end]
        }
        func turn(_ id: String, _ from: Double, _ to: Double, _ text: String) -> [TaskEvent] {
            var start = event(.turnBegan, from, id, text, tab: "a")
            start.by = .prompt; start.driven = true
            return [start, event(.turnEnded, to, id, tab: "a")]
        }
        var tab = event(.tabOpened, 239, tab: "a"), approved = event(.decided, 30, "d1")
        tab.agent = .claude; approved.outcome = .approved
        return [event(.taskOpened, 240, nil, "Started by “Review requests”"), event(.stageBegan, 240, "1", "Plan"), tab] + turn("1", 238, 216, "Plan the export")
            + [event(.questionAsked, 215, "q1", "Keep the old export format?", tab: "a")] + turn("2", 214, 181, "Yes, keep it and add the new one next to it.")
            + [event(.answered, 214, "q1", "Yes, keep it and add the new one next to it.", tab: "a"),
               event(.stageEnded, 180, "1"), event(.stageBegan, 180, "2", "Implement")] + turn("3", 179, 60, "Build the plan")
            + job("t1", 120, 112, "Run the test suite", .failed) + job("t2", 95, 88, "Run the test suite")
            + [event(.decisionAsked, 50, "d1", "Add a migration to the release?"), approved,
               event(.stageEnded, 20, "2"), event(.stageBegan, 20, "3", "Ship")] + turn("4", 19, 7, "Ship it")
            + [event(.decisionAsked, 6, "d2", "Merge !42?")]
    }

    /// Two days of one task, told as its recorder tells them.
    private static var twoDays: [TaskEvent] {
        let now = Snapshots.clock.now.timeIntervalSince1970
        func at(_ hours: Double) -> Double { now - hours * 3600 }
        func job(_ id: String, _ from: Double, _ to: Double?, _ label: String, _ state: JobRun.State = .done, _ kind: BackgroundJob.Kind = .shell,
                 port: Int? = nil) -> [TaskEvent] {
            var start = TaskEvent(.jobStarted, at: at(from), tab: "a", id: id, text: "npm run \(id)")
            start.label = label; start.job = kind; start.startedAt = at(from); start.port = port
            guard let to else { return [start] }
            var end = TaskEvent(.jobChanged, at: at(to), tab: "a", id: id)
            end.state = state
            return [start, end]
        }
        func helper(_ id: String, _ from: Double, _ to: Double) -> [TaskEvent] {
            var opened = TaskEvent(.tabOpened, at: at(from), tab: id)
            opened.agent = .codex; opened.helper = true
            return [opened, TaskEvent(.tabClosed, at: at(to), tab: id)]
        }
        func ended(_ id: String, _ hours: Double) -> TaskEvent { TaskEvent(.turnEnded, at: at(hours), tab: "a", id: id) }
        var tab = TaskEvent(.tabOpened, at: at(29.4), tab: "a")
        tab.agent = .claude
        return [TaskEvent(.taskOpened, at: at(29.5), text: "Task opened"), tab, prompt("1", at(29.3), "Remove the hybrid option")]
            + ["Map the shop repository", "Map the API repository", "Read the pipelines", "Check the migrations"].enumerated().flatMap {
                job("map\($0.offset)", 29.2, 29.1, $0.element, .done, .subagent)
            }
            + [TaskEvent(.inputAsked, at: at(29), tab: "a", id: "w", text: "Write the plan?"), TaskEvent(.waitOver, at: at(28.9), tab: "a", id: "w")]
            + job("plan", 28.8, 28.4, "Three plan review rounds") + helper("r1", 28.8, 28.4)
            + job("api", 27, 25.5, "Second API, live mode off", .stopped, port: 8081) + [ended("1", 26)]
            + [prompt("2", at(5), "Deploy both branches to dev")] + job("deploy", 4.9, 4.6, "Migrate, then both pipelines") + helper("r2", 4.8, 4.7) + [ended("2", 4.5)]
            + [prompt("3", at(2), "Rework the mobile sheets")] + job("build", 1.6, 1.5, "Serve the production build", .failed)
            + job("round1", 0.2, 0.06, "Second review round", .stopped) + job("round2", 0.04, nil, "Second review round, corrected plan")
    }

    private static func prompt(_ id: String, _ at: Double, _ text: String) -> TaskEvent {
        var event = TaskEvent(.turnBegan, at: at, tab: "a", id: id, text: text)
        event.by = .prompt; event.agent = .claude
        return event
    }

    /// One reason on its own and a longer reason above the same task's background work.
    private static func waitingCard(_ file: String, withJobs: Bool) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller(), id = fixture.working.id
            controller.helper.itermConnection = .connected(version: nil)
            var tab = Fixture.session("ask", "w1", id, "claude", "needsInput", 0, cwd: fixture.working.worktreePath, active: true)!
            tab.statusDetail = withJobs
                ? "Allow edits to the checkout form, its validation tests and the example configuration?"
                : "Trust this folder?"
            if withJobs {
                tab.work = [WorkItem(kind: .shell, text: "npm test", holdsTurn: false, displayLabel: "Run tests"),
                            WorkItem(kind: .subagent, text: "Review changes", holdsTurn: true)]
            }
            controller.live.sessions.removeAll { $0.taskUUID == id }
            controller.live.sessions.append(tab)
            controller.focus.browse(.task(id))
            controller.refreshRows()
            let rows = controller.rows.sections.flatMap(\.tasks)
            return SnapshotColumn(width: Size.sidebarWidth + 2 * Space.inset, spacing: Space.base,
                                  horizontalInset: Space.inset, verticalInset: Space.base) {
                VStack(spacing: Space.base) {
                    TaskRowView(row: rows.first { $0.id == id }!, controller: controller)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.seededHover, SeededHover(backgroundCard: BackgroundCardHover(isOpen: true)))
                        .zIndex(1)
                    ForEach(rows.filter { $0.id == fixture.other.id || $0.id == fixture.piTask.id }) { row in
                        TaskRowView(row: row, controller: controller)
                    }
                }
            }
            .surface(.sidebar)
        }
    }

    /// The card closed on three of your own tasks whose Claude Code waits on a background shell: the first runs a
    /// review with Codex and Antigravity in `psg-review-…` tabs, the second with Antigravity alone, the third has no
    /// reviewer. Each reviewer's mark stands `Space.tight` before the dashed ring, one alone against it, and every ring
    /// sits at the same x. Built through the live sidebar model, so the image follows the helper rule.
    private static func ownTaskReviewers(_ file: String) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller()
            let tasks = [fixture.working, fixture.other, fixture.piTask]
            let reviewers: [[String]] = [["codex", "agy"], ["agy"], []]
            controller.live.sessions.removeAll { session in tasks.contains { $0.id == session.taskUUID } }
            for (n, (task, agents)) in zip(tasks, reviewers).enumerated() {
                var main = Fixture.session("m\(n)", "w\(n)", task.id, "claude", "idle", 0, cwd: task.worktreePath, active: true)
                main?.work = [WorkItem(kind: .shell, text: "node adversarial-review.mjs change", holdsTurn: true)]
                let reviews = agents.enumerated().map { i, agent in
                    Fixture.session("r\(n)\(i)", "w\(n)", task.id, agent, agent == "agy" ? "working" : "idle", i + 1,
                                    cwd: task.worktreePath, tabKey: "psg-review-\(n)\(i)")
                }
                controller.live.sessions += ([main] + reviews).compactMap { $0 }
            }
            controller.focus.browse(.task(fixture.working.id))
            controller.refreshRows()
            let rows = tasks.compactMap { task in controller.rows.sections.flatMap(\.tasks).first { $0.id == task.id } }
            return SnapshotColumn(width: Size.sidebarWidth + 2 * Space.inset, spacing: Space.base,
                                  horizontalInset: Space.inset, verticalInset: Space.base) {
                VStack(spacing: Space.base) {
                    ForEach(rows) { row in TaskRowView(row: row, controller: controller) }
                }
            }
            .surface(.sidebar)
        }
    }

    /// A task of your own whose Claude Code ended its turn on the psg review script, the script's Antigravity reviewer
    /// working in a tab keyed `psg-review-…`: the row is in the background, not working, and the open card lists the
    /// script's shell and one "Background task" with the reviewer's mark. The row comes from the live sidebar model, not
    /// a hand-set status, so the image follows the helper rule.
    private static func ownTaskReview(_ file: String) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller(), id = fixture.working.id
            var main = Fixture.session("s1", "w1", id, "claude", "idle", 0, cwd: fixture.working.worktreePath, active: true, context: 37)
            main?.work = [WorkItem(kind: .shell, text: "node adversarial-review.mjs change --self claude --reviewer agy",
                                   holdsTurn: true, displayLabel: "Adversarial review of the change")]
            let review = Fixture.session("s9", "w1", id, "agy", "working", 1, cwd: fixture.working.worktreePath,
                                         tabKey: "psg-review-6f1c")
            controller.live.sessions.removeAll { $0.taskUUID == id }
            controller.live.sessions += [main, review].compactMap { $0 }
            controller.focus.browse(.task(id))
            controller.refreshRows()
            let row = controller.rows.sections.flatMap(\.tasks).first { $0.id == id }!
            let neighbours = controller.rows.sections.flatMap(\.tasks).filter { $0.id == fixture.other.id || $0.id == fixture.piTask.id }
            return SnapshotColumn(width: Size.sidebarWidth + 2 * Space.inset, spacing: Space.base,
                                  horizontalInset: Space.inset, verticalInset: Space.base) {
                VStack(spacing: Space.base) {
                    TaskRowView(row: row, controller: controller)
                        .fixedSize(horizontal: false, vertical: true)
                        .zIndex(1)
                    ForEach(neighbours) { row in
                        TaskRowView(row: row, controller: controller)
                            .environment(\.seededHover, nil)
                    }
                }
            }
            .environment(\.seededHover, SeededHover(backgroundCard: BackgroundCardHover(isOpen: true)))
            .surface(.sidebar)
        }
    }

    /// The same existing card on working, background and needs-input marks, plus a terminal. `idle` adds two
    /// teammates that wait for a message, listed after the running work with a `zzz` corner. `idleOnly` draws
    /// a done row whose only work is three idle teammates: nothing runs, so its mark does not spin. `agents` draws a
    /// Claude subagent, a Codex one, a workflow and a shell: three agents at work, grouped in the heading as `C +2`.
    private static func workCards(_ file: String, open: Bool, scale: InterfaceScale, many: Bool = false,
                                  idle: Bool = false, idleOnly: Bool = false, agents: Bool = false) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller()
            let hover = BackgroundCardHover(isOpen: open)
            let all = [BackgroundJob(kind: .shell, text: "npm run test", displayLabel: "Run the full test suite"),
                       BackgroundJob(kind: .subagent, text: "default",
                                     displayLabel: "Review the checkout changes and native integrations while preserving the existing work lifecycle"),
                       BackgroundJob(kind: .monitor, text: "Watch the CI pipeline")]
                + (many ? (1...4).map { BackgroundJob(kind: .subagent, text: "general-purpose",
                                                     displayLabel: "Inspect background task \($0)") } : [])
            // One running job and two idle teammates: three lines, none scrolled away.
            let teammates = ["Build skin A", "Rework the copy to the style guide", "Tighten the hero spacing"]
                .map { BackgroundJob(kind: .subagent, text: $0, idle: true) }
            let mixed = [BackgroundJob(kind: .subagent, text: "general-purpose", displayLabel: "Review the diff for regressions",
                                       agent: .claude),
                         BackgroundJob(kind: .subagent, text: "Inspect fixture", agent: .codex),
                         BackgroundJob(kind: .agent, text: "Review changes across dimensions", agent: .claude),
                         BackgroundJob(kind: .shell, text: "npm run dev -- --port 5173"),
                         teammates[0]]
            let jobs = agents ? mixed : idleOnly ? teammates : idle ? [all[0]] + teammates.prefix(2) : all
            controller.focus.browse(.task(fixture.working.id))
            @MainActor func taskRow(_ status: TaskStatus) -> TaskRow {
                var row = controller.rows.sections.flatMap(\.tasks).first { $0.id == fixture.working.id }!
                row.title = status.label; row.status = status; row.mark = .status(status); row.background = jobs
                return row
            }
            let neighbours = controller.rows.sections.flatMap(\.tasks)
                .filter { $0.id == fixture.other.id || $0.id == fixture.piTask.id }
            var terminal = controller.rows.sections.flatMap(\.terminals).first { $0.id == fixture.terminal.id }!
            var reviewer = all[1]; reviewer.agent = .codex
            terminal.name = "Codex with a reviewer"; terminal.status = .working; terminal.background = [reviewer]
            terminal.avatars = SidebarModel.avatars(for: [Fixture.session("work-codex", "w-work", fixture.codexTask.id,
                                                                         "codex", "working", 0)].compactMap { $0 })
            return SnapshotColumn(width: scale(Size.sidebarWidth) + 2 * scale(Space.inset), spacing: Space.base,
                                  horizontalInset: scale(Space.inset), verticalInset: scale(Space.base)) {
                ForEach(idleOnly ? [TaskStatus.done] : [.working, .background, .needsInput], id: \.self) { status in
                    VStack(spacing: scale(Space.base)) {
                        TaskRowView(row: taskRow(status), controller: controller)
                            .fixedSize(horizontal: false, vertical: true)
                            .zIndex(1)
                        // Keep the rows at their intrinsic size. The card overlaps neighbouring
                        // rows just as the native panel does, rather than reserving a tall row.
                        ForEach(neighbours) { row in
                            TaskRowView(row: row, controller: controller)
                                .environment(\.seededHover, nil)
                        }
                    }
                }
                TerminalRowView(row: terminal, terminal: fixture.terminal, project: fixture.project, controller: controller)
            }
            .environment(\.seededHover, SeededHover(backgroundCard: hover))
            .surface(.sidebar).interfaceScale(scale)
        }
    }

    /// The design's conflicted rebase of `main`, refused from the banner's Rebase.
    private static var mainConflict: OperationIssue {
        .rebaseRefused(WorktreeError.rebaseConflicted("main", detail: "CONFLICT (content): Merge conflict in package.json"),
                       in: UUID())
    }

    /// A failed-operation banner at the sidebar's width.
    private static func issueBanner(_ issue: OperationIssue) -> some View {
        IssueBanner(issue: issue, perform: { _ in }, dismiss: {})
            .frame(width: Size.sidebarWidth + 20)
            .background(Palette.sidebar)
    }

    /// The rows `SidebarView`'s list draws, from its own `rows(of:in:controller:)`, stacked:
    /// `ImageRenderer` never materialises a `List`.
    @ViewBuilder private static func listRows(_ controller: AppController) -> some View {
        let rows = controller.rows
        SidebarView.operatorRows(in: rows, controller: controller)
        SidebarView.projectRows(in: rows, controller: controller)
    }

    /// The sidebar's footer for the selected row, its Mac at the desk.
    private static func footer(_ controller: AppController, resets: [AgentKind: UsageResets] = [:],
                               installed: Set<AgentKind> = Set(AgentKind.allCases), agyFeed: Bool = true) -> SidebarFooter {
        SidebarFooter(task: controller.rows.usageRow(for: controller.focus.selection),
                      rows: SidebarModel.usageVendorRows(controller.live.usage, now: Snapshots.clock.now,
                                                         calendar: Snapshots.clock.calendar,
                                                         statusLineInstalled: [.agy: agyFeed],
                                                         installed: installed, resets: resets),
                      machine: machine(.desk))
    }

    /// Three Codex resets on the snapshot clock: one expiring within a day, two weeks out.
    static func resets() -> UsageResets {
        let now = Int(Snapshots.clock.now.timeIntervalSince1970)
        return UsageResets(available: 3, items: [
            UsageReset(id: "a", title: "Full reset", expiresAt: now + 20 * 3600 + 45 * 60),
            UsageReset(id: "b", title: "Full reset", expiresAt: now + 11 * 86_400 + 41 * 60),
            UsageReset(id: "c", title: "Full reset", expiresAt: now + 25 * 86_400 - 5 * 3600),
        ], detailsKnown: true, readAt: now)
    }

    /// The Mac's readings a snapshot draws, fixed: on mains at the desk; on battery in the bag, and
    /// throttled, swapping and near the cutoff once it needs you for the battery.
    static func machine(_ mode: MacMode) -> [UsageLine] {
        switch mode {
        case .desk: [UsageLine(window: .cpu, percent: 23, warning: false), UsageLine(window: .ram, percent: 61, warning: false)]
        case .needsYou(.lowBattery(let level)):
            [UsageLine(window: .cpu, percent: 87, warning: true), UsageLine(window: .ram, percent: 78, warning: true),
             UsageLine(window: .battery, percent: level, warning: true)]
        default:
            [UsageLine(window: .cpu, percent: 23, warning: false), UsageLine(window: .ram, percent: 61, warning: false),
             UsageLine(window: .battery, percent: 64, warning: false)]
        }
    }

    /// The rows the list draws, inset as the List insets them, over the footer, which is a direct
    /// child of the real sidebar and adds that inset back itself — so the frame carries the inset
    /// on top of `sidebarWidth`.
    private static func scaled(_ file: String, _ scale: InterfaceScale, brandColours: Bool = false) -> Snapshot {
        Snapshot(file) {
            let preferences = InterfacePreferences(defaults: brandColours ? ScratchDefaults.make() : Fixture.defaults)
            if brandColours { preferences.badgeDetails.brandColours = true }
            let controller = Fixture().controller(preferences: preferences)
            return VStack(alignment: .leading, spacing: scale(Space.hairline)) {
                VStack(alignment: .leading, spacing: SidebarRowLayout.listGap) { listRows(controller) }
                    .padding(.horizontal, scale(Space.inset))
                footer(controller)
            }
            .frame(width: scale(Size.sidebarWidth) + 2 * scale(Space.inset))
            .fixedSize(horizontal: false, vertical: true)
            .background(Palette.sidebar)
            .interfaceScale(scale)
        }
    }

    /// The fixture's tasks mid-removal — two removing, one closing, and one whose removal stopped
    /// because its window did not close — with `selecting` selected, or the PI task. Only the task rows, as the list draws
    /// them: the project's header and terminal have nothing to say about a removal.
    private static func removal(_ file: String, selecting: KeyPath<Fixture, TaskItem>?, ownershipRefused: Bool = false) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller()
            controller.teardown.seedSnapshotState(.removing, of: fixture.working.id)
            controller.teardown.seedSnapshotState(.removing, of: fixture.piTask.id)
            controller.teardown.seedSnapshotState(ownershipRefused ? .stopped(note: "Not closed: window holds other work") : .closing,
                                                   of: fixture.codexTask.id)
            controller.teardown.seedSnapshotState(.stopped(note: "Not removed: its window did not close"), of: fixture.other.id)
            controller.notices.report(OperationIssue(title: "Couldn’t remove the task.",
                                                     error: ActionUnavailable("Its iTerm2 window did not close, so nothing was deleted."),
                                                     subject: fixture.other.id))
            if let selecting { controller.focus.browse(.task(fixture[keyPath: selecting].id)) }
            return taskRows(controller)
        }
    }

    /// Five reviews under the fixture's project — one whose merge request never had a thread, one
    /// approved with 2 of 5 resolved (an orange check), one approved with all 6 (a green check), one
    /// merged (the inline merge glyph, its count gone), and a GitHub pull request merged and selected — each
    /// window open, so no caption stands under them. The badge without its number is
    /// `ReviewThreadsBadgeTests`'.
    private static func reviewThreads(_ file: String) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller(), project = fixture.project
            let created = Snapshots.clock.now
            func review(_ title: String, _ number: Int, url: String) -> TaskItem {
                TaskItem(id: UUID(), projectId: project.id, title: title, branch: "review/\(number)",
                         worktreePath: "/r/.worktrees/review-\(number)", baseBranch: "main", jira: nil, kind: .review,
                         mr: MergeRequestRef(iid: number, title: title, url: url), agent: .claude, model: "opus",
                         reasoning: nil, firstPrompt: nil, appendTicket: false, createdAt: created,
                         windowId: "review-\(number)")
            }
            let gitLab = "https://gitlab.example/acme/storefront/-/merge_requests/"
            let reviews = [review("Apple Pay on checkout", 87, url: gitLab + "87"),
                           review("Preview tokens for drafts", 91, url: gitLab + "91"),
                           review("Gift cards at the till", 95, url: gitLab + "95"),
                           review("Loyalty points on receipts", 98, url: gitLab + "98"),
                           review("Faster product images", 12, url: "https://github.com/acme/storefront/pull/12")]
            let counts: [ReviewThreads] = [.init(resolved: 0, total: 0), .init(resolved: 2, total: 5, approved: true),
                                           .init(resolved: 6, total: 6, approved: true), .init(resolved: 3, total: 3, merged: true, approved: true),
                                           .init(resolved: 1, total: 4, merged: true)]
            controller.workspace.mutate { $0.tasks = reviews }
            for (review, threads) in zip(reviews, counts) { controller.reviewThreads.seedSnapshotThreads(threads, of: review.id) }
            controller.focus.browse(.task(reviews[4].id))
            return taskRows(controller)
        }
    }

    /// A task from GitLab issue #55, a review of issue #53's merge request — one mark, `#53 !29`,
    /// merged, so joined branches follow the request number and its count is gone — and a Jira ticket's review,
    /// which keeps two badges, its ticket done.
    private static func gitLabIssues(_ file: String) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller(), project = fixture.project
            let created = Snapshots.clock.now
            let gitLab = "https://gitlab.example/acme/storefront/-/"
            func item(_ title: String, branch: String, ticket: JiraRef, mr: Int?) -> TaskItem {
                TaskItem(id: UUID(), projectId: project.id, title: title, branch: branch,
                         worktreePath: "/r/.worktrees/\(branch)", baseBranch: "main", jira: ticket, kind: mr == nil ? .task : .review,
                         mr: mr.map { MergeRequestRef(iid: $0, title: title, url: gitLab + "merge_requests/\($0)") },
                         agent: .claude, model: "opus", reasoning: nil, firstPrompt: nil, appendTicket: true, createdAt: created,
                         windowId: branch)
            }
            func issue(_ number: Int, _ title: String) -> JiraRef {
                JiraRef(key: "#\(number)", summary: title, url: gitLab + "issues/\(number)", source: .gitLab(project: "acme/storefront"))
            }
            let rows = [item("Opt-in Entire integration", branch: "feat/55-opt-in-entire", ticket: issue(55, "Opt-in Entire integration"), mr: nil),
                        item("Human-editable constraints file", branch: "53-add-constraints", ticket: issue(53, "Constraints"), mr: 29),
                        item("Drop the unused CDN origin", branch: "agent/SHOP-1720",
                             ticket: JiraRef(key: "SHOP-1720", summary: "Drop the unused CDN origin", url: "https://example/SHOP-1720"), mr: 7)]
            controller.workspace.mutate { $0.tasks = rows }
            controller.reviewThreads.seedSnapshotThreads(.init(resolved: 1, total: 2, merged: true), of: rows[1].id)
            controller.ticketsDone.seedSnapshotDone(true, of: rows[2].id)
            return taskRows(controller)
        }
    }

    private static func taskRows(_ controller: AppController) -> some View {
        let rows = controller.rows
        return SnapshotColumn(spacing: SidebarRowLayout.listGap, verticalInset: Space.tight) {
            SidebarView.taskRows(of: rows.sections[0], in: rows, controller: controller)
        }
    }

    /// A project with two tasks and a New Task draft under them, on its second step: chosen or not.
    static var drafts: [Snapshot] {
        [false, true].map { selected in
            Snapshot(selected ? "sidebar-draft-selected.png" : "sidebar-draft.png") {
                let fixture = Fixture(), controller = fixture.controller()
                controller.workspace.mutate { $0.tasks = [fixture.working, fixture.other] }
                let model = TaskCreationModel(project: fixture.project, draft: TaskDraft(ticket: nil, baseBranch: "main", agent: .claude,
                                                                                         model: "opus", reasoning: nil),
                                              context: CreationContext(home: Fixture.home, catalogue: Fixture.catalogue,
                                                                       defaults: Fixture.defaults, git: Fixture.git),
                                              searchIssues: { _ in [] }, createTask: { _ in })
                model.step = 2
                controller.panes.seedSnapshotDraft(.newTask(model))
                if selected { controller.focus.browse(.draft(model.id)) }
                return SnapshotColumn(spacing: SidebarRowLayout.listGap, verticalInset: Space.tight) {
                    SidebarView.rows(of: controller.rows.entries[0], in: controller.rows, controller: controller)
                }
            }
        }
 + [
            // A signal's form at the top of its section, and a project being added after the last one.
            Snapshot("sidebar-drafts-sections.png") {
                let fixture = Fixture(), controller = fixture.controller()
                controller.workspace.mutate { $0.tasks = [fixture.working] }
                let signal = SignalModel(kind: .project, projects: [], context: SignalSnapshots.model(.jira).context, save: { _ in })
                signal.name = "Review requests"
                signal.step = SignalModel.promptStep
                controller.panes.seedSnapshotDraft(.signal(signal))
                controller.panes.seedSnapshotDraft(.project(SettingsSnapshots.projectModel(editing: false)))
                return SnapshotColumn(spacing: SidebarRowLayout.listGap, verticalInset: Space.tight) { SidebarView.projectRows(in: controller.rows, controller: controller) }
            }
        ]
    }

    private static func selectedHeader(_ file: String, collapsed: Bool) -> Snapshot {
        Snapshot(file) {
            let fixture = Fixture(), controller = fixture.controller()
            controller.focus.browse(.project(fixture.project.id))
            controller.workspace.mutate { $0.updateProject(id: fixture.project.id) { $0.collapsed = collapsed } }
            return SnapshotColumn(spacing: SidebarRowLayout.listGap, verticalInset: Space.tight) {
                SidebarView.rows(of: controller.rows.entries[0], in: controller.rows, controller: controller)
            }
        }
    }

    private static func empty(_ file: String, _ scale: InterfaceScale) -> Snapshot {
        Snapshot(file) {
            VStack(alignment: .leading, spacing: scale(Space.hairline)) {
                SectionHeading(controller: Fixture.emptyController(), kind: .projects)
                SidebarEmptyState(canAdd: true, add: {})
                Spacer()
            }
            .padding(.horizontal, scale(Space.inset))
            .frame(width: scale(Size.sidebarWidth) + 2 * scale(Space.inset), height: scale(200))
            .background(Palette.sidebar)
            .surface(.sidebar)
            .interfaceScale(scale)
        }
    }
}
#endif
