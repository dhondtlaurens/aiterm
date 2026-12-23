import SwiftUI
import AiTermUI

/// What follows from a step as facts: a heading, with a count when there is one, one ruled row for each, and a note.
struct PaneFacts<Item, Row: View, Note: View>: View {
    let title: String
    var count: Int?
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row
    @ViewBuilder let note: () -> Note

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.base) {
                Text(title).font(Typography.card).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let count { Text(String(count)).font(Typography.body.tabular).foregroundStyle(Palette.muted) }
            }
            .padding(.bottom, items.isEmpty ? Space.gap : Space.snug)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Hairline()
                row(item).frame(minHeight: Size.chip).padding(.vertical, Space.base)
            }
            if !items.isEmpty { Hairline().padding(.bottom, Space.inset) }
            VStack(alignment: .leading, spacing: Space.snug) { note() }
        }
    }
}
