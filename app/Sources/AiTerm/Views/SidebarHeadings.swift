import SwiftUI
import AiTermUI
import AiTermCore

/// A project's heading, in the projects or in the Operator's section, draws its fold, mark, title and counts on one
/// grid. In the Operator's section it is a label over the tasks the Operator runs there: no "+", no menu, and its
/// click and ↩ fold it there alone (`AppController.toggleOperatorFold`), and its trailing slot carries its piece of the
/// Operator's status line: passed through, or a folded project's stop.
///
/// Right after the name, under Projects, the project's SSH connections (`connectionParts`): where it connects, beside
/// which project it is. On the right, in either section (`trailingParts`): the counts while folded, the project's Jira
/// badge, then the "+" or the status line's slot. The badge sits beside the "+" whatever the name's length, so a list's
/// badges share one column, and folding adds the counts directly left of it without moving it (picked 4 Dec 2026).
///
/// Each SSH connection is a chip that switches it (`ConnectionChip`), past three the rest behind a `+n` chip whose menu
/// lists them; the context menu lists them all, each checked while on. A narrow heading cuts its name first, then shows
/// fewer chips, down to the `+n` alone (`ConnectionGroup`); the counts, the badge and the "+" keep their width. Their
/// states are read from the project's own `SSHTunnels` cell, so a tunnel's change redraws this heading alone.
struct HeadingRow: View, Equatable {
    let value: HeadingValue
    let controller: AppController
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value && lhs.controller === rhs.controller }
    @Environment(\.interfaceScale) private var scale
    /// The heading's own width, so a connection's hover chip can stop at its trailing edge.
    @State private var width: CGFloat = 0
    @State private var hovering = false
    #if DEBUG
    @Environment(\.rowBodyCounter) private var bodyCounter
    #endif

    var collapses: Bool { !value.empty && controller.canChangeWorkspace }

    var body: some View {
        #if DEBUG
        let _ = bodyCounter?.count(value.id)
        #endif
        let selected = controller.focus.isSelected(value.id)
        let commands = commands()
        let details = controller.preferences.badgeDetails
        let parts = Self.trailingParts(of: value, showsJiraCount: details.jiraProject)
        // The chevron and the "+" wait in the tertiary ink and take the text's under the pointer.
        let ink = selected ? nil : hovering ? Palette.text : Palette.tertiary
        HStack(spacing: scale(Space.base)) {
            HStack(spacing: scale(Space.base)) {
                // The rows' grid: the chevron in the gutter, the mark in the avatars' column, the name where titles start.
                HStack(spacing: scale(Space.inset)) {
                    HeaderChevron(collapsed: value.collapsed, ink: ink).frame(width: SidebarRowLayout.chevronWidth(scale))
                        .opacity(value.empty ? 0 : 1)
                    ProviderIcon(value.mark).frame(width: AvatarGroupView.columnWidth(scale), alignment: .leading)
                }
                .padding(.trailing, scale(Space.hairline))
                if Self.connectionParts(of: value).isEmpty {
                    HeaderTitle(text: value.title)
                } else {
                    // The most chips that fit beside the name at its floor; failing all, `+n` alone beside the name with
                    // no floor, so a heading whose right side is full still fits its row.
                    ViewThatFits(in: .horizontal) {
                        ForEach(Self.shownOptions(of: value), id: \.self) { shown in
                            nameAndTunnels(shown: shown, floor: true, markInk: details.markInk, commands: commands)
                        }
                        nameAndTunnels(shown: 0, floor: false, markInk: details.markInk, commands: commands)
                    }
                }
                Spacer(minLength: scale(Space.tight))
                ForEach(parts.filter(\.folds), id: \.id) { part($0, markInk: details.markInk, addInk: ink, commands: commands) }
            }
            .modifier(FoldOnTap(enabled: collapses, selected: selected, action: toggleCollapsed))
            .modifier(RowCommandActions(groups: commands))
            ForEach(parts.filter { !$0.folds }, id: \.id) { part($0, markInk: details.markInk, addInk: ink, commands: commands) }
        }
        .frame(height: scale(Size.projectRow))
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // A failed tunnel's hover chip, over everything after its badge.
        .drawingLaidHoverChips()
        .modifier(StatusLineOverlay(id: value.id, rows: value.isOperatorProject ? controller.rows : nil))
        .modifier(SidebarHeadingInset())
        .modifier(RowPill(selected: selected))
        .onHover { hovering = $0 }
        .modifier(RowHelp(text: value.help))
        .modifier(RowCommandContextMenu(groups: commands))
        .task(id: value.id) {
            if case .project(let project, _, _) = value.kind {
                await controller.projects.loadDefaultBranchName(of: project)
            }
        }
    }

    /// The name, then the first `shown` connections and `+n` for the rest. The chips keep their width ahead of the name,
    /// which cuts at its tail, down to its floor (`HeaderTitle.minimumWidth`) when `floor`. Their words sit on the name's
    /// baseline, the 10 pt chip words beside the 13 pt name reading as one line, while the name stays centred in the row
    /// as it is with no tunnels; a box drops with its words.
    private func nameAndTunnels(shown: Int, floor: Bool, markInk: Badge.MarkInk, commands: [[RowCommand]]) -> some View {
        // Beside the name the chips' words share its baseline; `+n` alone, beside a name cut past its floor, centres.
        let alignment: VerticalAlignment = floor ? .firstTextBaseline : .center
        return HStack(alignment: alignment, spacing: scale(Space.base)) {
            HeaderTitle(text: value.title, floor: floor)
                .alignmentGuide(.headingTitleCenter) { $0[VerticalAlignment.center] }
            HStack(alignment: alignment, spacing: scale(Space.base)) {
                ForEach(Self.connectionParts(of: value, shown: shown), id: \.id) { part($0, markInk: markInk, addInk: nil, commands: commands) }
            }
            .layoutPriority(1)
        }
        // Centred on the name, in a frame the row's height, so the chips' drop leaves the row's other parts in place.
        .alignmentGuide(VerticalAlignment.center) { $0[.headingTitleCenter] }
        .frame(height: scale(Size.projectRow))
    }

    /// One thing a heading draws beside its name: a connection right after it, the rest on the right.
    enum Part: Equatable {
        /// The status counts of a folded heading's rows (`StatusCountChips`).
        case counts
        /// One of a project's first SSH connections, under Projects, after the name.
        case connection(SSHConnection)
        /// The SSH connections past the shown ones, behind one `+n` chip after them.
        case moreConnections([SSHConnection])
        /// The project's linked Jira projects, in either section.
        case jira(ProjectJiraBadge)
        /// A project's "+" under Projects.
        case add
        /// The Operator's section's empty "+"-wide slot, which carries the status line.
        case statusLineSlot

        /// Inside the heading's fold: its click folds, and VoiceOver reads it with the title.
        var folds: Bool {
            switch self {
            case .counts, .connection, .moreConnections, .jira: true
            case .add, .statusLineSlot: false
            }
        }

        var id: String {
            switch self {
            case .counts: "counts"
            case .connection(let connection): "ssh-" + connection.id.uuidString
            case .moreConnections: "ssh-more"
            case .jira: "jira"
            case .add: "add"
            case .statusLineSlot: "slot"
            }
        }
    }

    /// The parts on the right of the heading, leading to trailing; each only when it has something to draw.
    nonisolated static func trailingParts(of value: HeadingValue, showsJiraCount: Bool = true) -> [Part] {
        let project: Project, end: Part
        switch value.kind {
        case .project(let owner, _, _): (project, end) = (owner, .add)
        case .operatorProject(let owner): (project, end) = (owner, .statusLineSlot)
        }
        var parts: [Part] = []
        if value.collapsed, !value.counts.isEmpty || value.finished > 0 { parts.append(.counts) }
        if let badge = ProjectJiraBadge.badge(for: project, showsCount: showsJiraCount) { parts.append(.jira(badge)) }
        return parts + [end]
    }

    /// The project's SSH connections after its name, under Projects: the first `shown` as chips in their saved order,
    /// the rest behind one `+n`. None in the Operator's section, where they are not switched.
    nonisolated static func connectionParts(of value: HeadingValue, shown: Int = shownConnections) -> [Part] {
        guard case .project(let project, _, _) = value.kind else { return [] }
        let connections = project.sshConnections
        return connections.prefix(shown).map(Part.connection)
            + (connections.count > shown ? [.moreConnections(Array(connections.dropFirst(shown)))] : [])
    }

    /// How many chips a heading tries, most first, until its connections fit: the narrower the heading, the more go
    /// behind `+n`, down to `+n` alone.
    nonisolated static func shownOptions(of value: HeadingValue) -> [Int] {
        guard case .project(let project, _, _) = value.kind else { return [] }
        return Array((0...min(shownConnections, project.sshConnections.count)).reversed())
    }

    /// What `+n` says of the connections behind it: a failed one keeps its reason in the tooltip, its menu item and
    /// VoiceOver, where its own chip would have shown it.
    nonisolated static func moreConnections(_ rest: [SSHConnection], states: [UUID: TunnelState])
        -> (help: String, spoken: String, items: [String]) {
        let failures = rest.compactMap { connection -> (String, String)? in
            if case .failed(let reason) = states[connection.id] { (connection.name, reason) } else { nil }
        }
        let help = (["More SSH connections"] + failures.map { "\($0.0) failed: \($0.1)" }).joined(separator: "\n")
        let spoken = "\(rest.count) more SSH connections" + (failures.isEmpty ? "" : ", \(failures.count) failed")
        let items = rest.map { connection in
            if case .failed = states[connection.id] { connection.name + " (failed)" } else { connection.name }
        }
        return (help, spoken, items)
    }

    /// The SSH connections a heading shows as chips before the rest go behind `+n`.
    nonisolated static let shownConnections = 3

    /// The heading's coordinate space, in which a connection finds how far it stands from the heading's trailing edge.
    nonisolated static let space = "HeadingRow"

    @ViewBuilder private func part(_ part: Part, markInk: Badge.MarkInk, addInk: Color?, commands: [[RowCommand]]) -> some View {
        switch part {
        case .counts:
            StatusCountChips(counts: value.counts, finished: value.finished)
        case .connection(let connection):
            ConnectionChip(connection: connection, state: controller.tunnels.state(of: connection.id, in: projectId),
                           headingWidth: width) {
                toggle(connection.id)
            }
        case .moreConnections(let rest):
            let states = controller.tunnels.states(of: projectId)
            let more = Self.moreConnections(rest, states: states)
            Badge("+\(rest.count)", help: more.help, style: rest.contains { states[$0.id]?.isRunning == true } ? .boxed : .quiet,
                  accessibilityLabel: more.spoken) {
                ForEach(Array(zip(rest, more.items)), id: \.0.id) { connection, item in
                    Toggle(item, isOn: Binding(get: { states[connection.id]?.isRunning == true },
                                               set: { _ in toggle(connection.id) }))
                }
            }
        case .jira(let badge):
            ProjectJiraBadgeView(badge: badge, markInk: markInk, canChangeWorkspace: controller.canChangeWorkspace) {
                if let current = controller.state.project(id: projectId) { controller.panes.edit(project: current) }
            }
        case .add:
            AddMenu(help: "New task, review or terminal", enabled: controller.canChangeWorkspace, ink: addInk) {
                RowCommandMenu(groups: Array(commands.prefix(1)))
            }
        case .statusLineSlot:
            Color.clear.frame(width: SidebarRowLayout.trailingSlot(scale), height: SidebarRowLayout.trailingSlot(scale))
        }
    }

    /// The project the heading stands for, under Projects or in the Operator's section.
    private var projectId: UUID {
        switch value.kind {
        case .project(let project, _, _), .operatorProject(let project): project.id
        }
    }

    /// Switches the project's connection as it is saved now, if it still is.
    private func toggle(_ connectionId: UUID) {
        guard let connection = controller.state.project(id: projectId)?.sshConnections.first(where: { $0.id == connectionId }) else { return }
        controller.tunnels.toggle(connection, in: projectId)
    }

    private func toggleCollapsed() {
        switch value.kind {
        case .project(let project, _, _): controller.projects.toggleCollapsed(project)
        case .operatorProject(let project): controller.toggleOperatorFold(project)
        }
    }

    func commands() -> [[RowCommand]] {
        let enabled = controller.canChangeWorkspace
        switch value.kind {
        case let .project(project, canMoveUp, canMoveDown):
            let id = project.id
            var groups: [[RowCommand]] = [
                [RowCommand(title: "New Task…", enabled: enabled && project.provider != .none) {
                    if let current = controller.state.project(id: id) { controller.panes.newTask(project: current) }
                },
                 RowCommand(title: "New Review…", enabled: enabled && project.provider != .none) {
                    if let current = controller.state.project(id: id) { controller.panes.newReview(project: current) }
                },
                 RowCommand(title: "New Terminal…", enabled: enabled) {
                    if let current = controller.state.project(id: id) { controller.sheets.presentNewTerminal(project: current) }
                }],
                RowCommand.open(path: project.path),
                [RowCommand(title: "Edit Project…", enabled: enabled) {
                    if let current = controller.state.project(id: id) { controller.panes.edit(project: current) }
                }]
            ]
            if !project.sshConnections.isEmpty {
                let states = controller.tunnels.states(of: id)
                groups.append(project.sshConnections.map { connection in
                    let on = states[connection.id]?.isRunning == true
                    return RowCommand(title: connection.name, checked: on,
                                      spoken: (on ? "Switch Off SSH " : "Switch On SSH ") + connection.name) { toggle(connection.id) }
                })
            }
            if project.provider == .gitlab || project.provider == .github {
                groups.append([RowCommand(title: "Pull \(controller.projects.defaultBranchName(id) ?? "Default Branch")",
                                          enabled: !controller.projects.isChangingDefaultBranch(id)) {
                    if let current = controller.state.project(id: id) { controller.projects.pullDefault(project: current) }
                }])
            }
            groups.append(RowCommand.moves(enabled: enabled, up: canMoveUp, down: canMoveDown) {
                controller.projects.move(itemId: id, $0)
            })
            groups.append([RowCommand(title: "Remove Project…", role: .destructive, enabled: enabled) {
                Task { if let current = controller.state.project(id: id) { await controller.projects.confirmRemove(project: current) } }
            }])
            return groups
        case .operatorProject:
            return []
        }
    }
}

/// Each section reads only its own fold and title, so unrelated status changes redraw neither.
struct SectionHeading: View {
    typealias Kind = SidebarSection
    let controller: AppController
    let kind: Kind
    @Environment(\.interfaceScale) private var scale
    @State private var hovering = false
    #if DEBUG
    @Environment(\.rowBodyCounter) private var bodyCounter
    #endif

    var body: some View {
        #if DEBUG
        let _ = bodyCounter?.countHeading(kind == .operator ? "operator" : "projects")
        #endif
        let fold = kind == .operator ? controller.rows.operatorHeading : controller.rows.projectsHeading
        let hasDecisions = kind == .operator && fold.reviewableDecisions > 0
        let commands = Self.commands(kind: kind, paused: kind == .operator && controller.rows.operatorPaused,
                                     hasDecisions: hasDecisions, controller: controller)
        let addCommands = Self.addCommands(kind: kind, hasDecisions: hasDecisions, controller: controller)
        let title = kind == .operator ? (controller.rows.operatorPaused ? "Operator · paused" : "Operator") : "Projects"
        HStack(spacing: scale(Space.base)) {
            SectionFoldLabel(title: title, fold: fold, hovering: hovering, commands: commands,
                             enabled: controller.canChangeWorkspace, toggle: { controller.toggleOperatorOpen() },
                             open: { controller.openSection(kind, at: $0) })
            if kind == .operator, fold.folded, let issue = fold.operatorIssue {
                SectionOperatorIssueButton(issue: issue, enabled: controller.canChangeWorkspace) {
                    controller.reveal(.operatorChat)
                    controller.focus.peek(.operatorChat, force: true)
                }
            }
            if kind == .operator, fold.waitingDecisions > 0 || fold.declinedDecisions > 0 {
                SectionDecisionsButton(waiting: fold.waitingDecisions, declined: fold.declinedDecisions,
                                       enabled: controller.canChangeWorkspace) {
                    controller.reviewOperatorDecisions()
                }
            }
            if fold.signals > 0 {
                SectionSignalsButton(section: kind, count: fold.signals, issue: fold.signalIssue, enabled: controller.canChangeWorkspace) {
                    controller.presentSignals(kind)
                }
            }
            switch kind {
            case .operator:
                AddMenu(help: "Operator actions", enabled: controller.canPresentNewSignal || (hasDecisions && controller.canChangeWorkspace)) {
                    RowCommandMenu(groups: addCommands)
                }
            case .projects:
                AddMenu(help: "Add project, signal or divider", enabled: controller.canChangeWorkspace) {
                    RowCommandMenu(groups: addCommands)
                }
            }
        }
        .frame(height: scale(Size.menuRow)).modifier(SidebarHeadingInset())
        .onHover { hovering = $0 }
        .modifier(RowCommandContextMenu(groups: commands))
    }

    static func commands(kind: Kind, paused: Bool, controller: AppController) -> [[RowCommand]] {
        commands(kind: kind, paused: paused, hasDecisions: !controller.signalController.userDecisions.reviewable.isEmpty, controller: controller)
    }

    static func commands(kind: Kind, paused: Bool, hasDecisions: Bool, controller: AppController) -> [[RowCommand]] {
        guard kind == .operator else { return [] }
        var commands = [RowCommand(title: paused ? "Resume Operator" : "Pause Operator", enabled: controller.canChangeWorkspace) {
            Task { await controller.signalController.setPaused(!controller.rows.operatorPaused) }
        }]
        if hasDecisions {
            commands.append(RowCommand(title: "Review Decisions…", enabled: controller.canChangeWorkspace) { controller.reviewOperatorDecisions() })
        }
        return [commands]
    }

    func addCommands() -> [[RowCommand]] {
        Self.addCommands(kind: kind, hasDecisions: !controller.signalController.userDecisions.reviewable.isEmpty, controller: controller)
    }

    static func addCommands(kind: Kind, hasDecisions: Bool, controller: AppController) -> [[RowCommand]] {
        switch kind {
        case .operator:
            var groups = [[RowCommand(title: "New Signal…", enabled: controller.canPresentNewSignal) { controller.presentNewSignal(kind: .operator) }]]
            if hasDecisions {
                groups.append([RowCommand(title: "Review Decisions…", enabled: controller.canChangeWorkspace) { controller.reviewOperatorDecisions() }])
            }
            return groups
        case .projects:
            return [[RowCommand(title: "Add Project…", enabled: controller.canChangeWorkspace) { Task { await controller.projects.addProject() } },
                     RowCommand(title: "Add Divider…", enabled: controller.canChangeWorkspace) { controller.sheets.presentNewDivider() }],
                    [RowCommand(title: "New Signal…", enabled: controller.canPresentNewSignal) { controller.presentNewSignal(kind: .project) }]]
        }
    }
}

/// The OPERATOR or PROJECTS heading's words, and, while the two fold into each other, one open at a time:
/// the click that switches, a macOS sidebar section's chevron (`SectionFoldChevron`), and, folded, its chips:
/// PROJECTS its rows' status counts as a folded project's header draws them, OPERATOR the Operator's own chip and
/// its finished tasks'; each chip opens the section at the row it stands for. Only the label folds; the heading's "+" keeps its own click.
///
/// The words are VoiceOver's one element for the heading, with its fold and `commands`; the chips sit beside it, not
/// in it, so each stays a button of its own rather than being combined into the heading.
struct SectionFoldLabel: View {
    let title: String
    let fold: SectionFold
    let hovering: Bool
    var commands: [[RowCommand]] = []
    let enabled: Bool
    let toggle: () -> Void
    let open: (ChipTarget) -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        let folds = fold.folds && enabled
        HStack(spacing: scale(Space.base)) {
            HStack(spacing: scale(Space.base)) {
                SidebarHeading(title)
                Spacer(minLength: scale(Space.tight))
            }
            .modifier(FoldOnTap(enabled: folds, action: toggle))
            .accessibilityLabel(title)
            .accessibilityValue(fold.folded ? "folded" : "")
            .modifier(RowCommandActions(groups: commands))
            if fold.folds {
                if fold.folded { StatusCountChips(counts: fold.counts, lead: fold.operatorChip, finished: fold.finished, open: open) }
                SectionFoldChevron(folded: fold.folded, hovering: hovering)
                    .contentShape(Rectangle())
                    .onTapGesture { if folds { toggle() } }
            }
        }
    }
}

/// The folded OPERATOR heading's application-issue button, shown while an Operator issue (blocked wake,
/// session failure, reply or log error) is active and the section is folded: `Notice.symbol` in `Palette.amber`,
/// matching `SignalsSheetRow`'s issue mark and kept visually distinct from pending user decisions
/// (`SectionDecisionsButton` and the needs-you attention chip). One click opens the Operator section at its row.
struct SectionOperatorIssueButton: View {
    let issue: String
    let enabled: Bool
    let open: () -> Void
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        Button(action: open) {
            Image(systemName: Notice<EmptyView>.symbol)
                .font(Typography.chip)
                .foregroundStyle(surface.isOnAccent ? surface.ink : Palette.amber)
                .frame(height: SidebarRowLayout.trailingSlot(scale))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .fixedSize()
        .help(issue)
        .accessibilityLabel("Operator issue")
        .accessibilityValue(issue)
    }
}

/// The OPERATOR heading's decisions button, left of its signals icon while any native decision waits
/// or is open for reconsideration: `checkmark.shield` and the count in `Typography.chip.tabular`, in
/// `Palette.amber` while decisions wait and the surface's secondary ink when only declined decisions
/// remain. One click opens `OperatorDecisionPanel`.
struct SectionDecisionsButton: View {
    static let symbol = "checkmark.shield"
    let waiting: Int
    let declined: Int
    let enabled: Bool
    let open: () -> Void
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    private var count: Int { waiting > 0 ? waiting : declined }

    /// "1 decision waiting", "2 decisions waiting", or "1 declined decision" when only declined remain.
    static func label(waiting: Int, declined: Int) -> String {
        if waiting > 0 { return "\(waiting) \(waiting == 1 ? "decision" : "decisions") waiting" }
        return "\(declined) declined \(declined == 1 ? "decision" : "decisions")"
    }

    /// Hover tooltip naming both counts when declined decisions also wait behind pending ones.
    static func help(waiting: Int, declined: Int) -> String {
        if waiting > 0 && declined > 0 {
            return "\(label(waiting: waiting, declined: 0)), \(declined) declined. Review Decisions…"
        }
        return "\(label(waiting: waiting, declined: declined)). Review Decisions…"
    }

    var body: some View {
        let label = Self.label(waiting: waiting, declined: declined)
        Button(action: open) {
            HStack(spacing: scale(Space.tight)) {
                Image(systemName: Self.symbol).font(Typography.chip)
                Text("\(count)").font(Typography.chip.tabular)
            }
            .foregroundStyle(waiting > 0 && !surface.isOnAccent ? Palette.amber : surface.secondaryInk)
            .frame(height: SidebarRowLayout.trailingSlot(scale))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .fixedSize()
        .help(Self.help(waiting: waiting, declined: declined))
        .accessibilityLabel(label)
        .accessibilityValue(waiting > 0 && declined > 0 ? "\(declined) declined" : "")
    }
}

/// A section heading's signals icon, left of its "+": the signals glyph and how many signals the section has, in the
/// "+"'s ink. Its click opens the section's signals sheet; VoiceOver says the count in words ("3 Operator signals").
struct SectionSignalsButton: View {
    let section: SidebarSection
    let count: Int
    /// The section's first failing source or skipped item (`SectionFold.signalIssue`): the icon and count turn
    /// `Palette.amber` and the hover says it.
    var issue: String? = nil
    let enabled: Bool
    let open: () -> Void
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    /// "1 Operator signal", "3 project signals".
    static func label(section: SidebarSection, count: Int) -> String {
        "\(count) \(section == .operator ? "Operator" : "project") \(count == 1 ? "signal" : "signals")"
    }

    var body: some View {
        let label = Self.label(section: section, count: count)
        Button(action: open) {
            HStack(spacing: scale(Space.tight)) {
                Image(systemName: AvatarGroupView.signalGlyph).font(Typography.chip)
                Text("\(count)").font(Typography.chip.tabular)
            }
            .foregroundStyle(issue != nil && !surface.isOnAccent ? Palette.amber : surface.secondaryInk)
            .frame(height: SidebarRowLayout.trailingSlot(scale))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .fixedSize()
        .help(issue ?? label)
        .accessibilityLabel(label)
        .accessibilityValue(issue ?? "")
    }
}

/// A section heading's disclosure chevron while the Operator's section and the projects fold into each other: a
/// macOS sidebar section's, in the trailing column before the heading's "+", shown folded and, open, only under
/// the pointer. The heading's click folds; the chevron is not a control of its own.
struct SectionFoldChevron: View {
    let folded: Bool
    let hovering: Bool
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        HeaderChevron(collapsed: folded)
            .frame(width: SidebarRowLayout.trailingSlot(scale), height: SidebarRowLayout.trailingSlot(scale))
            .opacity(folded || hovering ? 1 : 0)
            .accessibilityHidden(true)
    }
}

private extension VerticalAlignment {
    /// The heading's name's centre, carried out of the baseline-aligned name and tunnels so the heading centres the
    /// group on its name, as it does a name with no tunnels, whatever the chips below it reach.
    enum HeadingTitleCenter: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }
    static let headingTitleCenter = VerticalAlignment(HeadingTitleCenter.self)
}

/// A project header's disclosure chevron, in its surface's secondary ink unless it is given one.
struct HeaderChevron: View {
    let collapsed: Bool
    var ink: Color? = nil
    @Environment(\.surface) private var surface

    var body: some View {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
            .font(Typography.micro).foregroundStyle(ink ?? surface.secondaryInk)
    }
}

/// A project header's name, in its surface's ink — white on the selection. It cuts at its tail. With `floor`, beside its
/// tunnels, it stops at `minimumWidth` and counts as no wider than that when `ViewThatFits` asks, so a narrow heading
/// puts a tunnel behind `+n` before the name is past telling; without it, it can cut to nothing, as a heading whose
/// right side fills the row needs.
struct HeaderTitle: View {
    let text: String
    var floor = false
    @Environment(\.surface) private var surface
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        let title = Text(text).font(Typography.bodyEmphasis).foregroundStyle(surface.ink)
            .lineLimit(1).truncationMode(.tail)
        if floor {
            let least = Self.minimumWidth(of: text, scale: scale)
            title.frame(minWidth: least, idealWidth: least, alignment: .leading)
        } else {
            title
        }
    }

    /// The name's own width or `Size.headingNameMinimum`, whichever is less, at `scale`.
    static func minimumWidth(of text: String, scale: InterfaceScale) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = Typography.bodyEmphasis.scaled(by: scale).nsFont
        let own = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return min(own, scale(Size.headingNameMinimum))
    }
}

/// A project's SSH connection on its heading, after the name. Off it is its name alone, faint: nothing to report. Otherwise
/// its name follows its state's ring, so every mark a tunnel draws is a ring: connecting the background mark's dashed
/// ring, on a green ring and boxed, failed an amber ring whose hover chip carries ssh's reason, and its tooltip the same
/// in full. A click switches it. The hover chip lies on the badge's line, over its wash, and runs to the heading's
/// trailing edge, where it is cut, over the parts after it (the heading draws it, `drawingLaidHoverChips`): raised
/// above, the list row's clip cut it in half.
private struct ConnectionChip: View {
    let connection: SSHConnection
    let state: TunnelState
    /// The heading's width, in its coordinate space (`HeadingRow.space`).
    let headingWidth: CGFloat
    let toggle: () -> Void
    @Environment(\.interfaceScale) private var scale
    /// Where the chip starts in the heading.
    @State private var leading: CGFloat = 0
    #if DEBUG
    @Environment(\.seededHover) private var seededHover
    #endif

    var body: some View {
        Group {
            if state == .off {
                Badge(connection.name, help: help, style: .faint, accessibilityLabel: label, action: toggle)
            } else {
                Badge(connection.name, help: help, hoverChip: reason.map { connection.name + " · " + $0 },
                      hoverChipPlacement: .onLine, hoverChipMaxWidth: room, style: state == .on ? .boxed : .quiet,
                      accessibilityLabel: label, action: toggle) {
                    mark
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(HeadingRow.space)).minX } action: { leading = $0 }
        #if DEBUG
        .environment(\.badgeHoverSeeded, seededHover?.tunnel == connection.id)
        #endif
    }

    private var label: String { "SSH \(connection.name), \(spoken)" }

    /// From the hover chip's start, `Space.tight` before the badge's where its wash starts, to the heading's trailing
    /// edge, once both are measured.
    private var room: CGFloat? { headingWidth > leading ? headingWidth - leading + scale(Space.tight) : nil }

    @ViewBuilder private var mark: some View {
        let size = scale(Size.trailingGlyph)
        switch state {
        case .off: EmptyView()
        case .connecting: StatusMark(status: .background, size: size)
        case .on: Circle().inset(by: RingGeometry.inset(size)).stroke(Palette.green, lineWidth: RingGeometry.strokeWidth(size))
            .frame(width: size, height: size)
        case .failed: StatusMark(status: .needsInput, size: size)
        }
    }

    private var reason: String? { if case .failed(let reason) = state { reason } else { nil } }

    private var spoken: String {
        switch state {
        case .off: "off"
        case .connecting: "connecting"
        case .on: "on"
        case .failed(let reason): "failed: " + reason
        }
    }

    /// The tooltip; a failure's is its reason, whole.
    private var help: String {
        switch state {
        case .off: "Switch on \(connection.name) (\(connection.host))"
        case .failed(let reason): "\(reason)\nClick to try \(connection.name) (\(connection.host)) again."
        case .connecting, .on: "Switch off \(connection.name) (\(connection.host))"
        }
    }
}

/// A quiet Jira mark and total count opening every linked project in one menu. The final
/// "Edit Project…" action is disabled while the workspace is locked; links remain available.
private struct ProjectJiraBadgeView: View {
    let badge: ProjectJiraBadge
    let markInk: Badge.MarkInk
    let canChangeWorkspace: Bool
    let editProjects: () -> Void
    var body: some View {
        Badge(badge.label, icon: .brand(Palette.jira), help: badge.help, style: .quiet, markInk: markInk,
              accessibilityLabel: badge.accessibilityLabel) {
            ForEach(badge.items, id: \.url) { item in
                Button(item.title) { ExternalApps.open(link: item.url.absoluteString) }
            }
            Divider()
            Button("Edit Project…", action: editProjects).disabled(!canChangeWorkspace)
        }
    }
}

/// A header's mark, centred in a ``Size/avatar`` square so the name after it lines up with the avatars in
/// the rows below: a project's provider, or the Operator's glyph (`IconSource` alone). No tile behind it:
/// the header sits on the sidebar's own ground. A vendor's mark is drawn at ``logoSize`` in its colour, an
/// SF Symbol at ``glyphSize`` in the surface's secondary ink.
struct ProviderIcon: View {
    let source: IconSource
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    init(provider: Provider) { source = Self.source(of: provider) }
    init(_ source: IconSource) { self.source = source }

    /// A project's host as its header marks it, and New Signal's pickers with it.
    nonisolated static func source(of provider: Provider) -> IconSource {
        switch provider {
        case .gitlab: .gitlabTanuki
        case .github: .brand(Palette.github)
        case .git: .symbol("arrow.triangle.branch")
        case .none: .symbol("folder.fill")
        }
    }

    /// A signal's Start trigger source as its heading marks it.
    nonisolated static func source(of source: SignalTrigger.Source) -> IconSource {
        switch source {
        case .jira: .brand(Palette.jira)
        case .gitLab: .gitlabTanuki
        case .gitHub: .brand(Palette.github)
        case .schedule: .symbol("clock")
        case .operator: .symbol("checkmark.seal")
        case .person: .symbol("person")
        }
    }

    /// The GitLab and GitHub marks' drawn size, inside the ``Size/avatar`` square — neither `Size` nor
    /// `Typography` has a step this close without visibly shrinking or enlarging the logo.
    private static let logoSize: CGFloat = 13
    /// The plain SF Symbol fallbacks (no vendor mark): smaller than ``logoSize`` because a system
    /// glyph reads bigger than a custom logo at the same point size.
    private static let glyphSize: CGFloat = 10
    var body: some View {
        ZStack {
            switch source {
            case .symbol, .joinedBranches: Icon(source, size: scale(Self.glyphSize), tint: surface.secondaryInk)
            case .brand, .artwork: Icon(source, size: scale(Self.logoSize))
            }
        }.frame(width: scale(Size.avatar), height: scale(Size.avatar))
    }
}
