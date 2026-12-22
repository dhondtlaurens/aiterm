import SwiftUI
import AiTermUI

/// What a pane's right panel lists: a heading, with a count when there is one, over one row for each.
struct PaneFacts<Item, Row: View>: View {
    let title: String
    var count: Int?
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: Space.gap) {
            HStack(spacing: Space.base) {
                Text(title).font(Typography.card).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let count { Text(String(count)).font(Typography.body.tabular).foregroundStyle(Palette.muted) }
            }
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        Hairline()
                        row(item).padding(.vertical, Space.base)
                    }
                }
            }
        }
    }
}
