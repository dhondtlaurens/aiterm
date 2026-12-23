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
/// | `FormCard(waits: true) { … }`, something the form waits for you to do first | either | its edge is amber (`raisedCard`) |
///
/// The card's edge takes its own `Hairline` of room, so what stands on it is `Space.block` clear of the edge itself.
/// Several cards stand in `FormCards`.
public struct FormCard<Content: View>: View {
    let grouped: Bool
    let waits: Bool
    let content: Content

    public init(grouped: Bool = false, waits: Bool = false, @ViewBuilder content: () -> Content) {
        self.grouped = grouped; self.waits = waits; self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: grouped ? Space.gap : Space.block) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            // A group opens with a small label, whose line already leaves room over it.
            .padding(.top, grouped ? Space.block : Space.block + Hairline.thickness)
            .padding([.horizontal, .bottom], Space.block + Hairline.thickness)
            .raisedCard(waits: waits, clickThrough: true)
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

/// What a group is for, at the top of its card: a title over a line, what else there is to say of it, and a rule under
/// all of it. An `accessory`, the switch for the whole group, stands at the right end of the title and its line.
public struct FormCardHeading<Accessory: View, More: View>: View {
    let title: String
    let line: String
    let accessory: Accessory
    let more: More

    public init(_ title: String, _ line: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder more: () -> More) {
        self.title = title; self.line = line; self.accessory = accessory(); self.more = more()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.base) {
            HStack(spacing: Space.block) {
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(title).font(Typography.card).foregroundStyle(Palette.text).frame(minHeight: Size.slot).accessibilityAddTraits(.isHeader)
                    HelpText(line).frame(maxWidth: HeadingLine.most, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                accessory
            }
            Group { more }.frame(maxWidth: HeadingLine.most, alignment: .leading)
        }
        .environment(\.helpStyle, Typography.caption)
        .padding(.bottom, Space.gap + Hairline.thickness)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

private enum HeadingLine {
    /// The most a line runs across: past it, it is hard to follow.
    static let most: CGFloat = 640
}

public extension FormCardHeading where Accessory == EmptyView, More == EmptyView {
    init(_ title: String, _ line: String) { self.init(title, line, accessory: { EmptyView() }, more: { EmptyView() }) }
}

public extension FormCardHeading where Accessory == EmptyView {
    init(_ title: String, _ line: String, @ViewBuilder more: () -> More) { self.init(title, line, accessory: { EmptyView() }, more: more) }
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
