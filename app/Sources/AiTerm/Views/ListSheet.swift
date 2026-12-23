import SwiftUI
import AppKit
import AiTermUI

/// A list of rows in the pane window, the one way the app draws one: `ListPane`'s header, a search field that keeps the
/// keyboard, a card of rows for each group under its optional heading, and the footer's actions. The Operator's and the projects' signals
/// and the Archive are configurations of it.
///
/// The view owns how a list behaves, the model what it holds: ↑ ↓ move the model's highlight, ↩ opens the highlighted
/// row's menu below its gear with the first enabled item highlighted, ⌘⌫ asks the highlighted row's Remove question, ⎋ clears a search and then closes, a click highlights a row and a double-click
/// runs its first command. The footer's primary answers ⌘↩. Nothing archived or listed yet is the `empty` content; a
/// search that matches nothing says so with the query.
struct ListSheet<Item: Identifiable, Row: View, Empty: View, Footer: View>: View where Item.ID == UUID {
    typealias Group = ListGroup<Item>

    let title: String
    /// What the list holds, under the title.
    var status: String? = nil
    let mark: StackMark
    let placeholder: String
    @Binding var query: String
    let groups: [Group]
    /// Whether the list holds anything before the search: false shows `empty`.
    let hasItems: Bool
    /// The line a search with no match shows, the query trimmed in it.
    let noMatch: (String) -> String
    let highlighted: UUID?
    let highlight: (UUID) -> Void
    /// A double-click: the row's first command.
    let activate: (UUID) -> Void
    /// The search field's commands, before the field sees them: the model's ↑ ↓, ⌘⌫ and ⎋. ↩ is the list's own.
    let command: (Selector) -> Bool
    let commands: (Item) -> [[RowCommand]]
    @ViewBuilder let row: (Item) -> Row
    @ViewBuilder let empty: () -> Empty
    @ViewBuilder let footer: () -> Footer
    @State private var focused = true
    @State private var hovered: UUID?
    /// ↩'s request to open a row's menu, until that row's gear has opened it: a row scrolled out of the lazy list has no
    /// gear, so the request waits for the scroll that brings it back.
    @State private var menuRequest: ListMenuRequest?

    var body: some View {
        let items = groups.flatMap(\.items)
        ListPane(title: title, status: status, mark: mark) {
            VStack(alignment: .leading, spacing: Space.gap) {
                HStack(spacing: Space.base) {
                    Image(systemName: "magnifyingglass").font(Typography.caption).foregroundStyle(Palette.muted)
                    SearchField(placeholder: placeholder, text: $query, focused: $focused, onCommand: handle)
                }
                .fieldChrome(focused: focused)
                if !hasItems {
                    empty()
                } else if items.isEmpty {
                    Text(noMatch(query.trimmingCharacters(in: .whitespaces))).font(Typography.body).foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    rows
                }
            }
        } footer: {
            footer()
        }
    }

    private var rows: some View {
        ScrollViewReader { scroller in
            PaneScroll(axis: .vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        if let heading = group.heading { ListSheetGroupHeading(heading) }
                        ForEach(group.items) { item in
                            let commands = commands(item)
                            row(item)
                                .modifier(ListCardRow(isFirst: item.id == group.items.first?.id, isLast: item.id == group.items.last?.id,
                                                      selected: item.id == highlighted, hovered: hovered == item.id))
                                .onHover { inside in
                                    if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
                                }
                                .id(item.id)
                                .onTapGesture(count: 2) { highlight(item.id); activate(item.id) }
                                .onTapGesture { highlight(item.id) }
                                .accessibilityAddTraits(item.id == highlighted ? .isSelected : [])
                                .modifier(RowCommandContextMenu(groups: commands))
                                .environment(\.rowMenuOpening, opening(for: item.id))
                        }
                    }
                }
                .padding(.bottom, Space.margin)
            }
            .onChange(of: highlighted) { _, id in
                // A request is for the row it was made on; moving the highlight drops it.
                menuRequest = nil
                if let id { scroller.scrollTo(id) }
            }
            .onChange(of: menuRequest) { _, request in if let request { scroller.scrollTo(request.id) } }
        }
    }

    /// ↩ opens the highlighted row's menu; everything else is the list's `command`. With no row to open, ↩ stays the
    /// field's.
    private func handle(_ selector: Selector) -> Bool {
        let item = groups.lazy.flatMap(\.items).first { $0.id == highlighted }
        guard let next = ListMenuRequest.on(selector, after: menuRequest, highlighted: item?.id,
                                            commands: item.map(commands) ?? []) else { return command(selector) }
        menuRequest = next
        return true
    }

    /// What `id`'s row hears of ↩'s request: the request when it is the row's own and not yet served.
    private func opening(for id: UUID) -> RowMenuOpening? {
        guard let request = menuRequest, request.id == id else { return nil }
        return RowMenuOpening(count: request.count) { if menuRequest == request { menuRequest = nil } }
    }
}

extension EnvironmentValues {
    /// ↩'s pending request to open this list sheet row's menu, nil on every row it is not for.
    @Entry var rowMenuOpening: RowMenuOpening? = nil
}

/// A run of a list sheet's rows under an optional heading: the Archive's dates, or one unheaded group.
struct ListGroup<Item> {
    var heading: String?
    var items: [Item]
}

extension ListGroup: Identifiable { var id: String { heading ?? "" } }
extension ListGroup: Equatable where Item: Equatable {}

/// A group's heading over its card: `SidebarHeading` on a `Size.menuRow` line, `Space.gap` clear of what is above it.
struct ListSheetGroupHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        SidebarHeading(text)
            .frame(maxWidth: .infinity, minHeight: Size.menuRow, alignment: .leading)
            .padding(.top, Space.gap)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row's part of its group's card (`raisedCard`'s ground and edge, drawn a row at a time so the list stays lazy): the
/// first row has the card's upper corners, the last its lower, and a rule parts it from the row above.
///
/// | State | Ground |
/// | --- | --- |
/// | At rest | `Palette.surfaceRaised` |
/// | Hovered | the same under `Palette.rowHover` |
/// | Selected | `Palette.controlActive`, from edge to edge |
private struct ListCardRow: ViewModifier {
    let isFirst: Bool
    let isLast: Bool
    let selected: Bool
    let hovered: Bool

    func body(content: Content) -> some View {
        let top = isFirst ? Radius.group : 0, bottom = isLast ? Radius.group : 0
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
        content
            .surface(selected ? .selectedOnCard : hovered ? .hoverOnCard : .raised)
            .padding(.top, Hairline.thickness).padding(.bottom, isLast ? Hairline.thickness : 0)
            .background {
                shape.fill(selected ? Palette.controlActive : Palette.surfaceRaised)
                    .overlay { if hovered, !selected { shape.fill(Palette.rowHover) } }
                    // The row under it draws the edge between them.
                    .overlay { shape.strokeBorder(Palette.border, lineWidth: Hairline.thickness).padding(.bottom, isLast ? 0 : -Hairline.thickness) }
                    .clipped()
            }
    }
}

/// What a signal's state says: a glyph and its words, one line; `detail`, when the whole of it would not fit that line,
/// is the tooltip and what VoiceOver says.
struct ListRowState: Equatable {
    var symbol: String
    var words: String
    var detail: String? = nil
    /// Something needs the person: drawn amber.
    var warns = false

    /// A source fails or an item is skipped: `Notice`'s mark.
    @MainActor static func issue(_ words: String, detail: String? = nil) -> Self {
        Self(symbol: Notice<EmptyView>.symbol, words: words, detail: detail, warns: true)
    }
    static func schedule(_ words: String) -> Self { Self(symbol: "clock", words: words) }
    static let switchedOff = Self(symbol: "pause.fill", words: "Switched off")
    /// What VoiceOver says of it, and its tooltip.
    var spoken: String { detail ?? words }
}

/// A state as its row draws it. The row says it as its value, so it is not said twice.
struct ListRowStateLabel: View {
    let state: ListRowState
    @Environment(\.surface) private var surface

    var body: some View {
        let ink = state.warns ? Palette.amber : surface.secondaryInk
        HStack(spacing: Space.snug) {
            Icon(.symbol(state.symbol), size: Size.inlineMark, tint: ink)
            Text(state.words).font(Typography.caption).foregroundStyle(ink).lineLimit(1).truncationMode(.tail)
        }
        .contentShape(Rectangle())
        .help(state.spoken)
        .accessibilityHidden(true)
    }
}

/// A list's row, on two lines: the leading mark, the title over `detail` with `trailing` ending the title's line, and the
/// row's menu behind `gearshape` (`RowMenuButton`), centred on both. `Size.row` high. `dimmed` fades all but the menu, as
/// a switched-off signal is. Inked from the `Surface` its card declares.
struct ListSheetRow<Mark: View, Trailing: View, Detail: View>: View {
    let title: String
    var dimmed = false
    /// What VoiceOver says of the row after its words.
    var spokenState: String? = nil
    /// The most of the title's line `trailing` may take before it is cut.
    var trailingShare = CaptionedLine.captionShare
    let commands: [[RowCommand]]
    @ViewBuilder let mark: () -> Mark
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let detail: () -> Detail
    @Environment(\.rowMenuOpening) private var menuOpening

    var body: some View {
        HStack(spacing: Space.inset) {
            HStack(spacing: Space.inset) {
                mark()
                VStack(alignment: .leading, spacing: Space.tight) {
                    CaptionedLine(spacing: Space.gap, share: trailingShare) {
                        RowTitle(title).truncationMode(.tail)
                        HStack(spacing: 0) { trailing() }
                    }
                    detail().frame(height: Size.chip)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(dimmed ? Opacity.disabled : 1)
            RowMenuButton(help: "Actions for \(title)", commands: commands, opening: menuOpening)
                .accessibilityLabel("Actions for \(title)")
        }
        .padding(.leading, Space.block + Hairline.thickness).padding(.trailing, Space.block - Space.hairline)
        .frame(height: Size.row - Hairline.thickness)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(dimmed ? "switched off" : spokenState ?? "")
        .modifier(RowCommandActions(groups: commands))
    }
}

/// A list sheet row's title line with a caption: the title from the leading edge, the caption ending on the trailing
/// one, `spacing` apart. The title is what cuts; the caption stays whole while it takes at most a third of the line, and
/// past that is offered the third, so the title always keeps the rest. Its first subview is the title, its second the
/// caption, both one line.
struct CaptionedLine: Layout {
    let spacing: CGFloat
    /// The share of the line the caption may take before it is cut: a ratio of the line, not a `Metrics` value.
    var share = captionShare
    static let captionShare: CGFloat = 1.0 / 3.0

    /// The widths the title and the caption are offered on a `line` wide line, from their single-line widths.
    static func widths(title: CGFloat, caption: CGFloat, line: CGFloat, spacing: CGFloat,
                       share: CGFloat = captionShare) -> (title: CGFloat, caption: CGFloat) {
        let caption = min(caption, line * share)
        return (min(title, max(0, line - caption - (caption > 0 ? spacing : 0))), caption)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let title = subviews[0].sizeThatFits(.unspecified), caption = subviews[1].sizeThatFits(.unspecified)
        let height = max(title.height, caption.height)
        guard let line = proposal.width else { return CGSize(width: title.width + spacing + caption.width, height: height) }
        return CGSize(width: line, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let split = Self.widths(title: subviews[0].sizeThatFits(.unspecified).width,
                                caption: subviews[1].sizeThatFits(.unspecified).width, line: bounds.width, spacing: spacing, share: share)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: split.title, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: ProposedViewSize(width: split.caption, height: bounds.height))
    }
}

/// A list's footer: its other action at the leading edge and the primary at the trailing one. ⎋ clears the search, and
/// with none closes the list, as Done and ⌘W do.
struct ListPaneFooter<Leading: View, Primary: View>: View {
    let closeList: () -> Bool
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let primary: () -> Primary
    @Environment(\.formClose) private var formClose

    var body: some View {
        HStack(spacing: Space.base) {
            leading()
            Spacer(minLength: Space.base)
            primary()
        }
        .buttonStyle(.push(.secondary))
        .sheetEscapeKey(closeList: closeList, cancel: { formClose?.leave() })
    }
}
