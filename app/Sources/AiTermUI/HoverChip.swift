import SwiftUI

/// A one-line chip raised above what the pointer is over, at once, with no tooltip delay: the footer's
/// `resets Sat 12:00` over a usage reading, a sidebar badge's `Done`, `Approved` or `Merged`.
///
/// `Size.chip` tall, `Space.tight` across, in `Typography.help` (tabular), on the popover's ground
/// (`Palette.menu`) inside its firm edge (`Palette.borderStrong`), so the row it rises over does not show
/// through. Its words default to `Palette.text`; a caller can recede some of them by styling its own `Text`.
/// It sits at its own width, whatever raised it, unless `maxWidth` caps it: past the cap its words are cut at the
/// tail (a failed SSH tunnel's reason, laid beside a project's name with only the heading's width to run into).
///
/// Raised (`raisingHoverChip`), it stands above what the pointer is over. Laid (`layingHoverChip`), it sits on that
/// view's own line instead, for a view whose row draws nothing past it: a project heading, whose list row clips
/// 4 pt past its pill, where a raised chip lost its upper half.
public struct HoverChip: View {
    private let text: Text
    private let maxWidth: CGFloat?
    @Environment(\.interfaceScale) private var scale

    public init(_ text: Text, maxWidth: CGFloat? = nil) { self.text = text; self.maxWidth = maxWidth }
    public init(_ words: String, maxWidth: CGFloat? = nil) { self.init(Text(words), maxWidth: maxWidth) }

    public var body: some View {
        // Capped, the frame offers the words no more than `maxWidth`, so a line that runs longer is cut at the
        // tail; the outer `fixedSize` keeps the chip at its own width below the cap.
        text
            .foregroundStyle(Palette.text)
            .font(Typography.help.tabular)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, scale(Space.tight))
            .frame(height: scale(Size.chip))
            .chipChrome(fill: Palette.menu, stroke: Palette.borderStrong)
            .frame(maxWidth: maxWidth)
            .fixedSize()
    }
}

extension View {
    /// Raises `chip` above this view while `shown`: centered on this view, with its trailing edge on this view's
    /// when `alignment` is `.trailing` (a mark at a row's end, whose chip would otherwise run past the sheet), or its
    /// leading edge on this view's when `.leading` (a mark near a row's start), its foot
    /// `Space.hairline` clear of this view's head. It takes no clicks, so the pointer stays on what raised it.
    public func raisingHoverChip(_ chip: HoverChip?, shown: Bool, alignment: HorizontalAlignment = .center) -> some View {
        modifier(RaisesHoverChip(chip: chip, shown: shown, alignment: alignment))
    }
}

private struct RaisesHoverChip: ViewModifier {
    let chip: HoverChip?
    let shown: Bool
    let alignment: HorizontalAlignment
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        content.overlay(alignment: Alignment(horizontal: alignment, vertical: .top)) {
            if shown, let chip {
                chip
                    .offset(y: -(scale(Size.chip) + scale(Space.hairline)))
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// Lays `chip` on this view's line while `shown`: centred on this view's height, its leading edge `leadingOutset`
    /// before this view's (a quiet badge's wash, which runs `Space.tight` out), running on over whatever follows. It is
    /// not drawn here but handed up to the nearest `drawingLaidHoverChips()`, which draws it over all its content, so
    /// the parts after this view (a heading's other badges, its +) cannot paint over it; with none, nothing shows.
    /// It takes no clicks.
    public func layingHoverChip(_ chip: HoverChip?, shown: Bool, leadingOutset: CGFloat = 0) -> some View {
        anchorPreference(key: LaidHoverChipKey.self, value: .bounds) { bounds in
            guard shown, let chip else { return nil }
            return LaidHoverChip(chip: chip, bounds: bounds, leadingOutset: leadingOutset)
        }
    }

    /// Draws the hover chip laid by a view inside this one (`layingHoverChip`) over all of this view's content.
    public func drawingLaidHoverChips() -> some View {
        overlayPreferenceValue(LaidHoverChipKey.self, alignment: .topLeading) { laid in
            GeometryReader { proxy in
                if let laid {
                    let bounds = proxy[laid.bounds]
                    // A frame the target's height centres the chip on it; the frame keeps the chip's own width.
                    laid.chip
                        .frame(height: bounds.height)
                        .offset(x: bounds.minX - laid.leadingOutset, y: bounds.minY)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// A chip laid on its target's line, with where the target stands.
private struct LaidHoverChip {
    let chip: HoverChip
    let bounds: Anchor<CGRect>
    let leadingOutset: CGFloat
}

/// The one hover chip laid inside a view: only the view under the pointer lays one.
private struct LaidHoverChipKey: PreferenceKey {
    static let defaultValue: LaidHoverChip? = nil
    static func reduce(value: inout LaidHoverChip?, nextValue: () -> LaidHoverChip?) { value = value ?? nextValue() }
}
