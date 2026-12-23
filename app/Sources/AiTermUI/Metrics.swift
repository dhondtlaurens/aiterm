import SwiftUI

// The scales every AiTerm surface is drawn from.
//
// Where macOS publishes a scale, these are mostly *its* numbers rather than a house set: the system
// text styles and AppKit's control sizes; the radii are AppKit's one step rounder. That is the whole
// argument for them —
// a new control takes its height, radius and text size from here instead of from whatever looked
// right beside its neighbour.
//
// A consistency audit (17 Sep 2026) counted nine text sizes, five corner radii, seventeen padding
// values, two chip heights and three form footers across `Views/` before this file existed. This
// file is the source of truth; see `app/Sources/AiTermUI/README.md`.

/// Distance between things. Three named steps off the 4 pt rhythm (`hairline`, `snug`, `inset`)
/// earn their place inside chips, control tracks and field interiors, where the rhythm's own steps
/// are the wrong size.
public enum Space {
    /// Inside a segmented track, between it and its selected segment.
    public static let hairline: CGFloat = 2
    /// Icon to label inside a chip.
    public static let tight: CGFloat = 4
    /// A label to its control; a branch name to its `+n` chip.
    public static let snug: CGFloat = 6
    /// Related controls; a row's leading padding.
    public static let base: CGFloat = 8
    /// The one off-rhythm step at this width: a text field's horizontal interior padding
    /// and, at the same width, the gap between a row's avatar and
    /// its text (`SidebarView`) and between a footer row's vendor mark and its text
    /// (`SidebarFooter`). Also the sidebar `List`'s own inset, which the sidebar footer — below the
    /// list, not in it — adds back to line up with the rows. Off the 8 pt rhythm on purpose — at 8
    /// the text crowds the field's stroke, at 12 a short value looks lost.
    public static let inset: CGFloat = 10
    /// Two fields side by side; the quiet badges along a sidebar row's subtitle line, which have
    /// no box to separate them.
    public static let gap: CGFloat = 12
    /// Field to field, section to section, and a form footer's padding.
    public static let block: CGFloat = 16
    /// A task row's indent under its project; a form header's top.
    public static let section: CGFloat = 20
    /// The form gutter.
    public static let margin: CGFloat = 24
    /// One section of the sidebar to the next: past ``section``, which parts two groups within one.
    public static let part: CGFloat = 32
}

/// The house radii, a step rounder than AppKit's (4, 6, 8 and a popover's 10): the layered
/// foundation picked on 13 Nov 2026 draws every shape one step softer.
public enum Radius {
    /// Badges, the `+n` chip, a menu row's highlight, the provider tile, a segment in its track.
    public static let chip: CGFloat = 5
    /// Fields, buttons, segmented tracks and sidebar rows.
    public static let control: CGFloat = 7
    /// Cards and the boxed groups in Settings.
    public static let group: CGFloat = 10
    /// Menus, dropdowns, the completion popup.
    public static let panel: CGFloat = 12
}

/// Heights, widths and diameters: the sidebar's own widths, every control and row height, and the
/// marks drawn inside them.
public enum Size {
    /// A ticket key of up to eight characters in the pickers' key face (`Typography.caption`, tabular).
    public static let pickerTicketKey: CGFloat = 74
    /// A Jira project key without the ticket number, shared by both project pickers.
    public static let pickerProjectKey: CGFloat = 64
    /// A request's sigil and four-digit number in the picker results.
    public static let pickerRequestKey: CGFloat = 44

    /// The width the sidebar opens at when there is no saved frame. It is sized to a task row rather
    /// than to the footer: at 360 a row carrying a Jira key, a diff and a `+n` squeezes its branch
    /// to `feat/f…t-side`; here the branch keeps its type, the ticket's prefix and its tail, and a
    /// branch without a ticket beside it nearly fits whole (proposal, 23 Sep 2026).
    public static let sidebarWidth: CGFloat = 420
    /// The sidebar cannot be narrowed past this. Each sidebar footer row is three equal columns, and
    /// a column has to fit its widest reading: a window at 100 %. A number sits in the width of
    /// `100%` whatever it says, and a reset waits under the pointer in a chip of its own, so no
    /// reading is wider than that one.
    /// `SidebarFooterGeometryTests.theWidestColumnFitsTheMinimumSidebarWidth` holds this honest.
    /// The context row's widest case — a full window — fits too, held
    /// by `SidebarFooterGeometryTests.theWidestContextRowFitsTheMinimumSidebarWidth`.
    ///
    /// Was 395 while each vendor row also carried its `ctx` segment; that moved to the footer's
    /// task row, which carries nothing else, so the minimum came back to 360.
    public static let sidebarMinWidth: CGFloat = 360
    /// Every chip: the Jira key, the VS Code badge, `+n`, a status count.
    public static let chip: CGFloat = 16
    /// The click target the sidebar's trailing column is built from.
    public static let slot: CGFloat = 20
    /// A row in a menu, a dropdown or the completion popup; the sidebar's Projects header and a
    /// `DividerRow`; and a sidebar footer row and its System and Usage headings.
    public static let menuRow: CGFloat = 24
    /// A field, a pop-up button (`.controlSize(.large)`), a segmented track, a push button
    /// (`PushButtonStyle`).
    public static let control: CGFloat = 28
    /// A project header.
    public static let projectRow: CGFloat = 28
    /// A task or terminal row: its two lines (a 16 pt title, `Space.tight`, a 16 pt chip line)
    /// inside `Space.base` above and below. Was 44, with 5 pt around the text and a 2 pt gap
    /// between the lines, which read as cramped (proposal A, 23 Sep 2026).
    public static let row: CGFloat = Space.base + chip + Space.tight + chip + Space.base
    /// The most a row open on its work is tall, its header included: a timeline with all its lanes fits, and a longer
    /// pane scrolls inside.
    public static let openRow: CGFloat = 400
    /// A vendor mark in an avatar group, and the provider tile beside a project name. Also an
    /// icon-only `Badge`'s width.
    public static let avatar: CGFloat = 18
    /// A mark that leads a line of text and stands no taller than it: the Notice's amber
    /// exclamation mark beside its `Typography.label` title.
    public static let inlineMark: CGFloat = 12
    /// A vendor mark outside an avatar group: the sidebar footer, the agent picker.
    public static let vendorMark: CGFloat = 16
    /// A status mark on a row, and the sidebar footer's ring drawn to its recipe. A row's mark sits in
    /// the trailing column, so this is ``trailingGlyph``, declared as an alias; inside a count chip it
    /// is drawn at ``statusMarkSmall``.
    public static let statusMark = trailingGlyph
    /// The smaller status mark drawn inside a count chip, where ``statusMark``'s usual size would
    /// overflow it; and a tone's ring, leading a Settings card's status line.
    public static let statusMarkSmall: CGFloat = 8
    /// The ink in the sidebar's trailing column, centred in a ``slot``.
    public static let trailingGlyph: CGFloat = 10
    /// The column a project row's disclosure chevron sits in, leading its provider tile. Its own
    /// name, not ``trailingGlyph``'s: that one feeds the trailing column's inset arithmetic, and a
    /// change there must not move this glyph.
    public static let chevron: CGFloat = 10
    /// The `SettledMark` a `Badge(corner:)` wears on its icon's corner: green for a ticket done, or an approved
    /// request's check, orange while threads remain open and green once all are resolved. Over the badge's 10 pt
    /// icon, overhanging it by `Space.hairline`; large enough for the check to read.
    public static let cornerBadge: CGFloat = 8
    /// A line of an editor of a few lines, and of the prompt that fills its step, in `Typography.promptMono`.
    public static let editorLine: CGFloat = 16
    public static let promptLine: CGFloat = 20
    /// A vendor mark in a picker's result row, small enough to sit inside a ``menuRow``.
    public static let pickerRowLogo: CGFloat = 11
    /// The bar under a `TabBar`'s selected tab, drawn over the form header's rule: twice a
    /// hairline, so it reads as the selection rather than as a second rule. A stroke, so it does
    /// not scale.
    public static let tabIndicator: CGFloat = 2
    /// The least of a project heading's name kept on a narrow sidebar before its SSH tunnels go behind `+n`: the first
    /// few characters and the ellipsis, enough to tell the project by. A shorter name keeps its own width (4 Dec 2026).
    public static let headingNameMinimum: CGFloat = 48
    /// The stop the Operator's status line makes on a folded project's heading, standing in for the marks of the
    /// tasks it hides: a filled dot in the line's ink, half a ``trailingGlyph`` across. The line stops this far from
    /// its centre, as it stops ``Space/base`` from a mark's (the picked drawing, 25 Nov 2026).
    public static let statusStop: CGFloat = 5
}

/// A text style's parts, kept separate so `Typography` can declare size, weight and design
/// independently and `nsFont` below can consult all three rather than guessing at the ones a single
/// `Font` value would hide. `View.font(_:)` takes a `TypeStyle` directly, so call sites are unchanged.
public struct TypeStyle: Sendable, Equatable {
    public let size: CGFloat
    public let weight: Font.Weight
    public let design: Font.Design
    /// Whether every digit takes one width (`.monospacedDigit()`), so a count, a time or a percentage
    /// does not shift as it changes and a column of them lines up — in the system face, which is for
    /// words; the monospaced face is for code alone.
    public let tabularFigures: Bool
    /// What is added to every letter's advance, at the standard size: `.font(_:)` applies it with the
    /// style, and `nsFont` carries it in the monospaced face's advance.
    public let tracking: CGFloat

    public init(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default, tabularFigures: Bool = false,
                tracking: CGFloat = 0) {
        self.size = size
        self.weight = weight
        self.design = design
        self.tabularFigures = tabularFigures
        self.tracking = tracking
    }

    /// The same style with tabular figures: `Typography.chip.tabular` for a count on a chip.
    public var tabular: TypeStyle { TypeStyle(size: size, weight: weight, design: design, tabularFigures: true, tracking: tracking) }

    /// The same style at `scale`. Not rounded: text that grew faster than the whole-point layout
    /// around it would clip, and the system face sets cleanly at fractional sizes.
    public func scaled(by scale: InterfaceScale) -> TypeStyle {
        scale.factor == 1 ? self
            : TypeStyle(size: size * scale.factor, weight: weight, design: design, tabularFigures: tabularFigures,
                        tracking: tracking * scale.factor)
    }

    public var font: Font {
        let font = Font.system(size: size, weight: weight, design: design)
        return tabularFigures ? font.monospacedDigit() : font
    }

    /// The same style, for the handful of AppKit views (`NSPopUpButton`, `NSTextView`) that take an
    /// `NSFont` rather than a SwiftUI `Font`. Consults size and weight rather than narrowing to just
    /// the size; `design` only distinguishes `.monospaced` from everything else, since no token uses
    /// `.rounded` or `.serif` — both fall through to the system default.
    public var nsFont: NSFont {
        let nsWeight: NSFont.Weight
        switch weight {
        case .ultraLight: nsWeight = .ultraLight
        case .thin: nsWeight = .thin
        case .light: nsWeight = .light
        case .medium: nsWeight = .medium
        case .semibold: nsWeight = .semibold
        case .bold: nsWeight = .bold
        case .heavy: nsWeight = .heavy
        case .black: nsWeight = .black
        default: nsWeight = .regular
        }
        if design == .monospaced {
            let font = NSFont.monospacedSystemFont(ofSize: size, weight: nsWeight)
            guard tracking != 0 else { return font }
            // A view that takes an `NSFont` has nothing to add the tracking with, so the font carries it in its advance.
            let tracked = font.fontDescriptor.addingAttributes([.fixedAdvance: font.maximumAdvancement.width + tracking])
            return NSFont(descriptor: tracked, size: size) ?? font
        }
        return tabularFigures ? .monospacedDigitSystemFont(ofSize: size, weight: nsWeight) : .systemFont(ofSize: size, weight: nsWeight)
    }
}

public extension View {
    /// Sets `style` at the environment's `InterfaceScale`, so text in a scaled subtree grows without
    /// the call site knowing.
    func font(_ style: TypeStyle) -> some View { modifier(ScaledFont(style: style)) }
}

private struct ScaledFont: ViewModifier {
    let style: TypeStyle
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        let style = style.scaled(by: scale)
        return content.font(style.font).tracking(style.tracking)
    }
}

/// The macOS system text scale. AiTerm draws with `.system(size:)` rather than a text style, so the
/// comment on each line is the style it is the size of, where it is one.
public enum Typography {
    /// A form's own title: 17 semibold, between `.title3` and `.title2`, so it heads the form
    /// rather than sitting level with the groups under it.
    public static let title = TypeStyle(size: 17, weight: .semibold)
    /// `.body`, semibold — a group's heading: a Settings card's title.
    public static let card = TypeStyle(size: 13, weight: .semibold)
    /// `.subheadline`, semibold — a sidebar section's heading.
    public static let section = TypeStyle(size: 11, weight: .semibold)
    /// `.body` — row titles, field values, buttons, menu rows.
    public static let body = TypeStyle(size: 13)
    /// `.body` at medium weight — more presence than plain body text, short of semibold: a project
    /// name, a settings row's own title, a selected segment's label.
    public static let bodyEmphasis = TypeStyle(size: 13, weight: .medium)
    /// A sidebar row's title while the row waits on you.
    public static let bodyWaiting = TypeStyle(size: 13, weight: .semibold)
    /// `.callout` — a field's label. Also the sidebar's own `+` add glyph.
    public static let label = TypeStyle(size: 12, weight: .medium)
    /// `.callout` — a form's subtitle, an error, a step's name.
    public static let caption = TypeStyle(size: 12)
    /// `.subheadline` — help text, banners, a completion's detail and source.
    public static let help = TypeStyle(size: 11)
    /// `.footnote`, semibold — a row's disclosure chevron, a step number, and a ticket row's small
    /// icon buttons (clear, toggle).
    public static let micro = TypeStyle(size: 10, weight: .semibold)
    /// `.footnote` at medium weight — the words on a chip: a `Badge`'s ticket key, `+n` and diff, a
    /// status count, or the Operator's status words. Words, so the system face; a count among them
    /// takes `.tabular`.
    public static let chip = TypeStyle(size: 10, weight: .medium)

    // The monospaced face is for code alone: what is typed into a terminal or read back from one.
    // Words, counts, times and keys are the system face, `.tabular` where digits change or line up.

    /// A branch name, a shell job's command, a tool call and its JSON, a check's failure output.
    public static let mono = TypeStyle(size: 11, design: .monospaced, tracking: -0.17)
    /// A branch in a picker or its field, a completion's name.
    public static let monoCode = TypeStyle(size: 12, design: .monospaced, tracking: -0.2)
    /// The first-prompt editor's own size, monospaced — has to match `PromptEditor`'s real
    /// `NSTextView` font exactly, or its placeholder sits where typed text will not.
    public static let promptMono = TypeStyle(size: 13, design: .monospaced, tracking: -0.22)
    /// The terminal-background swatch's `#17`: a colour's hex digits, code.
    public static let monoChip = TypeStyle(size: 10, weight: .medium, design: .monospaced)
}

/// The frame every pane is laid out in: a dark header with the title, the steps and the stack, cards on one column, what
/// follows from the step beside or under them, and the footer on the same edges. `PaneMeasures` works it out for a width.
public enum Pane {
    /// The narrowest the column gets, and the narrowest a pane is laid out: that column and a gutter either side. In a
    /// narrower frame the pane keeps this width and scrolls sideways.
    public static let leastColumn: CGFloat = 560
    public static let least: CGFloat = leastColumn + Space.margin * 2
    /// The most the column runs across; a wider window leaves the rest free at both sides.
    public static let column: CGFloat = 880
    /// From this window width on, what follows from the step stands beside its cards; in a narrower one it goes under.
    public static let columns: CGFloat = 961
    /// Room above every title, since a pane has no title bar.
    public static let gutter: CGFloat = Space.margin * 2
    /// The line a header's title stands on.
    public static let titleLine: CGFloat = 24
    /// The least the header is tall. It grows with a line that wraps.
    public static let header: CGFloat = 156
    /// The line of steps or tabs on the header's rule.
    public static let rail: CGFloat = 36
    /// What follows from the step: matches, next runs, what will happen.
    public static let beside: CGFloat = 276
    /// The most of its height it takes under a prompt.
    public static let followingHeight: CGFloat = 220
    /// The most room what was picked in a step takes after its name.
    public static let pick: CGFloat = 190
    /// The most a line of running text runs across: past it, it is hard to follow.
    public static let line: CGFloat = 640
    /// A form row's label column.
    public static let label: CGFloat = 168
    /// The least form column that has room for a label beside its control; in a narrower one it goes above.
    public static let labelsBeside: CGFloat = 640
    /// The least form column that has room for four agent tiles in a line; in a narrower one they stand two by two.
    public static let fourTiles: CGFloat = 800
    /// The stack's width in the header, where the header's rule cuts its lowest sheet. The small one ends above the line of
    /// steps, for many of them in a pane under `stackBeside`.
    public static let stack: CGFloat = 232
    public static let stackSmall: CGFloat = 132
    /// The least pane whose large stack stands clear of many steps.
    public static let stackBeside: CGFloat = 776
    /// How far down the header the stack's drawing starts.
    public static let stackTop: CGFloat = 14
    /// The stack's distance to a narrow window's edge, nearer than the column's.
    public static let stackInset: CGFloat = 14
    /// A signal trigger's description and query editors in New Signal: three lines each, short enough that the match preview
    /// stays in sight beneath it.
    public static let queryEditor: CGFloat = 52
    /// An SSH connection's name field in Edit Project: room for `dev`, `acc`, `prd` and a little more, as the
    /// heading's chip says it; the host takes the rest of the row.
    public static let connectionName: CGFloat = 96
    /// How that connection signs in, after its host: the host takes the room left.
    public static let connectionAuth: CGFloat = 128
}

/// How far a control fades while it can't be used: a segment `SegmentedControl`'s or a tab `TabBar`'s `isSelectable` rejects, Settings ›
/// Operator's Oracle fields while it is off.
public enum Opacity {
    public static let disabled: Double = 0.4
}

/// How things move: a toast's arrival, the Operator's status line, and the glow of a ring that waits on you.
public enum Motion {
    /// The ease-out for a toast arriving (`SidebarToast`).
    public static let settle = Animation.easeOut(duration: 0.2)
    /// A pane's stack turning to another step: a spring, so a move cut short carries on from where it is.
    public static let turn = Animation.spring(response: 0.5, dampingFraction: 0.86)
    /// What stands on those sheets assembling itself: slower than the sheets, so it is still finishing when they lie still.
    public static let assembleSpring = Spring(response: 0.92, dampingRatio: 0.76)
    public static let assemble = Animation.spring(assembleSpring)
    /// How fast the dots of the Operator's status line march during an exchange, in points a second: one dot and
    /// its gap (`Space.hairline` + `Space.tight`) each quarter second.
    public static let march: CGFloat = 24
    /// How long a task waking the Operator marches up its stretch of the status line, once, in seconds (O7).
    public static let pulse: Double = 1
    /// How long one glow of a ring that waits on you takes, in seconds: it swells and fades once in this time
    /// (`StatusMark`'s needs-input and done rings on a sidebar row). Every glow keeps this one beat, in step.
    public static let beckon: Double = 2
}
