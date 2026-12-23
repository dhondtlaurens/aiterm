import SwiftUI
import AiTermUI

/// What a form's primary button does with the current picks, in words: the card beside its last step.
struct PaneSummary<Content: View>: View {
    @ViewBuilder let content: () -> Content
    /// What a `Typography.caption` line lacks of the 18 pt these sentences are set on, half of it over the first and
    /// half under the last.
    private static var leading: CGFloat { 3.5 }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.snug) {
            Group(subviews: content()) { sentences in
                ForEach(sentences) { $0.padding(.vertical, Self.leading / 2) }
            }
        }
        .font(Typography.caption).foregroundStyle(Palette.text).lineSpacing(Self.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
