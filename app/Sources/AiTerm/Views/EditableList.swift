import SwiftUI
import AiTermUI

/// A form's list of things added one at a time: a line for each with its own ×, and under them, where the next one comes,
/// one Add button. `notes` stand under that, as wide as the lines.
struct EditableList<Item: Identifiable, Line: View, Notes: View>: View {
    let label: String
    let addLabel: String
    let items: [Item]
    /// Nil where there is nothing to add.
    let add: (() -> Void)?
    let removeHelp: (Item) -> String
    let remove: (Item) -> Void
    @ViewBuilder let line: (Item) -> Line
    @ViewBuilder let notes: () -> Notes

    var body: some View {
        FormRow(label) {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: Space.base) {
                    ForEach(items) { item in
                        let help = removeHelp(item)
                        HStack(alignment: .top, spacing: Space.base) {
                            line(item).frame(maxWidth: .infinity, alignment: .leading)
                            Button { remove(item) } label: {
                                Image(systemName: "xmark").font(Typography.micro).foregroundStyle(Palette.muted)
                                    .frame(width: Size.slot, height: Size.control).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(help).accessibilityLabel(help)
                        }
                    }
                }
            }
            if let add {
                Button(action: add) {
                    HStack(spacing: Space.snug) { Icon(.symbol("plus"), size: Size.trailingGlyph); Text(addLabel) }
                }
                .buttonStyle(.push(.secondary)).controlSize(.small).padding(.vertical, Space.hairline)
            }
            notes()
        }
    }
}
