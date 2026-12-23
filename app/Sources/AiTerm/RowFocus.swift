import Foundation
import AiTermCore

/// The selected sidebar row: a project header, a project's header in the Operator's section, a task (or review), a
/// terminal, the Operator's chat, a draft: a form left open in the pane window, or a list shown there, which has no row.
/// A header has no window: selecting it shows nothing and raises nothing. A draft's and a list's window is AiTerm's own
/// pane window, not iTerm2's.
enum RowSelection: Equatable {
    /// `operatorProject` carries the project's id; its row has an id of its own (`id`).
    case project(UUID), operatorProject(UUID), task(UUID), terminal(UUID), operatorChat, draft(UUID), list(PaneList)

    /// The row's UUID in the list. The Operator uses `OperatorSession.rowID`, independent of its session id, and a
    /// project's heading in its section `OperatorSession.projectRowID`, apart from the project's own heading.
    var id: UUID {
        switch self {
        case .project(let id), .task(let id), .terminal(let id), .draft(let id): return id
        case .operatorProject(let project): return OperatorSession.projectRowID(project)
        case .operatorChat: return OperatorSession.rowID
        case .list(let list): return list.id
        }
    }

    /// What the pane window shows for it; nil for a row with no pane.
    var pane: UUID? {
        switch self {
        case .draft, .list: id
        default: nil
        }
    }

    /// A row that can have a window, selected.
    init(_ row: RowID) {
        switch row {
        case .task(let id): self = .task(id)
        case .terminal(let id): self = .terminal(id)
        case .operatorChat: self = .operatorChat
        }
    }

    /// A row that owns a window, selected.
    init(_ row: WindowRow) {
        switch row {
        case .task(let id): self = .task(id)
        case .terminal(let id): self = .terminal(id)
        case .operatorChat: self = .operatorChat
        }
    }
}

/// The pane window, as `RowFocus` drives it: a draft or a list selected is brought forward there, any other row orders
/// the window out. The forms and lists are the pane coordinator's, and outlive both.
@MainActor
protocol PanePresenting: AnyObject {
    /// Shows the draft's form or the list with this id in the pane window, in front of the terminals; `key` gives it
    /// the keyboard, as a click or ↩ does. A peek leaves the keyboard in the sidebar.
    func show(_ id: UUID, key: Bool)
    /// Orders the pane window out, keeping its forms.
    func hide()
    /// Whether the pane window has the keyboard.
    var isKey: Bool { get }
}

/// Which sidebar row is selected, a peek at its window, and raising it: nothing else. Opening a row's
/// window is `RowWindows`', and what choosing a row does is `AppController.choose`'s. Browsing — an
/// arrow key, a new row, a notification raising a window — changes the selection only; an activation
/// owns a cancelable request that checks, after each suspension, that it still serves the latest
/// selection, so a slow request for an earlier row can never take focus from a later one.
///
/// Every activation returns its `Task`, so a caller — a test above all — awaits it rather than
/// waiting out a delay.
@MainActor
@Observable
final class RowFocus {
    /// Written only by `setSelection(_:)`, through `browse` or an activation. A row does not read
    /// it: it reads `isSelected(_:)`, which a selection write changes for two rows only.
    private(set) var selection: RowSelection?
    /// Whether each row is selected, observed row by row: `selection`, mirrored.
    private let selectedRows: PerRow<Bool>
    /// The request bringing the selected row's window forward, while one is in flight: a selection
    /// write cancels it, and makes it stale.
    private let activation = LatestTask()
    /// Moves on with every row the person chooses, so a form or a window that was asked for before it can tell, and stays
    /// behind. Where the app moves the selection itself, to the row a create made or off one that went, it stands still
    /// (`onItsOwn`): what was asked for last still comes.
    @ObservationIgnored private(set) var choices = 0
    /// The window this app last asked iTerm2 to raise. Its `window.activated` is that request's echo,
    /// not news, and can arrive after the arrows have moved on to a row with no window.
    @ObservationIgnored private var selfRaised: String?

    /// How long a peek waits before moving a window: long enough that arrowing past rows shows only
    /// the one the arrows stop on.
    let peekDelay: Duration
    private let workspace: WorkspaceStore
    private let daemon: @MainActor () -> (any DaemonCommands)?
    private let taskFrame: @MainActor () -> Frame
    /// Brings iTerm2 forward once a chosen row's window is frontmost in it: the daemon raises the
    /// window inside iTerm2 but leaves the app behind AiTerm.
    private let activateIterm: @MainActor () -> Void
    /// Whether a task is on its way out. Its row can be selected, but its window — closing, or
    /// gone — is never raised.
    private let isRemoving: @MainActor (UUID) -> Bool
    @ObservationIgnored private let windowGoneHooks = HookList<String>()
    @ObservationIgnored private let selectionHooks = HookList<RowSelection?>()
    /// Where a window that would not come forward is reported.
    private let notices: Notices
    /// The pane window a draft's row shows, once the app has made it: none in a test that does not look at it.
    weak var pane: (any PanePresenting)?
    /// The open draft or list with this id: the pane coordinator's, set once it exists.
    @ObservationIgnored var paneRow: @MainActor (UUID) -> RowSelection? = { _ in nil }
    /// Whether iTerm2 is the frontmost app. Unless it is, an iTerm2 window that becomes key is not the person's choice:
    /// a window opened behind becomes key and then the one before it, and iTerm2 reports both (`windowActivated`). The
    /// app's own answer, set at launch; a test sets its own.
    @ObservationIgnored var itermIsFrontmost: @MainActor () -> Bool = { true }
    /// The row clicked or given Return before it had a window — a create's new row, still opening behind — so the
    /// create raises it as a choice, not a peek. Cleared by any selection.
    @ObservationIgnored private var chosenBeforeItsWindow: RowSelection?
    /// The selection's own workspace hook, taken out again when the selection goes, as `PerRow`'s is.
    @ObservationIgnored private var workspaceHook: WorkspaceStore.Hook?

    init(peekDelay: Duration = .milliseconds(120),
         workspace: WorkspaceStore,
         daemon: @escaping @MainActor () -> (any DaemonCommands)?,
         taskFrame: @escaping @MainActor () -> Frame,
         activateIterm: @escaping @MainActor () -> Void,
         isRemoving: @escaping @MainActor (UUID) -> Bool,
         notices: Notices) {
        self.peekDelay = peekDelay
        self.workspace = workspace
        self.daemon = daemon
        self.taskFrame = taskFrame
        self.activateIterm = activateIterm
        self.isRemoving = isRemoving
        self.notices = notices
        selectedRows = PerRow(default: false, workspace: workspace)
        // Whatever took the selected row away — a window closed, a removal, a project removed, a
        // terminal closed — the selection goes with it, in the same change.
        workspaceHook = workspace.onChange { [weak self] in self?.dropStale() }
        // A draft's row reads its cell as a task's does, though the workspace does not know it.
        selectedRows.keeps = { [weak self] id in self?.paneRow(id) != nil }
    }

    isolated deinit {
        if let workspaceHook { workspace.removeHook(workspaceHook) }
    }

    /// Adds `hook` to what hears of a window a request found already gone.
    @discardableResult
    func onWindowGone(_ hook: @escaping @MainActor (String) -> Void) -> HookList<String>.Token {
        windowGoneHooks.add(hook)
    }

    /// Adds `hook` to what hears that another row — or none — is now selected: once per selection
    /// write that changes the row, by an arrow key, a click, a new row or a row that went.
    @discardableResult
    func onSelectionChanged(_ hook: @escaping @MainActor (RowSelection?) -> Void) -> HookList<RowSelection?>.Token {
        selectionHooks.add(hook)
    }

    /// Whether the row with this id is selected — a header, a task or a terminal. What a row's body
    /// reads: an arrow key redraws the row it leaves and the row it reaches, and no other.
    func isSelected(_ id: UUID) -> Bool { selectedRows[id] }

    var selectedTaskId: UUID? {
        if case .task(let id) = selection { return id }
        return nil
    }

    var selectedTerminalId: UUID? {
        if case .terminal(let id) = selection { return id }
        return nil
    }

    var selectedProjectId: UUID? {
        if case .project(let id) = selection { return id }
        return nil
    }

    /// The row with this id, whichever kind it is. The Operator's chat has the fixed `OperatorSession.rowID`. A
    /// project's heading in the Operator's section (`OperatorSession.projectRowID`) is a row while the Operator runs a
    /// task of the project.
    func row(id: UUID) -> RowSelection? {
        let state = workspace.state
        if state.task(id: id) != nil { return .task(id) }
        if state.terminal(id: id) != nil { return .terminal(id) }
        if state.project(id: id) != nil { return .project(id) }
        if OperatorSession.rowID == id { return .operatorChat }
        if let pane = paneRow(id) { return pane }
        let project = OperatorSession.projectRowID(id)
        if state.project(id: project) != nil, state.tasks.contains(where: { $0.projectId == project && $0.isUnderOperator }) {
            return .operatorProject(project)
        }
        return nil
    }

    /// Changes the selection only: nothing is raised.
    func browse(_ row: RowSelection?) {
        guard row != selection else { return }
        setSelection(row)
    }

    /// A selection the app makes, not the person.
    @discardableResult
    func onItsOwn<Result>(_ select: () -> Result) -> Result {
        let before = choices
        defer { choices = before }
        return select()
    }

    /// Every selection write: it makes whatever activation was in flight for the old one stale.
    private func setSelection(_ row: RowSelection?) {
        activation.cancel()
        choices += 1
        chosenBeforeItsWindow = nil
        // Any row but a draft's or a list has the terminals' frame to itself.
        if row?.pane == nil { pane?.hide() }
        let old = selection?.id
        selection = row
        guard row?.id != old else { return }
        if let old { selectedRows[old] = false }
        if let new = row?.id { selectedRows[new] = true }
        selectionHooks(row)
    }

    /// A click or Return, as `AppController.choose` decides it: selects the row and brings its window
    /// forward, iTerm2 with it, once `opening` (an open of the row's window under way) has ended, unless
    /// the selection has moved on by then. A task raised with no open before it is marked seen. A row
    /// with no window to raise is only selected; so is a project's heading, in either section.
    @discardableResult
    func select(_ row: RowSelection, after opening: Task<Void, Never>? = nil) -> Task<Void, Never>? {
        switch row {
        case .project, .operatorProject:
            browse(row)
            return nil
        case .draft, .list:
            setSelection(row)
            pane?.show(row.id, key: true)
            return nil
        case .task(let id) where opening == nil && window(for: row) != nil:
            return activate(row, failure: "Couldn’t activate the window") { daemon in
                await Log.daemon.attempt("Marking task \(id) as seen") { try await daemon.markSeen(taskId: id.uuidString) }
            }
        case .task:
            return activate(row, failure: "Couldn’t activate the window", after: opening)
        case .terminal:
            return activate(row, failure: "Couldn’t activate the terminal", after: opening)
        case .operatorChat:
            return activate(row, failure: "Couldn’t activate the operator’s window", after: opening)
        }
    }

    /// The arrow keys: selects the row and shows its window — placed beside the sidebar and raised
    /// in iTerm2 — without bringing iTerm2 forward, so the keyboard stays in the sidebar. Looking is
    /// not acting, so a task is not marked seen. Return or a click commits.
    ///
    /// The row already selected is left be, as the list re-reports it, unless `force`: Focus View
    /// shows the first waiting row's window whether or not it was already selected.
    @discardableResult
    func peek(_ row: RowSelection?, force: Bool = false) -> Task<Void, Never>? {
        guard force || row != selection else { return nil }
        if let id = row?.pane {
            setSelection(row)
            pane?.show(id, key: false)
            return nil
        }
        guard let row, window(for: row) != nil else { browse(row); return nil }
        return activate(row, failure: "Couldn’t show the window", focus: false)
    }

    /// A window a create opened behind, raised as a peek raises it — iTerm2 stays behind, the keyboard where it is —
    /// if its row is still the selection, so a create that finished while the person was elsewhere takes nothing. A
    /// row clicked or given Return while its window was still opening is raised as that choice asked: iTerm2 forward.
    @discardableResult
    func raiseCreated(_ row: RowSelection) -> Task<Void, Never>? {
        guard selection == row else { return nil }
        return onItsOwn { chosenBeforeItsWindow == row ? select(row) : peek(row, force: true) }
    }

    /// `peek`, for the list, which knows its rows by id alone.
    @discardableResult
    func peek(id: UUID?) -> Task<Void, Never>? { peek(id.flatMap(row(id:))) }

    /// Selects a row and brings its window forward — re-snapped beside the sidebar, then activated,
    /// then iTerm2 too unless this is a peek — and then runs `then`. `opening` is an open of the
    /// row's window to wait for first; the window it opened is the one raised. Each step checks it
    /// still serves the latest selection. A click on the row already selected starts a new request
    /// too, superseding its last one. A row being removed is selected and nothing more.
    @discardableResult
    private func activate(_ row: RowSelection, failure: String, focus: Bool = true, after opening: Task<Void, Never>? = nil,
                          then: ((any DaemonCommands) async -> Void)? = nil) -> Task<Void, Never>? {
        setSelection(row)
        let known = window(for: row)
        guard !isRemoving(row.id), let daemon = daemon(), known != nil || then != nil || opening != nil else {
            // Chosen with no window yet: a create opening it behind raises it as this choice asked (`raiseCreated`).
            if focus, known == nil { chosenBeforeItsWindow = row }
            return nil
        }
        let delay = focus ? nil : peekDelay
        return activation.run { [self] isCurrent in
            var window = known
            if let opening {
                // The open is `RowWindows`' and runs to its end; only raising its window is this row's.
                await opening.value
                guard isCurrent() else { return }
                window = self.window(for: row)
            }
            if let window {
                do {
                    if let delay { try await Task.sleep(for: delay) }
                    try Task.checkCancellation()
                    try await daemon.setFrame(windowId: window, frame: taskFrame())
                    guard isCurrent() else { return }
                    selfRaised = window
                    try await daemon.activate(windowId: window)
                    guard focus, isCurrent() else { return }
                    activateIterm()
                } catch let error as DaemonError where error.isNotFound {
                    if selfRaised == window { selfRaised = nil }
                    windowGoneHooks(window)
                } catch is CancellationError { return }
                catch {
                    if selfRaised == window { selfRaised = nil }
                    notices.report(OperationIssue(title: failure + ".", error: error))
                }
            }
            guard let then, isCurrent() else { return }
            await then(daemon)
        }
    }

    /// Keeps the selection aligned when iTerm2 is activated outside AiTerm — for example, by
    /// clicking a Claude or Codex notification. This deliberately does not `select`: the window is
    /// already frontmost, so re-activating it could steal focus back from an iTerm2 dialog that the
    /// notification opened. The echo of this app's own last raise is dropped once: it can arrive
    /// after the arrows have moved on to a row with no window, and would pull the selection back.
    ///
    /// Unless iTerm2 is the frontmost app, an iTerm2 window coming forward is not the person's: a click in iTerm2 or a
    /// notification brings iTerm2 to the front first. It is a window AiTerm opened behind — a draft's create, an
    /// Operator's task — and iTerm2 putting the window you had back in front of it, whether AiTerm or another app is
    /// in front; neither moves the selection.
    func windowActivated(_ windowId: String) {
        if windowId == selfRaised { selfRaised = nil; return }
        if !itermIsFrontmost() { return }
        // A delayed activation event must not overwrite a newer local selection.
        if activation.task != nil { return }
        let state = workspace.state
        if let task = state.tasks.first(where: { $0.windowId == windowId }) {
            browse(.task(task.id))
        } else if let terminal = state.terminals.first(where: { $0.windowId == windowId }) {
            browse(.terminal(terminal.id))
        } else if state.operatorSession?.window == windowId {
            browse(.operatorChat)
        }
    }

    /// A draft closed or discarded: its row is gone, and the selection with it.
    func draftClosed(_ id: UUID) {
        if selection == .draft(id) { onItsOwn { browse(nil) } }
    }

    /// Drops a selection whose row has gone.
    private func dropStale() {
        if let selection, row(id: selection.id) == nil { onItsOwn { browse(nil) } }
    }

    /// A form was asked for, which can still be reading what it opens on: no window chosen before it comes over it.
    func formAsked() {
        activation.cancel()
        chosenBeforeItsWindow = nil
    }

    /// Cancels an activation in flight, as the app stops.
    func cancel() {
        activation.cancel()
    }

    private func window(for row: RowSelection) -> String? {
        let state = workspace.state
        return switch row {
        case .project, .operatorProject, .draft, .list: nil
        case .task(let id): state.task(id: id)?.windowId
        case .terminal(let id): state.terminal(id: id)?.windowId
        case .operatorChat: state.operatorSession?.window
        }
    }
}
