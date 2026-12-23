import Foundation
import AiTermCore

/// A project's terminals: a new one's window, and a terminal closed. A terminal is a shell in the
/// project folder with nothing on disk behind it, so each of these is a window and a row, and
/// nothing else.
@MainActor
final class TerminalActions {
    private let workspace: WorkspaceStore
    private let work: WorkInFlight
    private let notices: Notices
    private let checkouts: CheckoutMonitor
    private let focus: RowFocus
    private let tiling: SidebarTiling
    private let daemon: @MainActor () -> (any DaemonCommands)?
    /// How often a form was asked for (`FormPreparation.asked`).
    private let formsAsked: @MainActor () -> Int

    init(workspace: WorkspaceStore, work: WorkInFlight, notices: Notices, checkouts: CheckoutMonitor, focus: RowFocus,
         tiling: SidebarTiling, daemon: @escaping @MainActor () -> (any DaemonCommands)?, formsAsked: @escaping @MainActor () -> Int) {
        self.workspace = workspace
        self.work = work
        self.notices = notices
        self.checkouts = checkouts
        self.focus = focus
        self.tiling = tiling
        self.daemon = daemon
        self.formsAsked = formsAsked
    }

    /// A new terminal named `name`, or the next free name when it is empty, in a window of its own
    /// in the project folder.
    @discardableResult
    func newTerminal(project: Project, name: String) -> Task<Void, Never>? {
        guard workspace.canChangeWorkspace else { return nil }
        guard let daemon = daemon() else { notices.report(.disconnected("creating the terminal")); return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? workspace.state.suggestedTerminalName(in: project.id) : trimmed
        let opening = work.begin(.openingTerminal, onProject: project.id)
        // Opened behind, as a new task's window is, then selected and brought forward, its window first and iTerm2 after it:
        // an empty shell is only useful once typed into. Neither if another row was chosen, or a form asked for, meanwhile.
        let generation = focus.generation, asked = formsAsked()
        return Task {
            defer { if let opening { work.end(opening) } }
            guard workspace.canChangeWorkspace else { return }
            // Built before its window, so the window can be tagged with the row's own id.
            let item = TerminalItem(id: UUID(), projectId: project.id, name: name, windowId: nil, createdAt: Date())
            do {
                guard try await openWindow(for: item, in: project, adding: true, with: daemon) != nil else { return }
                checkouts.refresh()
                guard generation == focus.generation, asked == formsAsked() else { return }
                await focus.select(.terminal(item.id))?.value
            } catch { notices.report(OperationIssue(title: "Couldn’t open the terminal.", error: error)) }
        }
    }

    /// A window for `terminal`, in its project's folder, tagged with the terminal's id, and bound to
    /// its row: what a new terminal (`adding`, its row added with the window, which opens behind) and a chosen one without a
    /// window (its row given the window) each open. A chosen row gone meanwhile cannot adopt the window, nor can
    /// a new one whose project went — the project's removal waits for it (`.openingTerminal`), and a
    /// row without its project would fail every save — so the window is closed then, not left
    /// behind, and nil is returned.
    func openWindow(for terminal: TerminalItem, in project: Project, adding: Bool,
                    with daemon: any DaemonCommands) async throws -> String? {
        let wid = try await daemon.createTerminalWindow(projectId: project.id.uuidString, terminalId: terminal.id.uuidString,
                                                        cwd: project.path, title: terminal.name, frame: tiling.taskFrame(),
                                                        background: adding)
        let state = workspace.state
        if adding, state.project(id: project.id) != nil {
            var item = terminal
            item.windowId = wid
            workspace.mutate { $0.terminals.append(item) }
        } else if !adding, let i = state.terminals.firstIndex(where: { $0.id == terminal.id }) {
            workspace.mutate { $0.terminals[i].windowId = wid }
        } else {
            try? await daemon.closeWindowIfOpen(wid, owner: .terminal(projectId: terminal.projectId.uuidString, terminalId: terminal.id.uuidString))
            return nil
        }
        return wid
    }

    /// Closing a terminal touches nothing on disk — there is no worktree behind it — so it needs no
    /// confirmation, unlike removing a task. The row's copy is as old as the click, so the window
    /// closed is the one the terminal has when the close runs: choosing it can have given it one since.
    /// A close while the window is still reopening (`RowWindows.open`) says so rather than
    /// racing it.
    @discardableResult
    func close(terminal: TerminalItem) -> Task<Void, Never>? {
        guard workspace.canChangeWorkspace, let current = workspace.state.terminal(id: terminal.id) else { return nil }
        switch work.operation(onTerminal: terminal.id) {
        case .closing: return nil // the Remove already in flight
        case .reopening:
            notices.report("“\(current.name)” is still reopening its window. Try Remove Terminal again once it has.")
            return nil
        case nil: break
        }
        guard let closing = work.begin(.closing, onTerminal: terminal.id) else { return nil }
        return Task {
            defer { work.end(closing) }
            guard workspace.canChangeWorkspace else { return }
            if let wid = workspace.state.terminal(id: terminal.id)?.windowId {
                guard let daemon = daemon() else { notices.report(.disconnected("Remove Terminal again")); return }
                do { try await daemon.closeWindowIfOpen(wid, owner: .terminal(projectId: terminal.projectId.uuidString, terminalId: terminal.id.uuidString)) }
                catch { notices.report(OperationIssue(title: "Couldn’t close the terminal.", error: error)); return }
            }
            workspace.mutate { $0.terminals.removeAll { $0.id == terminal.id } }
        }
    }
}

extension AppState {
    /// The name New Terminal suggests for the project's next terminal, and the one an emptied name
    /// field falls back to.
    func suggestedTerminalName(in projectId: UUID) -> String {
        TerminalItem.suggestedName(existing: terminals.filter { $0.projectId == projectId })
    }
}
