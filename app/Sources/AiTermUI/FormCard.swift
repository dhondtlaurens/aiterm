import SwiftUI

private struct FormGroupedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Whether a row stands in a group, whose rows' labels recede.
    var formGrouped: Bool {
        get { self[FormGroupedKey.self] }
        set { self[FormGroupedKey.self] = newValue }
    }
}

/// A form's rows on one card (`raisedCard`). Space alone parts them.
///
/// | Variant | Between rows | A row's label beside its control |
/// | --- | --- | --- |
/// | `FormCard { … }`, a form of single rows | `Space.block` | `Palette.text` |
/// | `FormCard(grouped: true) { … }`, rows that say one thing together, under a `FormCardHeading` or on their own | `Space.gap` | `Palette.muted` |
///
/// The card's edge takes its own `Hairline` of room, so what stands on it is `Space.block` clear of the edge itself.
/// Several cards stand in `FormCards`.
public struct FormCard<Content: View>: View {
    let grouped: Bool
    let content: Content

    public init(grouped: Bool = false, @ViewBuilder content: () -> Content) { self.grouped = grouped; self.content = content() }

    public var body: some View {
        VStack(alignment: .leading, spacing: grouped ? Space.gap : Space.block) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A group opens with a small label, whose line already leaves room over it.
            .padding(.top, grouped ? Space.block : Space.block + Hairline.thickness)
            .padding([.horizontal, .bottom], Space.block + Hairline.thickness)
            .raisedCard(clickThrough: true)
            .environment(\.formGrouped, grouped)
    }
}

/// A form's cards under each other, `Space.block` apart.
public struct FormCards<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.block) { content }
    }
}

/// What a group is for, at the top of its card: a title over a line, and a rule under both.
public struct FormCardHeading: View {
    let title: String
    let line: String
    /// The most a line runs across: past it, it is hard to follow.
    private static let lineWidth: CGFloat = 640

    public init(_ title: String, _ line: String) { self.title = title; self.line = line }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Typography.card).foregroundStyle(Palette.text).frame(minHeight: Size.slot).accessibilityAddTraits(.isHeader)
            Text(line).font(Typography.caption).foregroundStyle(Palette.muted).lineSpacing(Space.hairline).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: Self.lineWidth, alignment: .leading)
                .padding(.top, Space.hairline).padding(.bottom, Space.gap)
            Hairline()
        }
    }
}

/// A field under its own heading, for one that wants the card's whole width: the label at the left, a button for it at
/// the right end of the same line, the field under both.
public struct HeadedField<Accessory: View, Content: View>: View {
    let label: String
    let accessory: Accessory
    let content: Content

    public init(_ label: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.label = label; self.accessory = accessory(); self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.snug) {
            VStack(alignment: .leading, spacing: Space.tight) {
                HStack(spacing: Space.base) {
                    Text(label).font(Typography.label).foregroundStyle(Palette.muted).frame(minHeight: Size.slot)
                    Spacer(minLength: 0)
                    accessory
                }
                Group(subviews: content) { parts in parts.first }
            }
            Group(subviews: content) { parts in ForEach(parts.dropFirst()) { $0 } }
        }
        .environment(\.helpStyle, Typography.caption)
    }
}

public extension HeadedField where Accessory == EmptyView {
    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.init(label, accessory: { EmptyView() }, content: content)
    }
}
