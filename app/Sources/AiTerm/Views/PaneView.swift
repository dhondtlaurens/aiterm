import SwiftUI
import AiTermUI

/// A draft's form (`SteppedPane`) or a list (`ListPane`) as the pane window draws it: the whole window, from edge to edge.
struct PaneView: View {
    let content: PaneCoordinator.Content
    let close: FormClose

    var body: some View {
        pane
            .ignoresSafeArea()
            // A form keeps the standard scale, as a sheet does: its switches and checkboxes are AppKit's own.
            .interfaceScale(.standard)
            .surface(.sheet)
            .environment(\.formClose, close)
    }

    @ViewBuilder private var pane: some View {
        switch content {
        case .draft(let draft):
            switch draft.form {
            case .newTask(let model): NewTaskSheet(model: model)
            case .newReview(let model): NewReviewSheet(model: model)
            case .signal(let model): SignalSheet(model: model)
            case .project(let model): ProjectSheet(model: model)
            }
        case .list(.archive(let model)): ArchiveSheet(model: model)
        case .list(.signals(let model)): SignalsSheet(model: model)
        case .list(.settings(let model)): SettingsView(model: model)
        case .list(.backpack(let model)): BackpackSheet(model: model)
        case .list(.decisions(let decisions)): DecisionsPane(decisions: decisions)
        case .list(.name(let model)): NamePane(model: model)
        }
    }
}
