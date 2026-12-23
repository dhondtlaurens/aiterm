import SwiftUI
import AiTermUI
import AiTermCore

/// The measurements every sidebar row shares, at the scale the row is drawn at.
enum SidebarRowLayout {
    /// Everything in the sidebar's trailing column — both "+" glyphs and a row's status mark —
    /// is ~10 pt of ink centred in a 20 pt click target, so they all share one centre line.
    static func trailingGlyph(_ scale: InterfaceScale) -> CGFloat { scale(Size.trailingGlyph) }
    static func trailingSlot(_ scale: InterfaceScale) -> CGFloat { scale(Size.slot) }
    /// A row insets that *ink* by `Space.base`, matching its own leading padding, so the glyphs end
    /// where the chevron and the project title start on the left. The slot is wider than its
    /// glyph, so it overhangs the row's padding by half the difference. Worked from the scaled
    /// parts rather than scaling the ×1 result, so the glyph's edge stays on the padding line.
    static func trailingInset(_ scale: InterfaceScale) -> CGFloat {
        scale(Space.base) - (trailingSlot(scale) - trailingGlyph(scale)) / 2
    }
    /// What `.listStyle(.sidebar)` puts at each side of its rows, at every scale.
    static let listInset: CGFloat = 16
    /// How far the list reaches past the sidebar at each side, so that its rows stand `Space.inset` from the edge, as the
    /// footer's do: the list style offers no smaller inset of its own.
    static func listOverhang(_ scale: InterfaceScale) -> CGFloat { listInset - scale(Space.inset) }
    /// What the list leaves above its first row, at every scale.
    static let listTopInset: CGFloat = 10
    /// How far the list reaches up under the title bar, so its first row stands `Space.base` below it.
    static func listRise(_ scale: InterfaceScale) -> CGFloat { listTopInset + RowDistance.within.above(scale) - scale(Space.base) }
    /// What the list leaves between two rows, half in each, at every scale.
    static let listGap: CGFloat = 8
    /// The project row's own leading disclosure chevron width.
    static func chevronWidth(_ scale: InterfaceScale) -> CGFloat { scale(Size.chevron) }
}

/// The add glyph of the OPERATOR and PROJECTS headings and a project's header, drawn identically wherever it appears; a
/// list row's gear is drawn the same way (`RowMenuButton`). `.borderlessButton` hands the label to
/// an AppKit pop-up button, which draws the same `Image` a point larger than a `Button` does;
/// `.button` + `.plain` keeps the menu's click and gives back the button's own rendering.
struct AddMenu<Items: View>: View {
    let help: String?
    let enabled: Bool
    /// Its ink at rest where it waits for the pointer, a project's; else the surface's secondary ink.
    var ink: Color? = nil
    @ViewBuilder let items: () -> Items
    @Environment(\.interfaceScale) private var scale
    /// A selected project header's "+" sits on the selection, in its secondary ink.
    @Environment(\.surface) private var surface

    var body: some View {
        Menu(content: items) {
            Image(systemName: "plus").font(Typography.label).foregroundStyle(ink ?? surface.secondaryInk)
        }
        .disabled(!enabled)
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(width: SidebarRowLayout.trailingSlot(scale), height: SidebarRowLayout.trailingSlot(scale))
        .help(help ?? "")
    }
}

extension DividerRow {
    /// A divider wired to the workspace it belongs to.
    init(entry: DividerEntry, controller: AppController) {
        let divider = entry.divider
        self.init(entry: entry,
                  enabled: controller.canChangeWorkspace,
                  rename: {
                      if let current = controller.state.items.first(where: { $0.id == divider.id })?.divider {
                          controller.panes.rename(divider: current)
                      }
                  },
                  move: { controller.projects.move(itemId: divider.id, $0) },
                  delete: {
                      if let current = controller.state.items.first(where: { $0.id == divider.id })?.divider {
                          controller.projects.removeDivider(current)
                      }
                  })
    }
}

extension DividerRow {
    /// A projects' divider in the Operator's section: the label alone, with no menu, carrying the status line in its
    /// trailing slot.
    init(label entry: DividerEntry, rows: SidebarProjection) {
        self.init(entry: entry, enabled: false, rename: {}, move: { _ in }, delete: {}, commandsShown: false, statusLine: rows)
    }
}

/// The pill a selectable row — a task, a terminal or the Operator's — is drawn in: its hover wash, its
/// selection fill, and the click that activates it. The hover lives here, in the row, so moving the
/// pointer redraws that row rather than the whole sidebar. `washed` is the Operator's row: its wash at
/// rest (`RowPill`). With `statusLine`, its piece of the Operator's status line runs down its trailing slot to the
/// row's edges, over the pill.
///
/// With `work`, its status mark is a button that opens the row on that work, in place: its header darkens, its tabs and
/// cards follow under it. The mark, the tabs and what folds in the pane are controls of their own, beside the row's one
/// element; a click anywhere else is the row's.
struct SelectableRow<Content: View, Spoken: ViewModifier>: View {
    let id: UUID
    let selected: Bool
    var washed = false
    var statusLine: SidebarProjection? = nil
    var work: RowWork? = nil
    /// What VoiceOver and the tooltip say of the row, without its mark's button and its pane.
    let spoken: Spoken
    let activate: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.interfaceScale) private var scale
    @State private var hovered: Bool = false
    @State private var headerHeight: CGFloat = 0
    @Environment(\.motionStill) private var motionStill
    #if DEBUG
    @Environment(\.seededHover) private var seededHover
    #endif

    init(id: UUID, selected: Bool, washed: Bool = false, statusLine: SidebarProjection? = nil, work: RowWork? = nil,
         spoken: Spoken = EmptyModifier(), activate: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.id = id; self.selected = selected; self.washed = washed; self.statusLine = statusLine; self.work = work
        self.spoken = spoken; self.activate = activate; self.content = content
    }

    /// The pointer's hover, or in a debug build a test's.
    private var drawsHover: Bool {
        #if DEBUG
        hovered || seededHover?.row == id
        #else
        hovered
        #endif
    }

    var body: some View {
        let shown = work?.shown, indent = scale(Space.section)
        // No taller than the list either, but for one too low to leave the pane its least room: that one scrolls the row.
        let limit = shown == nil ? .infinity : max(min(scale(Size.openRow), (work?.controller.activity.listHeight ?? .infinity) - 2 * scale(Space.gap)),
                                                   headerHeight + RowPaneDeck.leastHeight(scale))
        HeightLimit(limit: limit) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    header(indent: shown == nil ? 0 : indent)
                    if let shown, let work { RowPaneTabs(card: shown, activity: work.controller.activity) }
                }
                .surface(shown == nil ? RowPill.surface(selected: selected, hovered: drawsHover, washed: washed) : .header)
                .background(alignment: .bottom) { if shown != nil { Hairline() } }
                .background { if let work, shown != nil, motionStill != .snapshot { OpenRowFollower(activity: work.controller.activity, asked: work.controller.activity.asked) } }
                .anchorPreference(key: RowHeaderKey.self, value: .bounds) { $0 }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                if let shown, let work { RowPaneDeck(card: shown, activity: work.controller.activity, available: limit - headerHeight) }
            }
        }
        .modifier(StatusLineOverlay(id: id, rows: statusLine, trailing: SidebarRowLayout.trailingInset(scale)))
        .modifier(RowPill(selected: selected, hovered: drawsHover, washed: washed, open: shown != nil))
        // The pill is inset from the project row, so the indent goes *outside* the background —
        // painting it inside made the blue run all the way to the sidebar's edge. Selection is drawn
        // here too, not by the list: AppKit's own row highlight covers the whole row rect, which is
        // 26 pt wider on the leading edge and 8 pt taller than this pill. One painter, one rectangle.
        // An open row takes the indent in: its cards need the width.
        .padding(.leading, shown == nil ? indent : 0)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: activate)
        .allowsWindowActivationEvents()
        // Its work ended, or it is on its way out: nothing is left to show, and it stays closed when there is again.
        .onChange(of: work?.isOpen == true && shown == nil, initial: true) { _, emptied in
            if emptied { work?.controller.activity.close() }
        }
    }

    private func header(indent: CGFloat) -> some View {
        content()
            #if DEBUG
            .transformEnvironment(\.seededHover) { seed in
                if let row = seed?.row, row != id { seed = nil }
            }
            #endif
            .padding(.leading, scale(Space.base) + indent).padding(.trailing, SidebarRowLayout.trailingInset(scale))
            .padding(.vertical, scale(Space.base))
            .frame(minHeight: scale(Size.row))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityAction { activate() }
            .modifier(spoken)
            .overlayPreferenceValue(RowMarkKey.self) { mark in
                if let work, work.shown == nil, let mark { rowButton(work, over: mark) }
            }
            .overlayPreferenceValue(RowCloserKey.self) { closer in
                if let work, work.shown != nil, let closer { rowButton(work, over: closer) }
            }
    }

    private func rowButton(_ work: RowWork, over place: Anchor<CGRect>) -> some View {
        GeometryReader { proxy in
            let frame = proxy[place]
            RowMarkButton(work: work, size: frame.size).position(x: frame.midX, y: frame.midY)
        }
    }
}

/// The open row's chevron and everything after it to its status mark: what closes it.
private struct RowCloserKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private extension View {
    /// The trailing marks of an open row, which one button closes.
    func closes(_ open: Bool) -> some View { anchorPreference(key: RowCloserKey.self, value: .bounds) { open ? $0 : nil } }
}

/// Where an open row's button draws its chevron (`RowMarkButton`).
private struct ClosingChevronRoom: View {
    @Environment(\.interfaceScale) private var scale

    var body: some View { Color.clear.frame(width: scale(Space.tight) + scale(Size.chevron), height: SidebarRowLayout.trailingSlot(scale)) }
}

/// The open row's header, its tabs included, where its dark ground ends.
struct RowHeaderKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// A row's status mark as the button that opens the row on its work, over the mark's own slot, and closes it, over the
/// chevron before the marks too: one wash under all of it. Nothing for
/// a row with nothing to show: only a task at rest has to ask its history for that, and does so here, so a history that
/// moved redraws no row. Which tab it opens on is worked out by the click.
private struct RowMarkButton: View {
    let work: RowWork
    let size: CGSize
    @Environment(\.interfaceScale) private var scale
    @State private var hovered = false

    var body: some View {
        if work.shown != nil || work.card.hasNow || work.history != nil {
            let open = work.shown != nil, words = open ? "Close activity" : "Show activity"
            Button { if let offered = work.shown ?? work.history { work.controller.activity.toggle(work.source, on: offered.firstTab) } } label: {
                RoundedRectangle(cornerRadius: scale(Radius.chip)).fill(hovered ? Palette.badgeHovered : .clear)
                    .frame(width: size.width, height: size.height)
                    .overlay(alignment: .leading) {
                        if open {
                            Image(systemName: "chevron.up").font(Typography.micro).foregroundStyle(hovered ? Palette.text : Palette.muted)
                                .frame(width: scale(Size.chevron)).padding(.leading, scale(Space.tight))
                        }
                    }
                    .contentShape(Rectangle().inset(by: -scale(Space.tight)))
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .help(words)
            .accessibilityLabel(words)
        }
    }
}

/// A whole row's tooltip, put on only when there is one. A `.help` around the row wins over every `.help` inside it,
/// an empty one included, which then shows nothing: the badges' own tooltips (a ticket's link, "Merged · …") would
/// never appear.
struct RowHelp: ViewModifier {
    let text: String
    func body(content: Content) -> some View {
        if text.isEmpty { content } else { content.help(text) }
    }
}

/// The pill a selectable sidebar row is drawn in — a task's, a terminal's, the Operator's, a project's
/// header: the neutral selection (`Palette.selected`, edged inside in `Palette.selectedEdge`), else the hover
/// wash, behind the row's own padding. It declares the ground everything inside reads (`surface`). A `washed`
/// row, the Operator's, wears `Palette.operatorRow` at rest and `Palette.badgeHovered` hovered, in the
/// hover wash's place; selection replaces either, as it does the hover.
struct RowPill: ViewModifier {
    let selected: Bool
    var hovered = false
    var washed = false
    /// The row stands open on its work: a dark header over the pane's surface, edged firmly while it is selected.
    var open = false
    @Environment(\.interfaceScale) private var scale

    /// The ground the row declares: `.selected` selected, `.hover` or `.washedHover` hovered, `.washed` at rest on the
    /// Operator's.
    static func surface(selected: Bool, hovered: Bool, washed: Bool) -> Surface {
        if selected { return .selected }
        if washed { return hovered ? .washedHover : .washed }
        return hovered ? .hover : .sidebar
    }

    /// The pill's fill, under the row's own padding.
    static func fill(selected: Bool, hovered: Bool, washed: Bool) -> Color {
        if selected { return Palette.selected }
        if washed { return hovered ? Palette.badgeHovered : Palette.operatorRow }
        return hovered ? Palette.rowHover : .clear
    }

    func body(content: Content) -> some View {
        content
            // `.hover`, not `.sidebar`, while the row is merely hovered: `AvatarGroupView`'s ring reads
            // `Surface.occludingBackground`, which is `Palette.rowHoverSolid` for `.hover` (the washed row's
            // solids for `.washed` and `.washedHover`, the selection's for `.selected`). The marks on a row
            // (`StatusMark`, `TaskRowMarkView`) and a badge's colours branch only on `isOnAccent`, which no
            // row ground is: a selected row keeps every mark's colour.
            .surface(Self.surface(selected: selected, hovered: hovered, washed: washed))
            .backgroundPreferenceValue(RowHeaderKey.self) { header in
                if open {
                    let shape = RoundedRectangle(cornerRadius: scale(Radius.panel))
                    GeometryReader { proxy in
                        VStack(spacing: 0) {
                            Palette.sidebarFooter.frame(height: header.map { proxy[$0].height } ?? scale(Size.row))
                            Palette.surface
                        }
                    }
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(selected ? Palette.borderStrong : Palette.border, lineWidth: Hairline.thickness) }
                } else {
                    let pill = RoundedRectangle(cornerRadius: scale(Radius.control))
                    pill.fill(Self.fill(selected: selected, hovered: hovered, washed: washed))
                        .overlay { if selected { pill.strokeBorder(Palette.selectedEdge, lineWidth: 1) } }
                }
            }
    }
}

/// A default accessibility action that is there only while `enabled`: unlike a menu item, an action
/// cannot be greyed, only left out.
struct DefaultAccessibilityAction: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if enabled { content.accessibilityAction(.default, action) } else { content }
    }
}

/// A sidebar row's title, in its surface's ink — white on the selection — read from the ground
/// `SelectableRow` declares, not worked out from a `selected` flag. `dimmed` draws it in the
/// secondary ink, as a row on its way out has it.
struct RowTitle: View {
    let text: String
    var dimmed = false
    /// Tabular figures for a title whose digits change, such as the Operator row's counts.
    var tabular = false
    /// Set a step heavier, as unread mail is: the row waits on you.
    var waits = false
    @Environment(\.surface) private var surface

    init(_ text: String, dimmed: Bool = false, tabular: Bool = false, waits: Bool = false) {
        self.text = text; self.dimmed = dimmed; self.tabular = tabular; self.waits = waits
    }

    var body: some View {
        let style = waits ? Typography.bodyWaiting : Typography.body
        return Text(text).font(tabular ? style.tabular : style).foregroundStyle(dimmed ? surface.secondaryInk : surface.ink)
            .lineLimit(1)
    }
}

/// One task or review: its agents, title, badges, branch and any window or worker status.
/// A signal's task offers Take Over; a task you own has the usual task menu.
struct TaskRowView: View {
    let row: TaskRow
    let controller: AppController
    @Environment(\.interfaceScale) private var scale
    @Environment(\.motionStill) private var motionStill
    #if DEBUG
    @Environment(\.rowBodyCounter) private var bodyCounter
    #endif

    var body: some View {
        #if DEBUG
        let _ = bodyCounter?.count(row.id)
        #endif
        // Each read for this row alone, so another row's selection, removal, checkout, thread count or
        // done ticket redraws that row and not this one.
        let selected = controller.focus.isSelected(row.id)
        let missing = controller.checkouts.isMissing(row.id)
        let removal = controller.teardown.state(of: row.id), removing = removal?.inProgress == true
        let caption = TaskRowCaption(removal: removal, missing: missing, operatorLine: row.operatorLine)
        let badges = TaskRowBadges(row: row, details: controller.preferences.badgeDetails,
                                   threads: controller.reviewThreads.threads(of: row.id),
                                   ticketDone: controller.ticketsDone.isDone(row.id))
        let commands = commands(removing: removing)
        // Removing or archiving spins, whatever the row's own mark.
        let mark = removing ? TaskRowMark.status(.working) : row.mark
        // The same work is inspectable while the agent works or asks for input, including
        // driven rows. A removal spinner offers none.
        let card = RowActivity.eligible(row.backgroundCard, source: .task(row.id), controller: controller)
        let work = RowWork(card, source: .task(row.id), controller: controller), open = work.shown != nil
        let voiceOver = TaskRowAccessibility(row: row, missing: missing, removing: removing, card: card,
                                             detail: caption.progress ?? caption.note?.text ?? row.operatorLine?.tooltip)
        // A task a signal started wears the disc, whose card the projection resolves only while it is open; a row on
        // its way out keeps the disc and offers no card, as it offers no jobs.
        let signalCard: (() -> SignalCard?)? = row.startedBySignal == nil || removing ? nil : { [rows = controller.rows, id = row.id] in
            rows.signalCard(for: .task(id))
        }
        // A row being removed is not activated: its window is closing, or gone.
        let activate: () -> Void = { if !removing { controller.choose(task: row.id) } }
        let spoken = TaskRowSpoken(words: voiceOver, history: controller.history, task: row.id, commands: commands)
        SelectableRow(id: row.id, selected: selected, statusLine: controller.rows, work: work, spoken: spoken, activate: activate) {
            SidebarRowContent(avatars: row.avatars, signalDisc: row.startedBySignal != nil) {
                VStack(alignment: .leading, spacing: scale(Space.tight)) {
                    RowTitle(row.title, dimmed: removing, waits: !removing && row.mark.waitsOnYou)
                    if let progress = caption.progress {
                        // In the badge line's place and at its height, so the row keeps its own.
                        HelpText(progress, fixedVerticalSize: false).frame(height: scale(Size.chip))
                    } else {
                        // Ticket, merge request, editor, then the branch — the badges in the order they
                        // are reached for, the branch last because it is the one thing that truncates.
                        // A badge never squeezes, so a row too narrow for all of them draws the fullest
                        // fit that still leaves the status mark its slot (`TaskRowBadges.fits`), ahead of
                        // the branch, which shortens in what is left.
                        HStack(spacing: 0) {
                            ViewThatFits(in: .horizontal) {
                                // "Absent, not disabled": no VS Code, no badge.
                                ForEach(badges.fits(editor: ExternalApps.vscode != nil), id: \.self) { fit in
                                    badgeLine(fit, of: badges, beforeBranch: !row.branch.name.isEmpty)
                                }
                            }
                            .layoutPriority(1)
                            BranchLabelView(label: row.branch, showsHelp: false)
                        }
                    }
                    // Error captions follow the same rules under projects and signals.
                    if let note = caption.note {
                        HelpText(note.text, tone: note.warns ? .warning : .secondary, fixedVerticalSize: false).lineLimit(1)
                    }
                }
            } mark: {
                // The status mark's spinner: the row's agents went with its window. An ended driven task's is the
                // check, a paused one's the pause sign. The agents of the task's helper tabs (a psg review's
                // reviewers) stand `Space.tight` before it. Only the status mark's slot opens the row; the open one's
                // chevron stands before both, so neither moves.
                HStack(spacing: scale(Space.tight)) {
                    if open { ClosingChevronRoom() }
                    if !row.helperAvatars.marks.isEmpty {
                        AvatarGroupView(group: row.helperAvatars, markSize: Size.vendorMark, alignment: .trailing)
                    }
                    TaskRowMarkView(mark: mark, size: SidebarRowLayout.trailingGlyph(scale), beckons: true).markSlot()
                }
                .closes(open)
            }
            .signalCard(signalCard, source: .task(row.id), activate: activate, commands: commands)
        }
        // The arrows step over it, as over a header: its window is closing, or gone.
        .selectionDisabled(removing)
        .modifier(RowCommandContextMenu(groups: commands))
    }

    func commands(removing: Bool) -> [[RowCommand]] {
        let enabled = controller.canChangeWorkspace && !removing
        var groups: [[RowCommand]] = []
        if row.underOperator {
            groups.append([RowCommand(title: "Take Over", enabled: enabled) {
                Task { if controller.state.task(id: row.id) != nil { await controller.takeOver(row.id) } }
            }])
        }
        groups.append([RowCommand(title: "Rename…", enabled: enabled) {
            if let current = controller.state.task(id: row.id) { controller.panes.rename(task: current) }
        }])
        var open = RowCommand.open(path: row.worktreePath)
        if let url = row.jiraUrl {
            open.append(RowCommand(title: row.ticketIsGitLabIssue ? "Open in GitLab" : "Open in Jira") { ExternalApps.open(link: url) })
        }
        groups.append(open)
        if !row.underOperator {
            groups.append([
                RowCommand(title: "Move Up", enabled: enabled && row.canMove(.up)) { move(.up) },
                RowCommand(title: "Move Down", enabled: enabled && row.canMove(.down)) { move(.down) }
            ])
        }
        groups.append([
            RowCommand(title: "Archive \(row.kindName)", enabled: enabled) {
                Task { if let current = controller.state.task(id: row.id) { try? await controller.teardown.archive(current, consent: .ask) } }
            },
            RowCommand(title: "Remove \(row.kindName)…", role: .destructive, enabled: enabled) {
                Task { if let current = controller.state.task(id: row.id) { try? await controller.teardown.remove(current, consent: .ask) } }
            }
        ])
        return groups
    }

    private func move(_ step: MoveStep) {
        guard controller.teardown.state(of: row.id)?.inProgress != true else { return }
        controller.projects.move(taskId: row.id, step)
    }

    /// One fit of the badge line. Quiet badges carry no box, so `Space.gap` is what keeps them apart,
    /// and the last of them from the branch.
    private func badgeLine(_ fit: TaskRowBadges.Fit, of badges: TaskRowBadges, beforeBranch: Bool) -> some View {
        HStack(spacing: scale(Space.gap)) {
            QuietBadgeLine(ticket: fit.ticket ? badges.ticket.map { QuietBadgeValue($0, ticket: true, markInk: badges.markInk) } : nil,
                           request: fit.mergeRequest ? badges.mergeRequest.map { QuietBadgeValue($0, ticket: false, markInk: badges.markInk) } : nil,
                           sharesMark: badges.sharesGitLabMark, showsHelp: false)
            // Off its base it extends to `+12 −3` unless Settings has turned that off or the row is too
            // narrow. No tooltip: the base and the counts are VoiceOver's; a click opens the worktree.
            if fit.editor != .none {
                Badge(icon: .brand(Palette.vscode), diff: fit.editor == .diff ? badges.diff : nil,
                      style: .quiet, markInk: badges.markInk, accessibilityLabel: badges.editorHelp) {
                    ExternalApps.openInVSCode(path: row.worktreePath)
                }
            }
        }
        .padding(.trailing, beforeBranch && !fit.wearsNone ? scale(Space.gap) : 0)
    }

}

/// What a task row's one element says and does for VoiceOver, its tooltip included.
private struct TaskRowSpoken: ViewModifier {
    let words: TaskRowAccessibility
    let history: TaskHistory
    let task: UUID
    let commands: [[RowCommand]]

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(words.label)
            .accessibilityValue(words.value)
            .modifier(TaskHistoryContent(history: history, task: task))
            .modifier(RowCommandActions(groups: commands))
            .accessibilityHint(Text(words.hint))
            .modifier(RowHelp(text: words.help))
    }
}

/// A terminal row's.
private struct TerminalRowSpoken: ViewModifier {
    let name: String
    let value: String
    let commands: [[RowCommand]]

    func body(content: Content) -> some View {
        content.accessibilityLabel(name).accessibilityValue(value).modifier(RowCommandActions(groups: commands))
    }
}

extension View {
    /// A status mark in its slot of the trailing column, whose middle the row's button and the status line aim at.
    func markSlot() -> some View { modifier(MarkSlot()) }
}

private struct MarkSlot: ViewModifier {
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        let slot = SidebarRowLayout.trailingSlot(scale)
        content.frame(width: slot, height: slot).anchorPreference(key: RowMarkKey.self, value: .bounds) { $0 }
    }
}

extension QuietBadgeValue {
    /// A task row's ticket or merge-request link as its quiet badge: the vendor's mark, the link's words and corner,
    /// and a click that opens it.
    init(_ link: TaskRowBadges.Link, ticket: Bool, markInk: Badge.MarkInk) {
        self.init(label: link.label,
                  icon: .brand(ticket ? (link.host == .gitLab ? Palette.gitlab : Palette.jira) : (link.host ?? .gitLab).brand),
                  help: link.help, suffix: link.threads, isMerged: link.isMerged, corner: link.corner, hoverChip: link.hoverChip,
                  accessibilityLabel: link.accessibilityLabel,
                  markInk: markInk, action: link.url.map { url in { ExternalApps.open(link: url) } })
    }
}

/// A terminal is selectable exactly like a task and drawn like one: two lines, the branch on its own
/// line behind the VS Code badge. Its avatars and status mark are live too: they follow whatever is
/// running in the terminal's own window — the model substitutes a single shell mark when there are
/// no agent sessions.
struct TerminalRowView: View {
    let row: TerminalRow
    let terminal: TerminalItem?
    let project: Project
    let controller: AppController
    @Environment(\.interfaceScale) private var scale
    #if DEBUG
    @Environment(\.rowBodyCounter) private var bodyCounter
    #endif

    var body: some View {
        #if DEBUG
        let _ = bodyCounter?.count(row.id)
        #endif
        let selected = controller.focus.isSelected(row.id)
        let commands = commands()
        let card = RowActivity.eligible(row.backgroundCard, source: .terminal(row.id), controller: controller)
        let work = RowWork(card, source: .terminal(row.id), controller: controller), open = work.shown != nil
        let activate: () -> Void = { if let terminal { controller.choose(.terminal(terminal.id)) } }
        let spoken = TerminalRowSpoken(name: row.name, value: card.accessibilityValue(status: row.status), commands: commands)
        SelectableRow(id: row.id, selected: selected, work: work, spoken: spoken, activate: activate) {
            SidebarRowContent(avatars: row.avatars) {
                VStack(alignment: .leading, spacing: scale(Space.tight)) {
                    RowTitle(row.name, waits: row.status == .needsInput || row.status == .done)
                    HStack(spacing: scale(Space.gap)) {
                        if ExternalApps.vscode != nil {
                            Badge(icon: .brand(Palette.vscode), help: "Open in VS Code", style: .quiet,
                                  markInk: controller.preferences.badgeDetails.markInk) {
                                ExternalApps.openInVSCode(path: project.path)
                            }
                        }
                        BranchLabelView(label: row.branch).layoutPriority(1)
                    }
                }
            } mark: {
                HStack(spacing: scale(Space.tight)) {
                    if open { ClosingChevronRoom() }
                    StatusMark(status: row.status, size: SidebarRowLayout.trailingGlyph(scale), beckons: true).markSlot()
                }
                .closes(open)
            }
        }
        .modifier(RowCommandContextMenu(groups: commands))
    }

    func commands() -> [[RowCommand]] {
        guard terminal != nil else { return [] }
        let enabled = controller.canChangeWorkspace
        return [
            [RowCommand(title: "Rename…", enabled: enabled) {
                if let current = controller.state.terminal(id: row.id) { controller.panes.rename(terminal: current) }
            }],
            RowCommand.open(path: project.path),
            [RowCommand(title: "Remove Terminal", role: .destructive, enabled: enabled) {
                if let current = controller.state.terminal(id: row.id) { controller.terminals.close(terminal: current) }
            }]
        ]
    }
}

#if DEBUG
/// Counts row and section-heading bodies for hosted work budgets. Each test host supplies
/// its own counter; normal app presentations leave it unset.
@MainActor
final class RowBodyCounter {
    private(set) var counts: [UUID: Int] = [:]
    private(set) var headings: [String: Int] = [:]
    /// The status line's cells (`StatusLineCell`), by row id.
    private(set) var lines: [UUID: Int] = [:]
    func count(_ id: UUID) { counts[id, default: 0] += 1 }
    func countHeading(_ name: String) { headings[name, default: 0] += 1 }
    func countLine(_ id: UUID) { lines[id, default: 0] += 1 }
    func reset() { counts = [:]; headings = [:]; lines = [:] }
}

private struct RowBodyCounterKey: EnvironmentKey { static let defaultValue: RowBodyCounter? = nil }

extension EnvironmentValues {
    var rowBodyCounter: RowBodyCounter? {
        get { self[RowBodyCounterKey.self] }
        set { self[RowBodyCounterKey.self] = newValue }
    }
}

/// A debug fixture can paint a row's hover or a heading tunnel badge's by identity, or pass the real signal-card hover
/// state to a directly hosted row. Seeding the pill alone never opens a card. A row stands open through its controller's
/// `RowActivity`.
struct SeededHover {
    var row: UUID? = nil
    var signalCard: SignalCardHover? = nil
    /// The SSH connection whose heading badge is hovered, its hover chip up (`badgeHoverSeeded`).
    var tunnel: UUID? = nil
}

private struct SeededHoverKey: EnvironmentKey { static let defaultValue: SeededHover? = nil }

extension EnvironmentValues {
    var seededHover: SeededHover? {
        get { self[SeededHoverKey.self] }
        set { self[SeededHoverKey.self] = newValue }
    }
}
#endif

/// `TaskRowMark` drawn: a ring for a state that can still move (`StatusMark`), a disc for one that holds
/// (`SettledMark`): the green check once the Operator's work on the task ended, the pause disc while paused. A
/// selected row is neutral, so every mark keeps its colours. Decorative: the row's value reads the line.
/// A row's mark `beckons`: a ring that waits on you glows there (`StatusMark.beckons`); a chip's or a card's does not.
struct TaskRowMarkView: View {
    let mark: TaskRowMark
    let size: CGFloat
    var beckons = false

    var body: some View {
        switch mark {
        case .status(let status): StatusMark(status: status, size: size, beckons: beckons)
        case .ended: SettledMark(.finished, size: size)
        case .pauseSign: SettledMark(.paused, size: size)
        }
    }
}
