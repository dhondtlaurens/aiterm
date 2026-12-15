import Foundation
import Synchronization
import AiTermCore

/// What the helper reports is running now: every iTerm2 tab it can see, each agent's usage, and
/// the context fill each sidebar row's shown tab reports. Only the usage readings are kept, in a cache
/// (`UsageCache`) the next launch starts from; the workspace the tabs are matched against is saved on its own.
@MainActor
@Observable
final class LiveSessions {
    /// Every tab, as the helper last described it.
    var sessions: [SessionInfo] = [] {
        didSet {
            let rows = sessions.map(\.rowRelevant)
            if rows != rowSessions {
                rowSessions = rows
                rowSessionsHooks()
            }
            // The ring and the history can change without waking the Operator or triggering checkout scans.
            if oldValue.count == sessions.count,
               zip(oldValue, sessions).contains(where: { $0.statusDetail != $1.statusDetail || $0.jobs != $1.jobs || $0.jobsFrom != $1.jobsFrom
                   || $0.turn != $1.turn }),
               oldValue.map(\.withoutDisplayOnly) == sessions.map(\.withoutDisplayOnly) { return }
            refreshContexts()
            sessionsHooks(sessions)
        }
    }
    /// The tabs as the sidebar's rows read them — where each is, which row it belongs to, its
    /// agent, state and directory — with the rest cleared, and written only when that part
    /// changes. Most session events are a context fill, a model or a Codex spinner title, and
    /// each of those re-ran the whole row list when the sidebar read `sessions`.
    private(set) var rowSessions: [SessionInfo] = []
    var usage = UsageSnapshot.empty
    private(set) var usageUnavailable: Set<AgentKind> = []
    /// The context fill each row last reported, per provider. Written only when a value moves:
    /// session events arrive several a second, and every write re-renders the sidebar.
    private var contexts = SessionContexts()

    /// The workspace the tabs are matched to rows in.
    private let workspace: WorkspaceStore
    @ObservationIgnored private let sessionsHooks = HookList<[SessionInfo]>()
    @ObservationIgnored private let rowSessionsHooks = HookList<Void>()
    @ObservationIgnored private let readingHooks = HookList<[SessionInfo]>()
    /// Whether `sessions` is what iTerm2 shows: read since it last connected, and still connected.
    @ObservationIgnored private(set) var tabsAreRead = false
    @ObservationIgnored private let usageCache: UsageCache

    /// `usage` starts from the readings `usageCache` kept, so a restart does not empty the footer.
    init(workspace: WorkspaceStore, usageCache: UsageCache = .none) {
        self.workspace = workspace
        self.usageCache = usageCache
        usage = usageCache.load()
    }

    /// Sends session changes to effect owners, except for changes to waiting text, job runs or what began a turn alone.
    @discardableResult
    func onSessionsChanged(_ hook: @escaping @MainActor ([SessionInfo]) -> Void) -> HookList<[SessionInfo]>.Token {
        sessionsHooks.add(hook)
    }

    /// Adds `hook` to what hears only of the changes to `rowSessions` — the sidebar's rows and the
    /// Dock badge, which a context fill or a spinner title leaves as they were.
    @discardableResult
    func onRowSessionsChanged(_ hook: @escaping @MainActor () -> Void) -> HookList<Void>.Token {
        rowSessionsHooks.add(hook)
    }

    /// Adds `hook` to what hears every change to the tabs, waiting texts, jobs and turns included, and only while they are
    /// really read (`tabsAreRead`): the tasks' histories.
    func onReading(_ hook: @escaping @MainActor ([SessionInfo]) -> Void) { readingHooks.add(hook) }

    /// The session and usage events; every other event is someone else's and is ignored.
    func handle(_ event: DaemonEvent) {
        let before = sessions, wasRead = tabsAreRead
        switch event {
        case .snapshot(let snapshot): tabsAreRead = snapshot.connected && snapshot.tabsRead != false
        case .itermConnected, .itermDisconnected, .itermAuthFailed: tabsAreRead = false
        default: break
        }
        apply(event)
        if tabsAreRead, !wasRead || sessions != before { readingHooks(sessions) }
    }

    private func apply(_ event: DaemonEvent) {
        switch event {
        case .snapshot(let snapshot):
            sessions = snapshot.connected ? snapshot.sessions : clearingWaits(snapshot.sessions)
            receiveUsage(snapshot.usage)
        case .sessionOpened(let session), .sessionChanged(let session):
            if let index = sessions.firstIndex(where: { $0.sessionId == session.sessionId }) { sessions[index] = session }
            else { sessions.append(session) }
        case .sessionClosed(let id): sessions.removeAll { $0.sessionId == id }
        // A closed window's tabs went with it. One that only moved to another window is still listed
        // here under the old one until its `session.changed`, which the daemon sends after the close:
        // it comes back with that.
        case .windowClosed(let wid): sessions.removeAll { $0.windowId == wid }
        case .usageChanged(let value): receiveUsage(value)
        case .itermDisconnected, .itermAuthFailed:
            if sessions.contains(where: { $0.statusDetail != nil }) { sessions = clearingWaits(sessions) }
        case .itermConnected, .itermCookieRequested,
             .windowActivated, .operatorRequest, .operatorConnected, .workerReport, .unknown: break
        }
    }

    private func clearingWaits(_ tabs: [SessionInfo]) -> [SessionInfo] {
        tabs.map { tab in
            var stale = tab
            stale.statusDetail = nil
            return stale
        }
    }

    /// A reconnecting helper may have no provider reading yet. Keep measurements on their original
    /// clock and report the missing feed separately, rather than erasing useful account context.
    private func receiveUsage(_ reported: UsageSnapshot) {
        func keep(_ agent: AgentKind, _ next: Usage?, _ previous: Usage?) -> Usage? {
            guard let next else { usageUnavailable.insert(agent); return previous }
            if next.fiveHour == nil && next.sevenDay == nil && next.spend == nil {
                usageUnavailable.insert(agent)
                guard var previous else { return next }
                previous.retrievalFailure = next.retrievalFailure
                return previous
            }
            usageUnavailable.remove(agent)
            guard let previous else { return next }
            if previous.updatedAt > next.updatedAt { return previous }
            // A restarted helper's first Claude reading can be an idle tab's copy from a window that has since reset.
            return agent.harness.usageFromProcessCopies ? previous.mergingProcessCopy(next) : next
        }
        var merged = usage
        for vendor in AgentKind.usageVendors {
            merged[vendor] = keep(vendor, reported[vendor], usage[vendor])
        }
        guard merged != usage else { return }
        usage = merged
        usageCache.save(merged)
    }

    /// The fill of `row`'s shown tab under its provider, or a closed row's last; empty with nothing selected.
    func contextPercents(for row: RowSelection?) -> [AgentKind: Int] {
        row.map { contexts.percents(forRow: $0.id) } ?? [:]
    }

    /// The tab `row`'s fill is kept for (`SessionContexts.shownTab(forRow:)`); nil with nothing selected.
    func shownTab(for row: RowSelection?) -> String? {
        row.flatMap { contexts.shownTab(forRow: $0.id) }
    }

    /// Derives each row's fill again and drops the rows the workspace no longer has: run on every
    /// change to the tabs and to the workspace, where a row can gain the window its tabs are in.
    func refreshContexts() {
        let state = workspace.state, sessions = sessions
        updateContexts {
            $0.update(from: sessions, in: state)
            $0.prune(keeping: state)
        }
    }

    /// Applies `change` to the context fills, and writes them back only if it moved one.
    private func updateContexts(_ change: (inout SessionContexts) -> Void) {
        var next = contexts
        change(&next)
        if next != contexts { contexts = next }
    }
}

private extension SessionInfo {
    /// The tab without what only the card and the history show.
    var withoutDisplayOnly: SessionInfo {
        var tab = self
        tab.statusDetail = nil
        tab.jobs = nil
        tab.jobsFrom = nil
        tab.turn = nil
        return tab
    }
}

/// One writer per controller. A burst while a write is pending replaces the
/// waiting snapshot. The serial queue keeps an older save from landing last.
final class UsageWriter: Sendable {
    private let queue = DispatchQueue(label: "aiterm.usage-cache", qos: .utility)
    private let pending = Mutex<UsageSnapshot?>(nil)
    private let cache: UsageCache

    init(_ cache: UsageCache) { self.cache = cache }

    func submit(_ snapshot: UsageSnapshot) {
        let enqueue = pending.withLock { waiting in
            defer { waiting = snapshot }
            return waiting == nil
        }
        guard enqueue else { return }
        queue.async { [self] in
            let snapshot = pending.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
            if let snapshot { cache.save(snapshot) }
        }
    }

    /// Called only on shutdown, after the helper has stopped sending readings.
    func flush() { queue.sync {} }
}
