import SwiftUI
import AiTermUI

/// A list that opens from a field, drawn by the frame the field stands in rather than hung from the field: above the
/// scrolling content, so nothing cuts it off, and in the same window, so the keyboard stays where it is.
struct FieldList {
    /// The field, or the line of text, it opens from.
    let anchor: Anchor<CGRect>
    /// Its own width; nil takes the anchor's.
    var width: CGFloat?
    /// The most of a wide anchor it takes.
    var maxWidth = CGFloat.infinity
    /// The row the keyboard is on, by its id: kept in view when the list has to scroll.
    var current: AnyHashable?
    /// Set for a list the field is not typed into while it is open: a click elsewhere only closes it, as a menu's does.
    var close: (() -> Void)?
    let content: AnyView
}

struct FieldListKey: PreferenceKey {
    static var defaultValue: [FieldList] { [] }
    static func reduce(value: inout [FieldList], nextValue: () -> [FieldList]) { value += nextValue() }
}

private struct FieldListRowsKey: EnvironmentKey { static let defaultValue: Int? = nil }
private struct ScrolledFieldListKey: EnvironmentKey { static let defaultValue = false }
private struct FormScrollKey: EnvironmentKey { static var defaultValue: ScrollViewProxy? { nil } }

extension EnvironmentValues {
    /// Set while the list has less room than it asks for: how many rows a long list in it keeps in view, scrolling the
    /// rest itself, before all of it scrolls.
    var fieldListRows: Int? {
        get { self[FieldListRowsKey.self] }
        set { self[FieldListRowsKey.self] = newValue }
    }
    /// Whether all of the list scrolls: its ground is then drawn around the scroll, not in it.
    fileprivate var scrolledFieldList: Bool {
        get { self[ScrolledFieldListKey.self] }
        set { self[ScrolledFieldListKey.self] = newValue }
    }
    /// What scrolls the form, or the open list, that a control stands in: for one that moves its choice by the keyboard
    /// and may be taller than what is in view.
    var formScroll: ScrollViewProxy? {
        get { self[FormScrollKey.self] }
        set { self[FormScrollKey.self] = newValue }
    }
}

/// An open list's floating ground.
private struct FieldListChrome: ViewModifier {
    @Environment(\.scrolledFieldList) private var scrolled

    func body(content: Content) -> some View {
        if scrolled { content } else { content.menuChrome() }
    }
}

/// Where an open list lies in its frame.
enum FieldListPlace {
    /// Below the field when it fits there, or when there is more room below than above it; else above. Never past the
    /// frame's edges, and never taller than the room it has.
    static func frame(anchor: CGRect, size: CGSize, in bounds: CGRect) -> CGRect {
        let gap = Space.tight, edge = Space.base
        let below = bounds.maxY - edge - (anchor.maxY + gap), above = anchor.minY - gap - (bounds.minY + edge)
        let hangs = size.height <= below || below >= above
        let height = min(size.height, max(hangs ? below : above, 0))
        let width = min(size.width, max(bounds.width - 2 * edge, 0))
        let x = min(max(anchor.minX, bounds.minX + edge), bounds.maxX - edge - width)
        return CGRect(x: x, y: hangs ? anchor.maxY + gap : anchor.minY - gap - height, width: width, height: height)
    }
}

extension View {
    /// Draws the lists its fields open, over everything in it.
    func fieldListHost() -> some View {
        overlayPreferenceValue(FieldListKey.self) { lists in
            GeometryReader { room in
                ForEach(Array(lists.enumerated()), id: \.offset) { _, list in
                    if let close = list.close {
                        Color.clear.contentShape(Rectangle()).onTapGesture(perform: close).accessibilityHidden(true)
                    }
                    FieldListLayout(anchor: room[list.anchor], width: list.width, maxWidth: list.maxWidth) {
                        ViewThatFits(in: .vertical) {
                            list.content
                            ForEach([12, 8, 4, 2], id: \.self) { rows in list.content.environment(\.fieldListRows, rows) }
                            ScrollViewReader { reader in
                                ScrollView {
                                    list.content.environment(\.fieldListRows, 2).environment(\.scrolledFieldList, true).environment(\.formScroll, reader)
                                }
                                .scrollBounceBehavior(.basedOnSize)
                                .clipShape(RoundedRectangle(cornerRadius: Radius.panel))
                                .menuChrome()
                                .onChange(of: list.current) { _, row in if let row { reader.scrollTo(row) } }
                            }
                        }
                    }
                }
            }
        }
    }

    /// The ground of what a field opens: `menuChrome`, left to the scroll around it where all of it scrolls.
    func fieldListChrome() -> some View { modifier(FieldListChrome()) }

    /// Opens `list` from this field while `isOpen`, in the layer of the frame it stands in.
    /// `close` is for one the field is not typed into: a click elsewhere then only closes it.
    func fieldList(isOpen: Bool, current: AnyHashable? = nil, width: CGFloat? = nil, maxWidth: CGFloat = .infinity,
                   close: (() -> Void)? = nil, @ViewBuilder _ list: () -> some View) -> some View {
        modifier(FieldListOpener(isOpen: isOpen, current: current, width: width, maxWidth: maxWidth, close: close, list: list()))
    }
}

private struct FieldListOpener<List: View>: ViewModifier {
    let isOpen: Bool
    let current: AnyHashable?
    let width: CGFloat?
    let maxWidth: CGFloat
    let close: (() -> Void)?
    let list: List

    func body(content: Content) -> some View {
        content
            .anchorPreference(key: FieldListKey.self, value: .bounds) { anchor in
                isOpen ? [FieldList(anchor: anchor, width: width, maxWidth: maxWidth, current: current, close: close, content: AnyView(list))] : []
            }
    }
}

private struct FieldListLayout: Layout {
    let anchor: CGRect
    let width: CGFloat?
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let list = subviews.first else { return }
        let wanted = min(width ?? anchor.width, maxWidth)
        let natural = list.sizeThatFits(ProposedViewSize(width: wanted, height: nil))
        let frame = FieldListPlace.frame(anchor: anchor.offsetBy(dx: bounds.minX, dy: bounds.minY),
                                         size: CGSize(width: wanted, height: natural.height), in: bounds)
        // One that shrinks to fit is lower than the room it was offered: it stands on its field all the same.
        let above = frame.maxY <= anchor.minY + bounds.minY
        list.place(at: CGPoint(x: frame.minX, y: above ? frame.maxY : frame.minY), anchor: above ? .bottomLeading : .topLeading,
                   proposal: ProposedViewSize(frame.size))
    }
}
