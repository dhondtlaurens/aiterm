import SwiftUI
import AppKit
import AiTermUI

/// A list of rows in a sheet, the one way the app draws one (proposal “Three list sheets, one pattern”, 26 Nov 2026):
/// the title, a search field that keeps the keyboard, the rows under optional group headings, and `SheetFooter`'s
/// actions. The Operator's and the projects' signals sheets and the Archive are configurations of it.
///
/// The sheet owns how a list behaves, the model what it holds: ↑ ↓ move the model's highlight, ↩ opens the highlighted
/// row's menu below its gear with the first enabled item highlighted, ⌘⌫ asks the highlighted row's Remove question, ⎋ clears a search and then closes, a click highlights a row and a double-click
/// runs its first command. The footer's primary answers ⌘↩. Nothing archived or listed yet is the `empty` content; a
/// search that matches nothing says so with the query.
struct ListSheet<Item: Identifiable, Row: View, Empty: View, Footer: View>: View where Item.ID == UUID {
    typealias Group = ListGroup<Item>

    let title: String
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
    /// The search field's commands, before the field sees them: the model's ↑ ↓, ⌘⌫ and ⎋. ↩ is the sheet's own.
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
        SheetLayout(title: title, height: .fixed(Sheet.height), contentVerticalPadding: items.isEmpty ? Space.margin : Space.base) {
            HStack(spacing: Space.base) {
                Image(systemName: "magnifyingglass").font(Typography.caption).foregroundStyle(Palette.muted)
                SearchField(placeholder: placeholder, text: $query, focused: $focused, onCommand: handle)
            }
            .fieldChrome(focused: focused)
            // A field, not a line of the title: `Space.base` further from it than a subtitle.
            .padding(.top, Space.base)
        } content: {
            if !hasItems {
                empty()
            } else if items.isEmpty {
                Text(noMatch(query.trimmingCharacters(in: .whitespaces))).font(Typography.body).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollViewReader { scroller in
                    LazyVStack(alignment: .leading, spacing: Space.hairline) {
                        ForEach(groups) { group in
                            if let heading = group.heading { ListSheetGroupHeading(heading) }
                            ForEach(group.items) { item in
                                let groups = commands(item)
                                row(item)
                                    .modifier(RowPill(selected: item.id == highlighted, hovered: hovered == item.id, ground: .sheet))
                                    .onHover { inside in
                                        if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
                                    }
                                    .id(item.id)
                                    .onTapGesture(count: 2) { highlight(item.id); activate(item.id) }
                                    .onTapGesture { highlight(item.id) }
                                    .accessibilityAddTraits(item.id == highlighted ? .isSelected : [])
                                    .modifier(RowCommandContextMenu(groups: groups))
                                    .environment(\.rowMenuOpening, opening(for: item.id))
                            }
                        }
                    }
                    .onChange(of: highlighted) { _, id in
                        // A request is for the row it was made on; moving the highlight drops it.
                        menuRequest = nil
                        if let id { scroller.scrollTo(id) }
                    }
                    .onChange(of: menuRequest) { _, request in if let request { scroller.scrollTo(request.id) } }
                }
            }
        } footer: {
            footer()
        }
    }

    /// ↩ opens the highlighted row's menu; everything else is the sheet's `command`. With no row to open, ↩ stays the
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

/// A group's heading between a list sheet's rows: `SidebarHeading` on a `Size.menuRow` row, inset `Space.base` as a
/// row's content is, `Space.base` clear of the rows above it.
struct ListSheetGroupHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        SidebarHeading(text)
            .padding(.horizontal, Space.base)
            .frame(maxWidth: .infinity, minHeight: Size.menuRow, alignment: .leading)
            .padding(.top, Space.base)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What a row's state column says: a glyph centred on the row, its words raised in a `HoverChip`, one line; `detail`,
/// when the whole of it would not fit that line, is the glyph's help and what VoiceOver says.
struct ListRowState: Equatable {
    var symbol: String
    var tint: Color
    var words: String
    var detail: String? = nil

    /// A source fails or an item is skipped: `Notice`'s mark.
    @MainActor static func issue(_ words: String, detail: String? = nil) -> Self {
        Self(symbol: Notice<EmptyView>.symbol, tint: Palette.amber, words: words, detail: detail)
    }
    static func schedule(_ words: String) -> Self { Self(symbol: "clock", tint: Palette.tertiary, words: words) }
    static let switchedOff = Self(symbol: "pause.fill", tint: Palette.tertiary, words: "Switched off")
}

/// A list sheet's row, `Size.row` tall: the leading mark, the title over one `Size.chip` line, both cut at the end before
/// the columns; then, with `stateColumn`, a `Size.slot` column whose glyph raises its words; then the trailing column a
/// task row gives its status mark, with the row's menu behind `gearshape` (`RowMenuButton`), drawn as the headings' +.
/// A `caption` ends the title line in `Typography.help` and the secondary ink, on one trailing edge for every row
/// (`CaptionedLine`): the Archive's project. `dimmed` fades the mark and the lines, as a switched-off signal is. Inked
/// from the `Surface` its pill declares.
struct ListSheetRow<Mark: View, Detail: View>: View {
    let title: String
    var dimmed = false
    /// Whether the row keeps a state column, so every row of the list lines up whether or not it has a state.
    var stateColumn = false
    var state: ListRowState? = nil
    /// What ends the title line, such as the project an archived task lived in; nil leaves the title the line.
    var caption: String? = nil
    let commands: [[RowCommand]]
    @ViewBuilder let mark: () -> Mark
    @ViewBuilder let detail: () -> Detail
    @State private var stateHovered = false
    @Environment(\.interfaceScale) private var scale
    @Environment(\.rowMenuOpening) private var menuOpening
    @Environment(\.surface) private var surface

    var body: some View {
        HStack(spacing: Space.inset) {
            HStack(spacing: Space.inset) {
                mark()
                VStack(alignment: .leading, spacing: Space.tight) {
                    if let caption {
                        CaptionedLine(spacing: Space.gap) {
                            RowTitle(title).truncationMode(.tail)
                            Text(caption).font(Typography.help).foregroundStyle(surface.secondaryInk)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    } else {
                        RowTitle(title).truncationMode(.tail)
                    }
                    detail().frame(height: Size.chip)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(dimmed ? Opacity.disabled : 1)
            if stateColumn {
                Group {
                    if let state {
                        Icon(.symbol(state.symbol), size: Size.inlineMark, tint: state.tint)
                            .frame(width: Size.slot, height: Size.slot)
                            .contentShape(Rectangle())
                            .onHover { stateHovered = $0 }
                            .raisingHoverChip(HoverChip(state.words), shown: stateHovered, alignment: .trailing)
                            .help(state.detail ?? "")
                            .accessibilityLabel(state.detail ?? state.words)
                    } else {
                        Color.clear.frame(width: Size.slot, height: Size.slot)
                    }
                }
            }
            RowMenuButton(help: "Actions for \(title)", commands: commands, opening: menuOpening)
                .accessibilityLabel("Actions for \(title)")
        }
        .padding(.leading, Space.base).padding(.vertical, Space.base)
        .padding(.trailing, SidebarRowLayout.trailingInset(scale))
        .frame(minHeight: Size.row)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(dimmed ? "switched off" : (state.map { $0.detail ?? $0.words } ?? ""))
        .modifier(RowCommandActions(groups: commands))
    }
}

/// A list sheet row's title line with a caption: the title from the leading edge, the caption ending on the trailing
/// one, `spacing` apart. The title is what cuts; the caption stays whole while it takes at most a third of the line, and
/// past that is offered the third, so the title always keeps the rest. Its first subview is the title, its second the
/// caption, both one line.
struct CaptionedLine: Layout {
    let spacing: CGFloat

    /// The share of the line a caption may take before it is cut: a ratio of the line, not a `Metrics` value.
    static let captionShare: CGFloat = 1.0 / 3.0

    /// The widths the title and the caption are offered on a `line` wide line, from their single-line widths.
    static func widths(title: CGFloat, caption: CGFloat, line: CGFloat, spacing: CGFloat) -> (title: CGFloat, caption: CGFloat) {
        let caption = min(caption, line * captionShare)
        return (min(title, max(0, line - caption - spacing)), caption)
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
                                caption: subviews[1].sizeThatFits(.unspecified).width, line: bounds.width, spacing: spacing)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: split.title, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: ProposedViewSize(width: split.caption, height: bounds.height))
    }
}
