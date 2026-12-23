import SwiftUI
import AiTermUI
import AiTermCore

/// A form left open in the pane window, as its row draws it, where what it creates will land: in the task row's grid,
/// the stack where the agents would be, the name typed so far (the form's own, in italic, until there is one), and under
/// it a Draft chip with the step it is on. Choosing it brings the form back as it was left; its menu discards it.
struct DraftRowView: View {
    let row: DraftRow
    /// The project's name, from its section: the row reads no more of the workspace than that. None for a signal's form or a project being added.
    let project: String?
    let controller: AppController

    var body: some View {
        let selected = controller.focus.isSelected(row.id)
        // Read from the draft as it draws: its step moves without the rows being derived again.
        let draft = controller.panes.draft(row.id)
        let step = draft?.model.stepLine ?? ""
        let name = draft?.model.typedName
        let activate = { controller.choose(.draft(row.id)) }
        SelectableRow(id: row.id, selected: selected, activate: { _ = activate() }) {
            DraftRowLabel(name: name, form: row.form, step: step)
        }
        .accessibilityLabel(Self.accessibilityLabel(name: name, form: row.form, project: project))
        .accessibilityValue(step)
        .accessibilityHint(Text("Brings the form back as you left it."))
        .modifier(RowCommandActions(groups: commands))
        .modifier(RowCommandContextMenu(groups: commands))
    }

    private var commands: [[RowCommand]] {
        [[RowCommand(title: "Discard Draft", role: .destructive, enabled: controller.panes.draft(row.id)?.model.creating == false) {
            Task { await controller.panes.discard(row.id) }
        }]]
    }

    /// What VoiceOver calls the row: its name once typed, the form and the project it is for, and that it is a draft.
    static func accessibilityLabel(name: String? = nil, form: String, project: String?) -> String {
        [name, form, project.map { "in \($0)" }, "draft"].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Settings while something in it is not saved, over the projects: a draft's row, which goes as soon as nothing is.
struct SettingsRowView: View {
    static let step = "Unsaved changes"
    let row: DraftRow
    let controller: AppController

    var body: some View {
        let activate = { controller.choose(.list(.settings)) }
        SelectableRow(id: row.id, selected: controller.focus.isSelected(row.id), activate: { _ = activate() }) {
            DraftRowLabel(name: row.form, form: row.form, step: Self.step)
        }
        .accessibilityLabel(DraftRowView.accessibilityLabel(form: row.form, project: nil))
        .accessibilityValue(Self.step)
        .accessibilityHint(Text("Brings Settings back as you left it."))
        .modifier(RowCommandActions(groups: commands))
        .modifier(RowCommandContextMenu(groups: commands))
    }

    private var commands: [[RowCommand]] {
        [[RowCommand(title: "Discard Draft", role: .destructive) {
            Task { if await controller.panes.mayClose(.settings) { controller.panes.close(.settings) } }
        }]]
    }
}

/// What the row shows, read on the ground `SelectableRow` declares: a typed name in the ink of every row's title, the
/// form's own muted and lifted with the row's selection, and the chip and the step under it.
private struct DraftRowLabel: View {
    let name: String?
    let form: String
    let step: String
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        HStack(spacing: scale(Space.inset)) {
            DraftMark()
            VStack(alignment: .leading, spacing: scale(Space.tight)) {
                Text(name ?? form).font(Typography.body).italic(name == nil)
                    .foregroundStyle(name != nil || surface.isSelected ? surface.ink : surface.secondaryInk).lineLimit(1)
                HStack(spacing: scale(Space.base)) {
                    Text("Draft").font(Typography.chip).foregroundStyle(surface.secondaryInk)
                        .padding(.horizontal, scale(Space.tight)).frame(height: scale(Size.chip))
                        .chipChrome(fill: .clear, stroke: Palette.borderStrong)
                    HelpText(step, fixedVerticalSize: false).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: scale(Space.tight))
        }
    }
}

/// A draft's mark: the pane's stack as three sheets in line, where a task's first agent stands, in the agents' column.
private struct DraftMark: View {
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        StackGlyph().stroke(surface.isSelected ? surface.ink : surface.secondaryInk, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            .frame(width: scale(Size.avatar), height: scale(Size.avatar))
            .frame(width: AvatarGroupView.columnWidth(scale), alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// Three sheets lying on each other, drawn in an 18 pt box: the top one whole, the near edges of those under it.
private struct StackGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines([(9, 2), (16, 5.7), (9, 9.4), (2, 5.7)].map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        for y in [9.0, 12.3] { path.addLines([(2, y), (9, y + 3.7), (16, y)].map { CGPoint(x: $0.0, y: $0.1) }) }
        return path.applying(CGAffineTransform(scaleX: rect.width / 18, y: rect.height / 18)).offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
