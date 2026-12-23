import SwiftUI

/// The 16 pt neutral-wash chip a sidebar row draws for a ticket key, a vendor mark or a `+n`
/// overflow count — one shape in place of the three types (`EditorBadge`, `JiraChip`,
/// `BranchLabelView`'s `+n` chip) that each redrew it. `action` carries whether the badge is a
/// button, so a badge with no action draws its shape only; `menu` makes it open a menu instead — a
/// project header's count of Jira projects — the same chip, hovered the same way.
///
/// A `diff` extends the badge with signed line counts after its icon and label — `[mark] +12 −3`,
/// the VS Code badge on a row whose checkout has moved from the branch it started at. An empty diff
/// draws nothing extra, so a caller can pass one unconditionally.
///
/// A `suffix` closes the badge with an icon and optional short text — `[bubble] 2/5`, a merge request's
/// resolved review threads of all of them — both in the label's ink, so on a quiet badge they sit
/// back with it and on the accent they turn white with it.
///
/// A merged request uses the joined-branches suffix by itself. An approved request wears an orange corner check
/// while threads remain open, green once every thread is resolved; a ticket in Done stays green.
/// The corner is `Size.cornerBadge` wide, overhangs by `Space.hairline`
/// and has an unscaled ring of the surface’s occluding background.
///
/// A `mark` is a view drawn where the icon goes, at the icon's size: a state the badge stands for that no
/// `IconSource` draws, such as a project heading's SSH connection's ring or disc.
///
/// `hoverChip` raises a `HoverChip` of those words above the badge the moment the pointer is on it,
/// as the footer's usage reading raises when it resets: no tooltip delay, and nothing else in it. A mark-led
/// badge can lay it on its own line instead (`HoverChipPlacement.onLine`), where its row clips what rises past it.
///
/// A `.faint` badge is a quiet one whose text rests in the tertiary ink.
///
/// A `.quiet` badge drops the box at rest: its text sits on the row in secondary ink, and the wash
/// only appears under the pointer, outset by `Space.tight` so the text does not move. The sidebar's
/// project headers and task and terminal rows draw their badges this way, where four boxes in a row
/// read as clutter; everywhere else a badge keeps its box. `markInk: .label` inks the mark with the
/// text — the sidebar's badge line, where a row of brand colours competed with the status marks,
/// until its Brand colours setting is turned on — and the default `.own` keeps the vendor's colour:
/// a sheet card, a picker.
///
/// What this is *not*: a status count. `StatusCountChip` varies its tint, its ink and both its
/// fill and stroke opacity by status — a deliberate three-dimensional progression keyed to
/// urgency (muted/0.14/0.30 idle and working, amber/0.16/0.38 needs-input, accent/0.17/0.42 done),
/// not a single colour a caller could hand in. Carrying that into `Badge` would either need two
/// more parameters `Badge`'s only other shape has no use for, or flatten three real opacity pairs
/// into one and silently change two of the three statuses' pixels. Neither is acceptable, so
/// `StatusCountChip` stays its own component: a status chip that happens to be chip-shaped, not a
/// `Badge`.
public struct Badge: View {
    private let label: String?
    private let icon: IconSource?
    private let mark: AnyView?
    private let help: String?
    private let action: (() -> Void)?
    private let menu: AnyView?
    /// What VoiceOver reads in place of the label, when the label alone says too little — a count.
    private let accessibilityText: String?
    /// Exists for the Settings check chips, whose checkmark is green and whose warning is amber.
    /// Off the accent it replaces the icon's own ink — a selected row included; on the accent it
    /// yields to white like everything else there.
    private let iconTint: Color?
    private let diff: Diff?
    /// The mark the icon wears on its corner, if any. Without an icon there is nothing to wear it.
    private let corner: SettledMark.Kind?
    private let suffix: Suffix?
    /// The words raised above the badge, or laid on its line, under the pointer, if any.
    private let hoverChip: String?
    private let hoverChipPlacement: HoverChipPlacement
    /// The widest the hover chip may stand, its words cut at the tail past it; `nil` for its own width.
    private let hoverChipMaxWidth: CGFloat?
    private let style: Style
    private let markInk: MarkInk

    /// Whether the badge draws its box at rest.
    public enum Style: Equatable, Sendable {
        /// The wash is always there. The default.
        case boxed
        /// Boxed, its label in the surface's secondary ink: a count beside the thing it adds to.
        case recessed
        /// No wash until the pointer is over it; the label in the surface's secondary ink.
        case quiet
        /// A quiet badge that rests further back: the label in the surface's tertiary ink. A project heading's
        /// tunnel that is off, a name with nothing to report.
        case faint

        /// No box at rest and no padding of its own: `.quiet` and `.faint`.
        var isQuiet: Bool { self == .quiet || self == .faint }
    }

    /// Where the badge's hover chip stands.
    public enum HoverChipPlacement {
        /// Above the badge (`raisingHoverChip`): centred on it, or with `.trailing` ending at its trailing edge, or with
        /// `.leading` starting at its leading edge. The default, centred.
        case raised(HorizontalAlignment)
        /// On the badge's line (`layingHoverChip`), over its wash: a quiet badge's chip starts `Space.tight` before it,
        /// where its wash does. It shows only inside a `drawingLaidHoverChips()` container.
        case onLine
    }

    /// What inks the badge's mark off the accent.
    public enum MarkInk: Equatable, Sendable {
        /// The icon's own colour: a vendor mark in its brand's. The default.
        case own
        /// The label's ink: on a quiet badge, the surface's secondary ink.
        case label
    }

    /// Lines added and removed, drawn after the label as `+added −removed`. A standard shape, not an
    /// AiTerm type: the badge does not know what the counts are measured against.
    public struct Diff: Equatable, Sendable {
        enum Side: Equatable, Sendable { case added, removed }
        struct Segment: Equatable, Sendable { var side: Side, text: String }

        public var added: Int, removed: Int
        public init(added: Int, removed: Int) { self.added = added; self.removed = removed }

        var isEmpty: Bool { added <= 0 && removed <= 0 }

        /// What is drawn, in order. A side with nothing to count is left out rather than drawn as
        /// `+0`; the removal sign is a true minus (U+2212), which sets at the width of the plus.
        var segments: [Segment] {
            (added > 0 ? [Segment(side: .added, text: "+\(added)")] : [])
                + (removed > 0 ? [Segment(side: .removed, text: "\u{2212}\(removed)")] : [])
        }
    }

    /// An icon and optional short text drawn after the label and the diff. A standard shape, not an AiTerm
    /// type: the badge does not know what the text counts. The glyph and its text sit
    /// `Space.hairline` apart, as a diff's two counts do, so they read as one figure.
    public struct Suffix: Equatable, Sendable {
        public var icon: IconSource, text: String
        public init(icon: IconSource, text: String = "") { self.icon = icon; self.text = text }
    }

    @Environment(\.surface) private var surface
    @Environment(\.interfaceScale) private var scale

    @State private var hovered: Bool = false
    #if DEBUG
    @Environment(\.badgeHoverSeeded) private var hoverSeeded
    #endif

    /// Under the pointer, or, in a debug build, seeded so (`badgeHoverSeeded`).
    private var isHovered: Bool {
        #if DEBUG
        hovered || hoverSeeded
        #else
        hovered
        #endif
    }

    public init(_ label: String? = nil,
                icon: IconSource? = nil,
                help: String? = nil,
                iconTint: Color? = nil,
                diff: Diff? = nil,
                suffix: Suffix? = nil,
                corner: SettledMark.Kind? = nil,
                hoverChip: String? = nil,
                style: Style = .boxed,
                markInk: MarkInk = .own,
                accessibilityLabel: String? = nil,
                action: (() -> Void)? = nil) {
        self.init(label, icon: icon, mark: nil, help: help, iconTint: iconTint, diff: diff, suffix: suffix, corner: corner,
                  hoverChip: hoverChip, style: style, markInk: markInk, accessibilityLabel: accessibilityLabel,
                  action: action, menu: nil)
    }

    /// A badge led by `mark` in place of an icon, drawn in the icon's square. `hoverChipPlacement` says where its hover
    /// chip stands (`HoverChipPlacement`). `hoverChipMaxWidth` caps the chip, its words cut at the tail.
    public init<Mark: View>(_ label: String,
                            help: String? = nil,
                            hoverChip: String? = nil,
                            hoverChipPlacement: HoverChipPlacement = .raised(.center),
                            hoverChipMaxWidth: CGFloat? = nil,
                            style: Style = .boxed,
                            accessibilityLabel: String? = nil,
                            action: @escaping () -> Void,
                            @ViewBuilder mark: () -> Mark) {
        self.init(label, icon: nil, mark: AnyView(mark()), help: help, iconTint: nil, diff: nil, suffix: nil, corner: nil,
                  hoverChip: hoverChip, hoverChipPlacement: hoverChipPlacement, hoverChipMaxWidth: hoverChipMaxWidth,
                  style: style, markInk: .own, accessibilityLabel: accessibilityLabel,
                  action: action, menu: nil)
    }

    /// A badge that opens a menu of `items` when clicked.
    public init<Items: View>(_ label: String? = nil,
                             icon: IconSource? = nil,
                             help: String? = nil,
                             style: Style = .boxed,
                             markInk: MarkInk = .own,
                             accessibilityLabel: String? = nil,
                             @ViewBuilder menu items: () -> Items) {
        self.init(label, icon: icon, mark: nil, help: help, iconTint: nil, diff: nil, suffix: nil, corner: nil, hoverChip: nil,
                  style: style, markInk: markInk, accessibilityLabel: accessibilityLabel, action: nil, menu: AnyView(items()))
    }

    private init(_ label: String?, icon: IconSource?, mark: AnyView?, help: String?, iconTint: Color?, diff: Diff?, suffix: Suffix?,
                 corner: SettledMark.Kind?, hoverChip: String?, hoverChipPlacement: HoverChipPlacement = .raised(.center),
                 hoverChipMaxWidth: CGFloat? = nil, style: Style, markInk: MarkInk, accessibilityLabel: String?,
                 action: (() -> Void)?, menu: AnyView?) {
        self.label = label
        self.icon = icon
        self.mark = mark
        self.help = help
        self.iconTint = iconTint
        self.diff = diff.flatMap { $0.isEmpty ? nil : $0 }
        self.suffix = suffix
        self.corner = corner
        self.hoverChip = hoverChip.flatMap { $0.isEmpty ? nil : $0 }
        self.hoverChipPlacement = hoverChipPlacement
        self.hoverChipMaxWidth = hoverChipMaxWidth
        self.style = style
        self.markInk = markInk
        self.accessibilityText = accessibilityLabel
        self.action = action
        self.menu = menu
    }

    /// The wash a badge draws, isolated as a pure function so the colour rule is testable without
    /// rendering a view. A quiet badge draws none at rest and the ordinary hovered wash under the
    /// pointer.
    static func fill(surface: Surface, hovered: Bool, style: Style = .boxed) -> Color {
        if hovered { return surface.badgeWashHovered }
        return style.isQuiet ? .clear : surface.badgeWash
    }

    /// The label's ink, isolated the same way `fill` is: the surface's ink in a box. A quiet badge
    /// inks its label in the surface's secondary ink instead: with no box to hold it, the text has
    /// to sit back from the row's title on its own; a faint badge, further back still, the tertiary ink. A recessed one keeps its box and takes the secondary ink.
    static func labelInk(surface: Surface, style: Style = .boxed) -> Color {
        switch style {
        case .boxed: surface.ink
        case .quiet, .recessed: surface.secondaryInk
        case .faint: surface.tertiaryInk
        }
    }

    public var body: some View {
        // `fixedSize` on all three: a badge is a chip at its own width, never squeezed or stretched
        // by the row around it, whether or not it is a button.
        if let menu {
            // `AddMenu`'s recipe: a menu with no bezel and no indicator, so the label is the chip.
            Menu { menu } label: { shape }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { hovered = $0 }
                .ifHelp(help)
                .ifAccessibilityLabel(accessibilityText ?? label ?? help)
        } else if let action {
            Button(action: action) { shape }
                .buttonStyle(.plain)
                .fixedSize()
                .onHover { hovered = $0 }
                .modifier(BadgeHoverChip(chip: raised, shown: isHovered, placement: hoverChipPlacement,
                                          leadingOutset: style.isQuiet ? scale(Space.tight) : 0))
                .ifHelp(help)
                .ifAccessibilityLabel(accessibilityText ?? label ?? help)
        } else if hoverChip != nil {
            // Not a button, but it still answers the pointer with its chip, and its wash with it.
            shape.fixedSize()
                .onHover { hovered = $0 }
                .modifier(BadgeHoverChip(chip: raised, shown: isHovered, placement: hoverChipPlacement,
                                          leadingOutset: style.isQuiet ? scale(Space.tight) : 0))
                .ifHelp(help)
                .ifAccessibilityLabel(accessibilityText ?? label ?? help)
        } else {
            shape.fixedSize().ifHelp(help).ifAccessibilityLabel(accessibilityText ?? label ?? help)
        }
    }

    private var raised: HoverChip? { hoverChip.map { HoverChip($0, maxWidth: hoverChipMaxWidth) } }

    private var shape: some View {
        // A quiet badge has no padding of its own, so its text lines up with the row's title; its
        // hover wash is drawn `Space.tight` outside it, where a boxed badge's padding would be.
        // The content shape makes a quiet badge's gaps clickable, where its clear wash would not be.
        content
            .contentShape(Rectangle())
            .background {
                Color.clear.chipChrome(fill: Self.fill(surface: surface, hovered: isHovered, style: style))
                    .padding(.horizontal, style.isQuiet ? -scale(Space.tight) : 0)
            }
    }

    /// A diff count's ink, isolated the same way `labelInk` is: green and red off the accent — a
    /// selected row included — and on it the surface's own white, like everything else there.
    static func diffInk(surface: Surface, side: Diff.Side) -> Color {
        if surface.isOnAccent { return surface.ink }
        return side == .added ? Palette.diffAdded : Palette.diffRemoved
    }

    // Icon-only: `EditorBadge`'s `Size.avatar` width. Anything with text — a label, a diff, a
    // suffix, or several, after an icon or not: `Space.tight` throughout — leading, trailing, and
    // between icon, label, diff and suffix. All of them: `Size.chip` tall. Quiet: the same, less the
    // outer padding, which its hover wash draws into instead.
    // Every token below is read through `scale`; the badge is a chip at whatever scale it sits in.
    @ViewBuilder
    private var content: some View {
        let inset = style.isQuiet ? 0 : scale(Space.tight)
        if let icon, label == nil, diff == nil, suffix == nil {
            iconView(icon)
                .frame(width: style.isQuiet ? scale(Self.iconSize) : scale(Size.avatar), height: scale(Size.chip))
        } else if icon != nil || mark != nil || label != nil || diff != nil || suffix != nil {
            HStack(spacing: scale(Space.tight)) {
                // Over an empty square, so the mark offers no baseline: the badge's is its words', whatever the caller's
                // view is. An AppKit-backed one (a connecting tunnel's turning ring) puts its own at its top.
                if let mark { Color.clear.frame(width: scale(Self.iconSize), height: scale(Self.iconSize)).overlay { mark } }
                else if let icon { iconView(icon) }
                if let label { labelView(label) }
                if let diff { diffView(diff) }
                if let suffix { suffixView(suffix) }
            }
            .padding(.horizontal, inset)
            .frame(height: scale(Size.chip))
        }
    }

    /// The icon's tint, isolated the same way `labelInk` is. Off the accent — a selected row
    /// included — it is the caller's `override`, else the label's ink under `markInk: .label`, and
    /// `nil` lets `Icon` fall back to the brand's own colour; on it, the surface's ink — the same
    /// "everything on it turns white" rule the label follows.
    static func iconTint(surface: Surface, override: Color? = nil, markInk: MarkInk = .own, style: Style = .boxed) -> Color? {
        if surface.isOnAccent { return surface.ink }
        if let override { return override }
        return markInk == .label ? labelInk(surface: surface, style: style) : nil
    }

    /// The icon's own drawn size inside the badge — smaller than `Size.chip` so it sits inside the
    /// chip's own padding rather than filling it edge to edge.
    private static let iconSize: CGFloat = 10

    private func iconView(_ source: IconSource) -> some View {
        Icon(source, size: scale(Self.iconSize),
             tint: Self.iconTint(surface: surface, override: iconTint, markInk: markInk, style: style))
            .overlay(alignment: .bottomTrailing) {
                if let corner {
                    CornerMark(kind: corner, ground: surface.occludingBackground)
                        .frame(width: scale(Size.cornerBadge), height: scale(Size.cornerBadge))
                        .offset(x: scale(Space.hairline), y: scale(Space.hairline))
                }
            }
    }

    /// `+12 −3`: the two counts sit `Space.hairline` apart, closer than the label before them, so
    /// they read as one figure.
    private func diffView(_ diff: Diff) -> some View {
        HStack(spacing: scale(Space.hairline)) {
            ForEach(diff.segments, id: \.text) { segment in
                Text(segment.text)
                    .font(Typography.chip.tabular)
                    .foregroundStyle(Self.diffInk(surface: surface, side: segment.side))
            }
        }
    }

    private func labelView(_ text: String) -> some View {
        Text(text)
            .font(Typography.chip.tabular)
            .foregroundStyle(Self.labelInk(surface: surface, style: style))
    }

    /// `[bubble] 2/5`: the glyph at the badge's icon size and its text in the chip face (tabular),
    /// `Space.hairline` apart, both in the label's ink (`labelInk`).
    private func suffixView(_ suffix: Suffix) -> some View {
        let ink = Self.labelInk(surface: surface, style: style)
        return HStack(spacing: scale(Space.hairline)) {
            Icon(suffix.icon, size: scale(Self.iconSize), tint: ink)
            if !suffix.text.isEmpty {
                Text(suffix.text)
                    .font(Typography.chip.tabular)
                    .foregroundStyle(ink)
            }
        }
    }
}

/// `Badge(corner:)`'s corner mark: a `SettledMark` disc, inside a ring of the ground it sits on so it reads apart
/// from the icon it overlaps. The ring is a hairline and does not scale.
private struct CornerMark: View {
    let kind: SettledMark.Kind
    let ground: Color
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        SettledMark(kind, size: scale(Size.cornerBadge))
            .background { Circle().stroke(ground, lineWidth: Self.ring) }
    }

    /// The ring that cuts the disc from the icon beneath, stroked on the disc's edge under its fill,
    /// so a one-point hairline shows outside it. Unscaled, as every border is.
    private static let ring: CGFloat = 2
}

private extension View {
    @ViewBuilder
    func ifHelp(_ text: String?) -> some View {
        if let text {
            help(text)
        } else {
            self
        }
    }

    /// What VoiceOver reads: the label, or — for a badge that is only a mark — its tooltip, which
    /// names what the mark stands for.
    @ViewBuilder
    func ifAccessibilityLabel(_ text: String?) -> some View {
        if let text {
            accessibilityLabel(text)
        } else {
            self
        }
    }
}

/// A badge's hover chip, where its placement puts it.
private struct BadgeHoverChip: ViewModifier {
    let chip: HoverChip?
    let shown: Bool
    let placement: Badge.HoverChipPlacement
    let leadingOutset: CGFloat

    func body(content: Content) -> some View {
        switch placement {
        case .raised(let alignment): content.raisingHoverChip(chip, shown: shown, alignment: alignment)
        case .onLine: content.layingHoverChip(chip, shown: shown, leadingOutset: leadingOutset)
        }
    }
}

#if DEBUG
private struct BadgeHoverSeededKey: EnvironmentKey { static let defaultValue = false }

public extension EnvironmentValues {
    /// Draws a badge as if the pointer were on it, its wash and its hover chip up: a snapshot's or a test's seeded
    /// hover, which no pointer can give a capture.
    var badgeHoverSeeded: Bool {
        get { self[BadgeHoverSeededKey.self] }
        set { self[BadgeHoverSeededKey.self] = newValue }
    }
}
#endif
