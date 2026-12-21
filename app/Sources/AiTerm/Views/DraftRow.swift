import SwiftUI
import AiTermUI
import AiTermCore

/// A form left open in the pane window, as its row draws it, where what it creates will land: in the task row's grid,
/// a `Size.avatar` mark holding `square.and.pencil` on the badge wash where the agents would be, the form's name in
/// italic, and the step it is on under it. Choosing it brings the form back as it was left; its menu discards it.
struct DraftRowView: View {
    let row: DraftRow
    /// The project's name, from its section: the row reads no more of the workspace than that.
    let project: String
    let controller: AppController

    var body: some View {
        let selected = controller.focus.isSelected(row.id)
        // Read from the draft as it draws: its step moves without the rows being derived again.
        let draft = controller.panes.draft(row.id)
        let step = draft?.stepLine ?? ""
        let activate = { controller.choose(.draft(row.id)) }
        SelectableRow(id: row.id, selected: selected, activate: { _ = activate() }) {
            DraftRowLabel(form: row.form, step: step)
        }
        .accessibilityLabel(Self.accessibilityLabel(form: row.form, project: project))
        .accessibilityValue(step)
        .accessibilityHint(Text("Brings the form back as you left it."))
        .modifier(RowCommandActions(groups: commands))
        .modifier(RowCommandContextMenu(groups: commands))
    }

    private var commands: [[RowCommand]] {
        [[RowCommand(title: "Discard Draft", role: .destructive, enabled: controller.panes.draft(row.id)?.creating == false) {
            Task { await controller.panes.discard(row.id) }
        }]]
    }

    /// What VoiceOver calls the row: the form and the project it is for, and that it is a draft.
    static func accessibilityLabel(form: String, project: String?) -> String {
        [form, project.map { "in \($0)" }, "draft"].compactMap { $0 }.joined(separator: ", ")
    }
}

/// What the row shows, read on the ground `SelectableRow` declares: the name muted at rest, lifted to white with the
/// row's selection as every row's title is, and the step under it.
private struct DraftRowLabel: View {
    let form: String
    let step: String
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        HStack(spacing: scale(Space.inset)) {
            DraftMark()
            VStack(alignment: .leading, spacing: scale(Space.tight)) {
                Text(form).font(Typography.body).italic()
                    .foregroundStyle(surface.isSelected ? surface.ink : surface.secondaryInk).lineLimit(1)
                HelpText(step, fixedVerticalSize: false).lineLimit(1)
            }
            Spacer(minLength: scale(Space.tight))
        }
    }
}

/// A draft's mark: `square.and.pencil` in a `Size.avatar` circle on the badge wash, where a task's first agent
/// stands, in the agents' column.
private struct DraftMark: View {
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        Image(systemName: "square.and.pencil")
            .font(Typography.micro)
            .foregroundStyle(surface.secondaryInk)
            .frame(width: scale(Size.avatar), height: scale(Size.avatar))
            .background(Circle().fill(surface.badgeWash))
            .frame(width: AvatarGroupView.columnWidth(scale), alignment: .leading)
            .accessibilityHidden(true)
    }
}
