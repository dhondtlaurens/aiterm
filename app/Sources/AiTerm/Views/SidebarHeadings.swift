import SwiftUI
import AiTermUI
import AiTermCore

/// A project's heading, in the projects or in the Operator's section, draws its fold, mark, title and counts on one
/// grid. In the Operator's section it is a label over the tasks the Operator runs there: no "+", no menu, and its
/// click and ↩ fold it there alone (`AppController.toggleOperatorFold`), and its trailing slot carries its piece of the
/// Operator's status line: passed through, or a folded project's stop.
///
/// Right of the name, in either section (`trailingParts`): the counts while folded, under Projects the project's SSH
/// connections, the project's Jira badge, then the "+" or the status line's slot. The badge sits beside the "+" whatever
/// the name's length, so a list's badges share one column, and folding adds the counts left of it without moving it.
///
/// Each SSH connection is a chip that switches it (`ConnectionChip`), past three the rest behind a `+n` chip whose menu
/// lists them; the context menu lists them all, each checked while on. Their states are read from the project's own
/// `SSHTunnels` cell, so a tunnel's change redraws this heading alone.
struct HeadingRow: View, Equatable {
    let value: HeadingValue
    let controller: AppController
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value && lhs.controller === rhs.controller }
    @Environment(\.interfaceScale) private var scale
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
        HStack(spacing: scale(Space.base)) {
            HStack(spacing: scale(Space.base)) {
                HeaderChevron(collapsed: value.collapsed).frame(width: SidebarRowLayout.chevronWidth(scale))
                    .opacity(value.empty ? 0 : 1)
                ProviderIcon(value.mark)
                HeaderTitle(text: value.title)
                Spacer(minLength: scale(Space.tight))
                ForEach(parts.filter(\.folds), id: \.id) { part($0, markInk: details.markInk, commands: commands) }
            }
            .modifier(FoldOnTap(enabled: collapses, selected: selected, action: toggleCollapsed))
            .modifier(RowCommandActions(groups: commands))
            ForEach(parts.filter { !$0.folds }, id: \.id) { part($0, markInk: details.markInk, commands: commands) }
        }
        .frame(height: scale(Size.projectRow))
        .modifier(StatusLineOverlay(id: value.id, rows: value.isOperatorProject ? controller.rows : nil, reach: StatusLineReach.halfGap))
        .modifier(SidebarHeadingInset())
        .modifier(RowPill(selected: selected))
        .modifier(RowHelp(text: value.help))
        .modifier(RowCommandContextMenu(groups: commands))
        .task(id: value.id) {
            if case .project(let project, _, _) = value.kind {
                await controller.projects.loadDefaultBranchName(of: project)
            }
        }
    }

    /// One thing a heading draws right of its name.
    enum TrailingPart: Equatable {
        /// The status counts of a folded heading's rows (`StatusCountChips`).
        case counts
        /// One of a project's first SSH connections, under Projects.
        case connection(SSHConnection)
        /// The SSH connections past the first ones, behind one `+n` chip.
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

    /// The parts right of the name, leading to trailing; each only when it has something to draw.
    nonisolated static func trailingParts(of value: HeadingValue, showsJiraCount: Bool = true) -> [TrailingPart] {
        let project: Project, end: TrailingPart
        switch value.kind {
        case .project(let owner, _, _): (project, end) = (owner, .add)
        case .operatorProject(let owner): (project, end) = (owner, .statusLineSlot)
        }
        var parts: [TrailingPart] = []
        if value.collapsed, !value.counts.isEmpty || value.finished > 0 { parts.append(.counts) }
        if end == .add {
            let connections = project.sshConnections
            parts += connections.prefix(shownConnections).map(TrailingPart.connection)
            if connections.count > shownConnections { parts.append(.moreConnections(Array(connections.dropFirst(shownConnections)))) }
        }
        if let badge = ProjectJiraBadge.badge(for: project, showsCount: showsJiraCount) { parts.append(.jira(badge)) }
        return parts + [end]
    }

    /// The SSH connections a heading shows as chips before the rest go behind `+n`.
    nonisolated static let shownConnections = 3

    @ViewBuilder private func part(_ part: TrailingPart, markInk: Badge.MarkInk, commands: [[RowCommand]]) -> some View {
        switch part {
        case .counts:
            StatusCountChips(counts: value.counts, finished: value.finished)
        case .connection(let connection):
            ConnectionChip(connection: connection, state: controller.tunnels.state(of: connection.id, in: projectId)) {
                toggle(connection.id)
            }
        case .moreConnections(let rest):
            let states = controller.tunnels.states(of: projectId)
            Badge("+\(rest.count)", help: "More SSH connections", style: rest.contains { states[$0.id]?.isRunning == true } ? .boxed : .quiet,
                  accessibilityLabel: "\(rest.count) more SSH connections") {
                ForEach(rest) { connection in
                    Toggle(connection.name, isOn: Binding(get: { states[connection.id]?.isRunning == true },
                                                          set: { _ in toggle(connection.id) }))
                }
            }
        case .jira(let badge):
            ProjectJiraBadgeView(badge: badge, markInk: markInk, canChangeWorkspace: controller.canChangeWorkspace) {
                if let current = controller.state.project(id: projectId) { controller.sheets.presentJiraProjects(for: current) }
            }
        case .add:
            AddMenu(help: "New task, review or terminal", enabled: controller.canChangeWorkspace) {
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
                    if let current = controller.state.project(id: id) { controller.sheets.presentNewTask(project: current) }
                },
                 RowCommand(title: "New Review…", enabled: enabled && project.provider != .none) {
                    if let current = controller.state.project(id: id) { controller.sheets.presentNewReview(project: current) }
                },
                 RowCommand(title: "New Terminal…", enabled: enabled) {
                    if let current = controller.state.project(id: id) { controller.sheets.presentNewTerminal(project: current) }
                }],
                RowCommand.open(path: project.path),
                [RowCommand(title: "Edit Project…", enabled: enabled) {
                    if let current = controller.state.project(id: id) { controller.sheets.presentJiraProjects(for: current) }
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
            groups.append([
                RowCommand(title: "Move Up", enabled: enabled && canMoveUp) {
                    if controller.state.project(id: id) != nil { controller.projects.move(itemId: id, .up) }
                },
                RowCommand(title: "Move Down", enabled: enabled && canMoveDown) {
                    if controller.state.project(id: id) != nil { controller.projects.move(itemId: id, .down) }
                }
            ])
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
        let commands = Self.commands(kind: kind, paused: kind == .operator && controller.rows.operatorPaused, controller: controller)
        let addCommands = addCommands()
        let fold = kind == .operator ? controller.rows.operatorHeading : controller.rows.projectsHeading
        let title = kind == .operator ? (controller.rows.operatorPaused ? "Operator · paused" : "Operator") : "Projects"
        HStack(spacing: scale(Space.base)) {
            SectionFoldLabel(title: title, fold: fold, hovering: hovering, commands: commands,
                             enabled: controller.canChangeWorkspace, toggle: { controller.toggleOperatorOpen() },
                             open: { controller.openSection(kind, at: $0) })
            if fold.signals > 0 {
                SectionSignalsButton(section: kind, count: fold.signals, issue: fold.signalIssue, enabled: controller.canChangeWorkspace) {
                    controller.presentSignals(kind)
                }
            }
            switch kind {
            case .operator:
                AddMenu(help: "Operator actions", enabled: controller.canPresentNewSignal) {
                    RowCommandMenu(groups: addCommands)
                }
            case .projects:
                AddMenu(help: "Add project, signal or divider", enabled: controller.canChangeWorkspace) {
                    RowCommandMenu(groups: addCommands)
                }
            }
        }
        .frame(height: scale(Size.menuRow)).modifier(SidebarHeadingInset())
        .padding(.top, scale(Space.base)).padding(.bottom, scale(Space.tight))
        .onHover { hovering = $0 }
        .modifier(RowCommandContextMenu(groups: commands))
    }

    static func commands(kind: Kind, paused: Bool, controller: AppController) -> [[RowCommand]] {
        guard kind == .operator else { return [] }
        var commands = [RowCommand(title: paused ? "Resume Operator" : "Pause Operator", enabled: controller.canChangeWorkspace) {
            Task { await controller.signalController.setPaused(!controller.rows.operatorPaused) }
        }]
        if !controller.signalController.userDecisions.reviewable.isEmpty {
            commands.append(RowCommand(title: "Review Decisions…", enabled: controller.canChangeWorkspace) { controller.reviewOperatorDecisions() })
        }
        return [commands]
    }

    func addCommands() -> [[RowCommand]] {
        switch kind {
        case .operator:
            [[RowCommand(title: "New Signal…", enabled: controller.canPresentNewSignal) { controller.presentNewSignal(kind: .operator) }]]
        case .projects:
            [[RowCommand(title: "Add Project…", enabled: controller.canChangeWorkspace) { Task { await controller.projects.addProject() } },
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

/// A project header's disclosure chevron, in its surface's secondary ink.
struct HeaderChevron: View {
    let collapsed: Bool
    @Environment(\.surface) private var surface

    var body: some View {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
            .font(Typography.micro).foregroundStyle(surface.secondaryInk)
    }
}

/// A project header's name, in its surface's ink — white on the selection.
struct HeaderTitle: View {
    let text: String
    @Environment(\.surface) private var surface

    var body: some View {
        Text(text).font(Typography.bodyEmphasis).foregroundStyle(surface.ink)
            .lineLimit(1).truncationMode(.tail)
    }
}

/// A project's SSH connection on its heading: its name after its state's mark, quiet while off, connecting or failed and
/// boxed while on. Off is the idle ring, connecting the background mark's dashed ring, on a green disc, failed an amber
/// ring whose hover chip, ending at the chip's trailing edge, carries ssh's reason, and its tooltip the same in full
/// where the line runs past the sidebar. A click switches it.
private struct ConnectionChip: View {
    let connection: SSHConnection
    let state: TunnelState
    let toggle: () -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        Badge(connection.name, help: help, hoverChip: reason.map { connection.name + " · " + $0 },
              hoverChipAlignment: .trailing, style: state == .on ? .boxed : .quiet,
              accessibilityLabel: "SSH \(connection.name), \(spoken)", action: toggle) {
            mark
        }
    }

    @ViewBuilder private var mark: some View {
        let size = scale(Size.trailingGlyph)
        switch state {
        case .off: StatusMark(status: .idle, size: size)
        case .connecting: StatusMark(status: .background, size: size)
        case .on: Circle().fill(Palette.green).frame(width: size, height: size)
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
