import AppKit
import SwiftUI
import AiTermUI
import AiTermCore

/// The instant and calendar the usage footer reads its reset times against. Unset, the footer uses
/// the wall clock and the user's calendar; the snapshot harness pins both so the labels it draws
/// do not move with the time of day, the weekday or the machine's time zone.
struct FooterClock {
    var now: Date
    var calendar: Calendar
}

/// Why continuous motion is held still. Snapshot arcs retain their captured pose; Reduce Motion
/// retains its existing half-circle. A single value stops decoding and transitions in either case.
enum MotionStill: Equatable, Sendable {
    case reduceMotion
    case snapshot
}

private struct MotionStillKey: EnvironmentKey { static let defaultValue: MotionStill? = nil }

private struct FooterClockKey: EnvironmentKey { static let defaultValue: FooterClock? = nil }

extension EnvironmentValues {
    var motionStill: MotionStill? {
        get { self[MotionStillKey.self] }
        set { self[MotionStillKey.self] = newValue }
    }

    var footerClock: FooterClock? {
        get { self[FooterClockKey.self] }
        set { self[FooterClockKey.self] = newValue }
    }
}

struct SidebarView: View {
    @State private var signalCards = SignalCardPresenter()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.motionStill) private var motionStill

    /// The native titlebar band, outside the scrolling list. AppKit supplies its height: it is
    /// window chrome, so the sidebar's interface scale must not change it.
    private static var titlebarHeight: CGFloat { NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height }

    /// Every view below reads the controller directly: with Observation each one re-renders for the
    /// properties it read, not for every change. So the toast, the sheet and the footer are views of
    /// their own — read here, any of them would re-run this body on every change to it. The list
    /// reads `controller.rows`, which changes only when a row does: not the workspace, whose sidebar
    /// frame and remembered choices no row draws.
    let controller: AppController

    /// One entry's rows, in the order the list draws them, after the Operator's: a divider, or a
    /// project's header and — open — its terminals, then its tasks. The snapshots stack the same rows, since
    /// `ImageRenderer` cannot draw a `List`, so they cannot show another order.
    @ViewBuilder static func rows(of entry: SidebarEntry, in rows: SidebarProjection, controller: AppController) -> some View {
        switch entry {
        case .divider(let divider):
            DividerRow(entry: divider, controller: controller).standing(rows.distance(of: divider.divider.id)).selectionDisabled()
        case .project(let section):
            // On the arrow path, as a Finder outline's folders are; a divider is not.
            HeadingRow(value: HeadingValue(section), controller: controller).equatable()
                .standing(rows.distance(of: section.project.id)).tag(section.project.id)
            if !section.collapsed {
                ForEach(section.terminals) { row in
                    TerminalRowView(row: row, terminal: rows.terminals[row.id], project: section.project, controller: controller)
                        .standing(.within).tag(row.id)
                }
                taskRows(of: section, in: rows, controller: controller)
            }
        }
    }

    /// A project's task rows, as the list draws them under its terminals: what the removal
    /// snapshots stack on their own.
    @ViewBuilder static func taskRows(of section: ProjectSection, in rows: SidebarProjection, controller: AppController) -> some View {
        ForEach(section.tasks) { row in
            TaskRowView(row: row, controller: controller)
                .standing(.within).tag(row.id)
        }
        // Where what each draft creates will land: under the tasks.
        ForEach(section.drafts) { row in
            DraftRowView(row: row, project: section.project.name, controller: controller).standing(.within).tag(row.id)
        }
    }

    /// The OPERATOR heading and, while its section is open (`SidebarProjection.operatorOpen`), what it holds, as the
    /// list draws them above the projects: the Operator's row — left out while it has no unfinished work or attention
    /// (`SignalOperatorRowValue.shown`) — then each project it runs a task of, its heading and, unfolded, those tasks,
    /// with the projects' dividers between them as labels. The section heading and the dividers are off the arrow path;
    /// the rest is on it, the Operator's row using the fixed `OperatorSession.rowID` and a project's heading
    /// `OperatorSession.projectRowID`, apart from the project's own heading.
    @ViewBuilder static func operatorRows(in rows: SidebarProjection, controller: AppController) -> some View {
        SectionHeading(controller: controller, kind: .operator).standing(.within).selectionDisabled()
        // A signal's form, where its tasks will be.
        ForEach(rows.operatorOpen ? rows.operatorDrafts : []) { row in
            DraftRowView(row: row, project: nil, controller: controller).standing(.within).tag(row.id)
        }
        ForEach(rows.operatorOpen && rows.signalOperator.shown ? [rows.signalOperator] : []) { value in
            SignalOperatorRow(value: value, controller: controller).standing(.within).tag(value.id)
        }
        ForEach(rows.operatorOpen ? rows.operatorEntries : []) { entry in
            switch entry {
            case .divider(let divider):
                DividerRow(label: divider, rows: rows).standing(rows.distance(of: divider.id)).selectionDisabled()
            case .project(let section):
                let heading = HeadingValue(operatorSection: section)
                HeadingRow(value: heading, controller: controller).equatable().standing(rows.distance(of: heading.id)).tag(heading.id)
                if !section.collapsed {
                    ForEach(section.tasks) { row in
                        TaskRowView(row: row, controller: controller).standing(.within).tag(row.id)
                    }
                }
            }
        }
    }

    /// The PROJECTS heading and, unless they are folded while the Operator's section is open, every entry's rows:
    /// what the list draws under the Operator's, and the snapshots stack.
    @ViewBuilder static func projectRows(in rows: SidebarProjection, controller: AppController) -> some View {
        SectionHeading(controller: controller, kind: .projects).standing(rows.projectsDistance).selectionDisabled()
        // Seen also while the projects are folded: what is unsaved never waits out of sight.
        ForEach(rows.unsavedSettings) { row in SettingsRowView(row: row, controller: controller).standing(.within).tag(row.id) }
        if !rows.operatorOpen {
            ForEach(rows.projectDrafts) { row in DraftRowView(row: row, project: nil, controller: controller).standing(.within).tag(row.id) }
            if !rows.hasProjects { SidebarEmptyState(controller: controller).standing(.within).selectionDisabled() }
            ForEach(rows.entries) { Self.rows(of: $0, in: rows, controller: controller) }
            // A project being added stands where it will land.
            ForEach(rows.newProjectDrafts) { row in DraftRowView(row: row, project: nil, controller: controller).standing(.within).tag(row.id) }
        }
    }

    var body: some View {
        let scale = controller.preferences.interfaceSize.scale
        let rows = controller.rows
        VStack(spacing: 0) {
            Color.clear.frame(height: Self.titlebarHeight).accessibilityHidden(true)
            SidebarBanners(controller: controller)
            SidebarListViewport {
                ScrollViewReader { scroller in
                    List(selection: selection) {
                        Self.operatorRows(in: rows, controller: controller)
                        .listRowSeparator(.hidden)
                        Self.projectRows(in: rows, controller: controller)
                        .listRowSeparator(.hidden)
                    }
                    .listStyle(.sidebar)
                    // System Settings' sidebar icon size sets the list's least row height, which at medium is taller than
                    // a heading's row. The app has its own interface sizes.
                    .environment(\.sidebarRowSize, .small)
                    // Selection is drawn by the row so it can stay blue while iTerm2 is key. The table
                    // still owns keyboard navigation; only its focus-dependent gray highlight is hidden.
                    .scrollContentBackground(.hidden)
                    .background(NativeRowHighlight.off)
                    .background(OverlayScroller(overhang: SidebarRowLayout.listOverhang(scale)))
                    .background(SectionCrossing { controller.crossSections(down: $0) })
                    // A plain ↩: ⌘↩ is the sheets' commit key, not the list's.
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.isEmpty else { return .ignored }
                        controller.activateSelection()
                        return .handled
                    }
                    // Escape closes the row that stands open.
                    .onKeyPress(.escape, phases: .down) { press in
                        guard press.modifiers.isEmpty, controller.activity.open != nil else { return .ignored }
                        controller.activity.close()
                        return .handled
                    }
                    // → opens the selected row on its work, as a Finder outline's does; ← and → then move among its tabs.
                    .onKeyPress(keys: [.leftArrow, .rightArrow], phases: .down) { press in
                        guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
                        return controller.stepActivity(press.key == .rightArrow ? 1 : -1) ? .handled : .ignored
                    }
                    // On the list, not a menu command: a menu's key equivalent would beat a text field's
                    // own ⌘⌫ — delete to the line's start — in every sheet and field of the app. ⌫ arrives
                    // as U+007F: `KeyEquivalent.delete` is U+0008, which a key press never matches.
                    .onKeyPress("\u{7F}", phases: .down) { press in
                        guard press.modifiers == .command else { return .ignored }
                        // The question is asked a turn later, never inside SwiftUI's key handler, where
                        // an alert run modally came up without its "Delete local branch" checkbox
                        // (`Prompter`).
                        Task { await controller.removeSelection() }
                        return .handled
                    }
                    .background(SidebarScrollFollower(focus: controller.focus) { selection in
                        // A row in the folded section opens it first, folding the other.
                        controller.reveal(selection)
                        // The main run loop runs this block on the main thread, where the proxy lives.
                        nonisolated(unsafe) let proxy = scroller
                        RunLoop.main.perform { MainActor.assumeIsolated { proxy.scrollTo(selection.id) } }
                    })
                    .padding(.horizontal, -SidebarRowLayout.listOverhang(scale))
                    .padding(.top, -SidebarRowLayout.listRise(scale))
                }
            }
            // List's native scroll-edge extension must not paint a row or its selection into the
            // reserved titlebar band, even while rubber-banding or scrolling a selected row up.
            .clipped()
            .background(SidebarListProbe(presenter: signalCards, controller: controller))
            SidebarFooterHost(controller: controller)
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .bottom) { SidebarToast(controller: controller) }
        .frame(minWidth: scale(Size.sidebarMinWidth))
        .background(Palette.sidebar)
        .tint(Palette.accent)
        .interfaceScale(scale)
        // Declared, not defaulted: a component outside a row — the header, a divider, the footer —
        // otherwise read `.sheet`, the default for everything away from the sidebar.
        .surface(.sidebar)
        .environment(\.signalCardPresenter, signalCards)
        .background { SidebarSheetPresenter(controller: controller) }
        // A fixture root can already have pinned motion. Do not overwrite its captured pose.
        .environment(\.motionStill, motionStill ?? (reduceMotion ? .reduceMotion : nil))
    }

    /// Written by the list's own arrow keys, so a change peeks at the row's window. A click then
    /// commits through the row's tap.
    private var selection: Binding<UUID?> {
        Binding(get: { controller.focus.selection?.id }, set: { id in
            // Settings' row goes as the last edit is put back, and the list then says that nothing is selected. Settings is
            // still what is shown.
            if id == nil, case .list? = controller.focus.selection { return }
            controller.focus.peek(id: id)
        })
    }
}

/// With no connection banner, the list meets the titlebar's safe-area edge. A native list in the
/// window's host then extends its scroll view under the controls, even when SwiftUI clips it.
/// Its own host keeps the viewport inside the space the sidebar gave it; the sidebar owns the band.
private struct SidebarListViewport<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: Content

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(content.environment(\.self, context.environment)))
        host.safeAreaRegions = []
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ host: NSHostingView<AnyView>, context: Context) {
        host.rootView = AnyView(content.environment(\.self, context.environment))
    }
}

/// The sidebar's foot, SYSTEM over USAGE. The vendor rows are worked out here, from the usage,
/// whether Claude's status line is AiTerm's, and the minute; the selected row's context row and the
/// Mac's rows in ``SelectedRowSidebarFooter``, which alone reads the tabs, the context fills, the
/// selection, the Mac's readings and Backpack Mode — so a session event or a 5 s sample redraws the
/// footer without working out the vendor rows again.
struct SidebarFooterHost: View {
    let controller: AppController
    @Environment(\.footerClock) private var footerClock
    @State private var resetsCard = UsageResetsCardPresenter()

    var body: some View {
        // The rows depend on the clock — a window that has reset is dropped, and a reset time
        // gains its weekday across midnight — so they are recomputed on the minute, not only
        // when the usage changes.
        TimelineView(.everyMinute) { context in
            SelectedRowSidebarFooter(controller: controller,
                                     vendors: SidebarModel.usageVendorRows(controller.live.usage, now: footerClock?.now ?? context.date,
                                                                           calendar: footerClock?.calendar ?? .current,
                                                                           statusLineInstalled: controller.agents.statusLineInstalled,
                                                                           installed: controller.agents.availableAgents,
                                                                           resets: controller.resets.byVendor),
                                     openResets: { [resetsCard] vendor, row in
                                         // The sidebar's window, which the app hands the tiling at launch.
                                         resetsCard.toggle(vendor, row: row, in: controller.tiling.sidebarWindow,
                                                           controller: controller)
                                     },
                                     resetsRowChanged: { [resetsCard] vendor, row in resetsCard.rowChanged(vendor, to: row) })
        }
    }
}

/// ``SidebarFooter`` with the selected row's context row and the Mac's rows over the vendor rows it
/// is handed. A right-click on the Mac's rows opens Settings › Integrations.
struct SelectedRowSidebarFooter: View {
    let controller: AppController
    let vendors: [UsageVendorRow]
    /// A click on a vendor's reset count; the snapshots pass none.
    var openResets: ((AgentKind, CGRect) -> Void)? = nil
    var resetsRowChanged: (AgentKind, CGRect) -> Void = { _, _ in }

    var body: some View {
        let backpack = controller.backpack
        SidebarFooter(task: controller.rows.usageRow(for: controller.focus.selection), rows: vendors,
                      machine: controller.machine.lines,
                      mac: MacModePresentation.line(mode: MacMode(state: backpack.state, transition: backpack.transition),
                                                    hotspot: backpack.network, wifi: backpack.currentNetwork,
                                                    until: backpack.state.until),
                      openMacSettings: { controller.presentSettings(tab: .integrations) },
                      openResets: openResets, resetsRowChanged: resetsRowChanged)
    }
}

/// Scrolls the list to a row selected away from it — Focus View, a notification bringing its window
/// forward — which can sit below the fold, or in the folded section. No anchor, so a row already in view does
/// not move and a click or an arrow key scrolls nothing. Next turn: scrolled in this one, the list stopped a
/// row short of the last one. Its own view, so the selection moving re-runs this and not the list.
struct SidebarScrollFollower: View {
    let focus: RowFocus
    /// Shows a row, a turn later.
    let scrollTo: (RowSelection) -> Void

    var body: some View {
        Color.clear.onChange(of: focus.selection) { _, selection in
            if let selection { scrollTo(selection) }
        }
    }
}

/// The completion toast over the sidebar's foot. Its own view, so a toast coming and going redraws
/// this and not the list.
struct SidebarToast: View {
    let controller: AppController
    @Environment(\.motionStill) private var motionStill
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        // The animation is scoped to the toast: it appears in the same turn a removed row
        // disappears, and on the whole sidebar it animated that removal too.
        ZStack {
            if let toast = controller.toastState.toast {
                ToastView(toast: toast)
                    .padding(.bottom, scale(Space.block))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(motionStill == nil ? Motion.settle : nil, value: controller.toastState.toast)
    }
}

/// Presents `controller.sheet`. Its own view, reading nothing else, so a change to the list does
/// not rebuild the open sheet's root — nor a sheet opening or closing re-run the list's body.
struct SidebarSheetPresenter: View {
    @Bindable var controller: AppController

    var body: some View {
        Color.clear.sheet(item: $controller.sheet) { SidebarSheet(kind: $0, controller: controller) }
    }
}

/// Actionable notices above the list: a failed save, a failed operation or a connection problem.
struct SidebarBanners: View {
    let controller: AppController

    var body: some View {
        if let message = controller.persistenceError {
            SidebarBanner {
                Notice(title: message, description: nil) {
                    Button("Retry Saving") { controller.workspace.flush() }
                }
            }
        }
        if let issue = controller.issue {
            IssueBanner(issue: issue,
                        perform: { action in Task { await controller.perform(action) } },
                        dismiss: { controller.notices.dismissIssue() })
        }

        if let banner = controller.helper.connectionBanner {
            SidebarConnectionBanner(banner: banner, openIterm: controller.openIterm, openSettings: {
                controller.presentSettings(tab: SettingsTab.opening(
                    iterm: controller.helper.itermConnection, serviceTestFailed: false))
            })
        }
    }
}

/// An actionable connection problem, with links to start iTerm2 or inspect its Settings card.
struct SidebarConnectionBanner: View {
    let banner: ConnectionBanner
    let openIterm: () -> Void
    let openSettings: () -> Void

    var body: some View {
        SidebarBanner(trailing: Space.block) {
            Notice(title: banner.title, description: banner.description, help: banner.help) {
                if banner.opensIterm { Button("Open iTerm2", action: openIterm) }
                if banner.opensSettings { Button("Open Settings", action: openSettings) }
            }
        }
    }
}

/// A failed operation above the list: its sentence, its actions as links, then Dismiss.
struct IssueBanner: View {
    let issue: OperationIssue
    let perform: (OperationIssue.Action) -> Void
    let dismiss: () -> Void

    var body: some View {
        SidebarBanner(vertical: Space.base) {
            Notice(title: issue.title, description: issue.reason, help: issue.detail) {
                ForEach(issue.actions.indices, id: \.self) { index in
                    let action = issue.actions[index]
                    Button(action.title) { perform(action) }
                }
                Button("Dismiss", action: dismiss)
            }
        }
    }
}

/// What stands above the list: its content's text starts where the `PROJECTS` heading's does, the
/// list's inset plus `Space.base`, as the sidebar footer's marks do below.
///
/// Only the leading edge is shared. `trailing` and `vertical` (×1 tokens, scaled here) keep each
/// banner's own margins as they were — a failed operation stands a little taller, the helper's
/// state wraps a little sooner — until someone decides the three should be one.
struct SidebarBanner<Content: View>: View {
    var trailing: CGFloat = Space.base
    var vertical: CGFloat = Space.snug
    @ViewBuilder let content: Content
    @Environment(\.interfaceScale) private var scale

    init(trailing: CGFloat = Space.base, vertical: CGFloat = Space.snug, @ViewBuilder content: () -> Content) {
        self.trailing = trailing; self.vertical = vertical
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, scale(Space.inset) + scale(Space.base))
            .padding(.trailing, scale(trailing))
            .padding(.vertical, scale(vertical))
            .surface(.sidebar)
    }
}

/// The sheet each `SheetKind` presents, wired to the controller that asked for it.
struct SidebarSheet: View {
    let kind: AppController.SheetKind
    let controller: AppController

    var body: some View {
        // Sheets keep the standard scale: their switches and checkboxes are AppKit's own and do
        // not grow, so a scaled sheet's fields would outgrow them.
        Group {
            switch kind {
                case .newTerminal(let project, let name, let branch): NameSheet.newTerminal(project: project, suggestedName: name, branch: branch, canCreate: controller.canChangeWorkspace, createTerminal: { controller.terminals.newTerminal(project: project, name: $0) })
                case .newDivider:
                    NameSheet.newDivider(canSubmit: controller.canChangeWorkspace, submit: { controller.projects.addDivider(name: $0) })
                case .rename(let target):
                    NameSheet.rename(target, canSubmit: controller.canChangeWorkspace, submit: { name in
                        switch target {
                        case .divider(let divider): controller.projects.rename(divider: divider, to: name)
                        case .task(let task): controller.projects.rename(task: task, to: name)
                        case .terminal(let terminal): controller.projects.rename(terminal: terminal, to: name)
                        }
                    })
            }
        }
        .interfaceScale(.standard)
        // A sheet presented from the sidebar would otherwise inherit its `.sidebar` ground.
        .surface(.sheet)
    }
}
