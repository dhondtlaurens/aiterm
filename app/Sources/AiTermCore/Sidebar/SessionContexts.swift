import Foundation

/// The tab the footer speaks for in each sidebar row — a task, a terminal or the Operator — and its
/// context fill, under that tab's provider. The shown tab is the row's first active one; with none
/// active it stays the one shown before while that tab is still there. Otherwise, with a helper in
/// front (its window still names an active tab) it is the row's first tab, as the footer's mark has
/// it; and with nothing active at all — a window closing tab by tab — nothing changes. A tab behind it never stands in for
/// it, and a shown tab that has not reported clears its provider's value ("No context yet"). A closed
/// row keeps its last values, which the footer draws while its window is closed. Nothing here is saved.
public struct SessionContexts: Equatable, Sendable {
    private var byRow: [UUID: [AgentKind: Int]] = [:]
    private var shownByRow: [UUID: String] = [:]

    public init() {}

    /// The row's shown tab's fill under its provider, and the other providers' last; empty until one reports.
    public func percents(forRow id: UUID) -> [AgentKind: Int] { byRow[id] ?? [:] }

    /// The session id of the tab the row last showed; nil before any was active.
    public func shownTab(forRow id: UUID) -> String? { shownByRow[id] }

    /// Drops the values of rows `state` no longer has.
    public mutating func prune(keeping state: AppState) {
        let live = Set(state.tasks.map(\.id) + state.terminals.map(\.id) + (state.operatorSession == nil ? [] : [OperatorSession.rowID]))
        guard byRow.keys.contains(where: { !live.contains($0) }) || shownByRow.keys.contains(where: { !live.contains($0) })
        else { return }
        byRow = byRow.filter { live.contains($0.key) }
        shownByRow = shownByRow.filter { live.contains($0.key) }
    }

    /// Derives each row's shown tab and its value. Runs on every change to the tabs and to the
    /// workspace: a row can gain its window, and so its tabs, after the snapshot that listed them.
    public mutating func update(from sessions: [SessionInfo], in state: AppState) {
        guard !sessions.isEmpty else { return }
        let tasks = Set(state.tasks.lazy.map(\.id))
        let terminals = Dictionary(state.terminals.compactMap { terminal in
            terminal.windowId.map { ($0, terminal.id) }
        }, uniquingKeysWith: { first, _ in first })
        var tabsByRow: [UUID: [SessionInfo]] = [:]
        var windowsInFront: Set<String> = []
        for session in sessions {
            // Even a helper in front can make the first ordinary tab the one to show.
            if session.active { windowsInFront.insert(session.windowId) }
            let row: UUID
            if session.taskId != nil {
                guard let id = session.taskUUID else { continue }
                if id == state.operatorSession?.id {
                    row = OperatorSession.rowID
                } else {
                    guard tasks.contains(id), !TaskItem.isHelper(session) else { continue }
                    row = id
                }
            } else {
                guard let id = terminals[session.windowId] else { continue }
                row = id
            }
            tabsByRow[row, default: []].append(session)
        }
        for (rowId, tabs) in tabsByRow {
            let previous = shownByRow[rowId]
            func fallback() -> SessionInfo? {
                guard tabs.contains(where: { windowsInFront.contains($0.windowId) }) else { return nil }
                return tabs.min { $0.tabIndex < $1.tabIndex }
            }
            guard let shown = tabs.first(where: \.active) ?? tabs.first(where: { $0.sessionId == previous }) ?? fallback()
            else { continue }
            if previous != shown.sessionId { shownByRow[rowId] = shown.sessionId }
            if let provider = shown.agent.agentKind { set(shown.contextPercent, row: rowId, provider: provider) }
        }
    }

    /// Writes one provider's fill only when it moved, so a caller can tell a change by comparing.
    private mutating func set(_ context: Int?, row: UUID, provider: AgentKind) {
        guard byRow[row]?[provider] != context else { return }
        byRow[row, default: [:]][provider] = context
        if byRow[row]?.isEmpty == true { byRow[row] = nil }
    }
}
