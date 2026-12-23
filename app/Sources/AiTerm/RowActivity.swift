import Foundation
import Observation
import AiTermCore
import AiTermUI

/// Which row of the sidebar stands open on its work, one at a time, and what its pane shows: the tab, the groups
/// unfolded, the stops turned the other way. A click on a row's status mark opens it, or → on the selected one; the mark again,
/// Escape, and its header scrolling out of the list close it. A closed pane forgets all of it, and nothing of it is saved.
@MainActor @Observable
final class RowActivity {
    /// The open row. A row does not read it: it reads `isOpen(_:)`, which an opening changes for two rows only.
    private(set) var open: RowSelection?
    private let openRows: PerRow<Bool>
    /// The tab in front: the one the pane opened on, or the one clicked since. It stays when the work it opened on ends.
    private(set) var tab: BackgroundCard.Tab = .now
    /// The groups drawn line by line.
    private(set) var unfolded: Set<BackgroundCard.Fold> = []
    /// The stops of the history drawn the other way round than they open.
    private(set) var toggledStops: Set<String> = []
    /// Moves on with everything asked of the pane that can make it taller, so the list shows it whole again.
    private(set) var asked = 0
    /// The list's height, which an open row never outgrows; what its pane cannot show it scrolls.
    var listHeight: CGFloat = .infinity
    #if DEBUG
    /// The history a drawing's open row shows, in place of its task's own.
    @ObservationIgnored var drawnTimeline: TaskTimeline?
    #endif

    init(workspace: WorkspaceStore) { openRows = PerRow(default: false, workspace: workspace) }

    func isOpen(_ row: RowSelection) -> Bool { openRows[row.id] }

    /// The mark's click: opens `row` on `tab`, closing the one that was open, or closes it.
    func toggle(_ row: RowSelection, on tab: BackgroundCard.Tab) {
        if open == row { close() } else { show(row, on: tab) }
    }

    func show(_ row: RowSelection, on tab: BackgroundCard.Tab, unfolded: Set<BackgroundCard.Fold> = []) {
        close()
        self.tab = tab; self.unfolded = unfolded
        open = row
        openRows[row.id] = true
        asked += 1
    }

    func close() {
        guard let row = open else { return }
        open = nil
        openRows[row.id] = false
        if !unfolded.isEmpty { unfolded = [] }
        if !toggledStops.isEmpty { toggledStops = [] }
    }

    func select(_ tab: BackgroundCard.Tab) { if self.tab != tab { self.tab = tab; asked += 1 } }
    func toggle(_ fold: BackgroundCard.Fold) { unfolded.formSymmetricDifference([fold]); asked += 1 }
    func toggle(stop: String) { toggledStops.formSymmetricDifference([stop]); asked += 1 }

    /// A row on its way out offers nothing to open.
    static func leaving(_ source: RowSelection, controller: AppController) -> Bool {
        if case .task(let id) = source { return controller.teardown.state(of: id)?.inProgress == true }
        return false
    }

    /// What `source` can say of its work now: nothing while it is being removed, and no question once iTerm2 or its
    /// checkout is gone, since the sidebar still has the last sessions then.
    static func eligible(_ card: BackgroundCard, source: RowSelection, controller: AppController) -> BackgroundCard {
        if leaving(source, controller: controller) { return BackgroundCard(jobs: []) }
        guard card.reason != nil else { return card }
        var withoutReason = card
        withoutReason.reason = nil
        guard case .connected = controller.helper.itermConnection else { return withoutReason }
        if case .task(let id) = source, controller.checkouts.isMissing(id) { return withoutReason }
        return card
    }
}

extension AppController {
    /// → and ← on the sidebar: → opens the selected row on its work, then both move among the open row's tabs. An
    /// open terminal has none, so → goes on to the row selected beside it. False when there is nothing to open or no other tab, so the key goes on.
    func stepActivity(_ delta: Int) -> Bool {
        if let open = activity.open, let tabs = work(of: open)?.tabs, !tabs.isEmpty {
            guard let tab = SelectionStep.next(from: activity.tab, by: delta, in: tabs, isSelectable: { _ in true }) else { return false }
            activity.select(tab)
            return true
        }
        guard delta > 0, let row = focus.selection, row != activity.open, let work = work(of: row) else { return false }
        activity.show(row, on: work.firstTab)
        return true
    }

    private func work(of row: RowSelection) -> BackgroundCard? {
        rows.backgroundCard(for: row).flatMap { RowWork.resolved(RowActivity.eligible($0, source: row, controller: self), source: row, controller: self) }
    }
}

/// A row's work as its views take it: what its mark opens, and what its open pane shows.
@MainActor
struct RowWork {
    let source: RowSelection
    let card: BackgroundCard
    let controller: AppController
    let isOpen: Bool
    /// The open pane's content, with the task's history; nil while the row is closed or has nothing left to show. The
    /// history is read for the open row alone.
    let shown: BackgroundCard?

    /// `card` is the row's eligible one (`RowActivity.eligible`).
    init(_ card: BackgroundCard, source: RowSelection, controller: AppController) {
        self.source = source; self.card = card; self.controller = controller
        isOpen = controller.activity.isOpen(source)
        shown = isOpen ? Self.resolved(card, source: source, controller: controller) : nil
    }

    /// What the row would open on, its history read.
    var history: BackgroundCard? { Self.resolved(card, source: source, controller: controller) }

    /// The card with its history, which gives it tabs; nil when neither has anything to say.
    static func resolved(_ card: BackgroundCard, source: RowSelection, controller: AppController) -> BackgroundCard? {
        var card = card
        if card.hasHistory, case .task(let id) = source {
            var timeline = controller.history.timeline(id)
            #if DEBUG
            if let drawn = controller.activity.drawnTimeline { timeline = drawn }
            #endif
            if !timeline.isEmpty { card.timeline = timeline }
        }
        return card.hasNow || card.timeline != nil ? card : nil
    }
}
