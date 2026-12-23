import SwiftUI

/// What stands where nothing is yet: a title that says what isn't there, and a line that says what to do or where it
/// looked. One line is enough where the place says the rest, as in a row's open pane.
///
/// | Variant | Look |
/// | --- | --- |
/// | Title and line | `Typography.bodyEmphasis` in `Palette.text` over `Typography.caption` in `Palette.muted`, `Space.tight` apart |
/// | Line alone | `Typography.caption` in `Palette.muted` |
///
/// The words wrap from the leading edge, over the whole width; VoiceOver reads them as one.
public struct EmptyState: View {
    let title: String?
    let line: String
    @Environment(\.interfaceScale) private var scale

    public init(_ line: String) { title = nil; self.line = line }
    public init(title: String, _ line: String) { self.title = title; self.line = line }

    /// On a card of its own, where it stands for the cards of a whole pane.
    public func onCard() -> some View {
        padding(.horizontal, Space.block + Hairline.thickness).padding(.vertical, Space.section).raisedCard()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: scale(Space.tight)) {
            if let title { Text(title).font(Typography.bodyEmphasis).foregroundStyle(Palette.text) }
            Text(line).font(Typography.caption).foregroundStyle(Palette.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
