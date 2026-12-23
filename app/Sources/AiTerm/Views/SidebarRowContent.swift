import SwiftUI
import AiTermUI
import AiTermCore

/// The three sidebar rows' grid. The column keeps its own content and layout priority;
/// the trailing mark keeps its own click target. A task a signal started wears the signals disc on its avatar, which
/// opens its signal card.
///
/// Open, the row grows downward: its column starts where it did and takes the lines it needs, and the avatars and the
/// mark stay at the height they had beside the closed row's two lines, and its note's when it has one.
struct SidebarRowContent<Column: View, Mark: View>: View {
    let avatars: AvatarGroup
    var signalDisc = false
    var open = false
    var noted = false
    @ViewBuilder let column: () -> Column
    @ViewBuilder let mark: () -> Mark
    @Environment(\.interfaceScale) private var scale

    init(avatars: AvatarGroup, signalDisc: Bool = false, open: Bool = false, noted: Bool = false,
         @ViewBuilder column: @escaping () -> Column, @ViewBuilder mark: @escaping () -> Mark) {
        self.avatars = avatars; self.signalDisc = signalDisc; self.open = open; self.noted = noted
        self.column = column; self.mark = mark
    }

    var body: some View {
        HStack(alignment: open ? .top : .center, spacing: scale(Space.inset)) {
            beside { AvatarGroupView(group: avatars, signalDisc: signalDisc) }
            column()
            Spacer(minLength: scale(Space.tight))
            beside { mark() }
        }
    }

    private func beside<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ZStack {
            if open { closedLines }
            content()
        }
    }

    /// As tall as the closed row's lines inside its least height, with no width of its own.
    private var closedLines: some View {
        VStack(spacing: scale(Space.tight)) {
            Text(verbatim: " ").font(Typography.body)
            Color.clear.frame(height: scale(Size.chip))
            if noted { HelpText(" ", fixedVerticalSize: false) }
        }
        .frame(width: 0).frame(minHeight: scale(Size.row) - 2 * scale(Space.base)).hidden().accessibilityHidden(true)
    }
}

/// The label alone folds; subviews retain their clicks while folding is disabled.
struct FoldOnTap: ViewModifier {
    let enabled: Bool
    var selected = false
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(TapGesture().onEnded(action), including: enabled ? .all : .subviews)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(enabled ? .isButton : [])
            .accessibilityAddTraits(selected ? .isSelected : [])
            .modifier(DefaultAccessibilityAction(enabled: enabled, action: action))
    }
}

/// The headings' horizontal gutter, with the trailing glyph's overhang kept in screen points.
struct SidebarHeadingInset: ViewModifier {
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        content.padding(.leading, scale(Space.base)).padding(.trailing, SidebarRowLayout.trailingInset(scale))
    }
}
