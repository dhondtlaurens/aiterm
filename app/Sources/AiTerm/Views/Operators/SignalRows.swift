import SwiftUI
import AiTermUI
import AiTermCore

/// The active workload’s row uses the same avatar, title, caption and trailing-mark grid as a task.
struct SignalOperatorRow: View {
    let value: SignalOperatorRowValue
    let controller: AppController
    @Environment(\.interfaceScale) private var scale
    static func commands(value: SignalOperatorRowValue, controller: AppController) -> [[RowCommand]] {
        var actions = [RowCommand(title: "Open Operator Chat", enabled: controller.canChangeWorkspace) {
            controller.choose(.operatorChat)
        }]
        if value.canRetryWake {
            actions.append(RowCommand(title: "Retry Wake", enabled: controller.canChangeWorkspace) {
                Task { await controller.signalController.retryWake() }
            })
        }
        return [actions]
    }
    private var row: UUID { OperatorSession.rowID }
    #if DEBUG
    @Environment(\.rowBodyCounter) private var bodyCounter
    #endif
    var body: some View {
        #if DEBUG
        let _ = bodyCounter?.count(row)
        #endif
        let line = value.line
        SelectableRow(id: row, selected: controller.focus.isSelected(row), washed: true, statusLine: controller.rows,
                      activate: { controller.choose(.operatorChat) }) {
            SidebarRowContent(avatars: AvatarGroup(marks: [value.agent.session], overflow: 0)) {
                VStack(alignment: .leading, spacing: scale(Space.tight)) {
                    RowTitle(value.title, tabular: true, waits: value.mark.waitsOnYou)
                    OperatorActivityCaption(line: line, completed: value.completedActivity, event: value.event)
                }.layoutPriority(1)
            } mark: {
                TaskRowMarkView(mark: value.mark, size: SidebarRowLayout.trailingGlyph(scale), beckons: true)
                    .frame(width: SidebarRowLayout.trailingSlot(scale))
            }
        }
        .modifier(RowCommandContextMenu(groups: Self.commands(value: value, controller: controller)))
        .help(line.tooltip)
        .accessibilityLabel("Operator, " + value.title)
        .accessibilityValue(line.tooltip)
    }
}
