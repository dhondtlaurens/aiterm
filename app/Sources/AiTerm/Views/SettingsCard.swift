import SwiftUI
import AiTermUI

/// A card's status line: a tone and one sentence. A test result replaces it in place, so the
/// answer lands beside the thing that was tested rather than in the footer.
struct SettingsStatus: Equatable {
    var tone: SettingsTone
    var text: String

    /// A status line is not a sentence, so it carries no full stop — including the one ending an
    /// error's own description ("Driver is not installed.", "Couldn’t connect to Jira. …") that
    /// arrives here as the line. An ellipsis stays.
    init(_ tone: SettingsTone, _ text: String) {
        self.tone = tone
        self.text = text.hasSuffix(".") && !text.hasSuffix("..") ? String(text.dropLast()) : text
    }
}

/// The card of everything Settings connects or tests — a coding harness on the Agents tab, Jira or
/// GitLab on Integrations — and Backpack Mode's result once it is safe. Its header is a
/// sidebar row's anatomy: a round mark, a title with optional chips beside it, a status line under
/// it, and the card's actions trailing, over a rule. Fields sit below it, a group's rows.
struct SettingsCard<Mark: View, Chips: View, Actions: View, Content: View>: View {
    let title: String
    let status: SettingsStatus
    let mark: Mark
    let chips: Chips
    let actions: Actions
    let content: Content

    /// The mark matches the actions beside it, so the header's two ends share one height.
    static var markSize: CGFloat { Size.control }

    init(title: String, status: SettingsStatus,
         @ViewBuilder mark: () -> Mark,
         @ViewBuilder chips: () -> Chips,
         @ViewBuilder actions: () -> Actions,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.status = status
        self.mark = mark()
        self.chips = chips()
        self.actions = actions()
        self.content = content()
    }

    var body: some View {
        FormCard(grouped: true) {
            header.padding(.bottom, Space.gap + Hairline.thickness).overlay(alignment: .bottom) { Hairline() }
            content
        }
    }

    private var header: some View {
        HStack(spacing: Space.inset) {
            mark.frame(width: Self.markSize, height: Self.markSize)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.snug) {
                    // Never cut: three chips and a long status line (Codex's Messaging) took its room.
                    Text(title).font(Typography.card).foregroundStyle(Palette.text).fixedSize()
                        .frame(minHeight: Size.slot).accessibilityAddTraits(.isHeader)
                    chips
                }
                HStack(spacing: Space.snug) {
                    ToneRing(tone: status.tone, size: Size.statusMarkSmall)
                    Text(status.text).font(Typography.help).foregroundStyle(status.tone.color)
                        .lineLimit(1).truncationMode(.tail)
                        .help(status.text)
                }
            }
            Spacer(minLength: Space.base)
            // Every action is the house secondary button, `Size.control` tall like the footer's Cancel and Save.
            HStack(spacing: Space.base) { actions }
                .buttonStyle(.push(.secondary))
        }
    }
}

extension SettingsCard where Chips == EmptyView, Actions == EmptyView {
    /// A card with nothing beside its title and no actions: a service's, or iTerm2's.
    init(title: String, status: SettingsStatus,
         @ViewBuilder mark: () -> Mark,
         @ViewBuilder content: () -> Content) {
        self.init(title: title, status: status, mark: mark, chips: { EmptyView() }, actions: { EmptyView() }, content: content)
    }
}

/// A Settings card's rows that are read or switched, not filled in: the badges' switches and the keyboard's keys. Under
/// the heading's rule, a `Hairline` between each two, each row at least `row` high.
struct SettingsLines<Lines: View>: View {
    let row: CGFloat
    @ViewBuilder let lines: () -> Lines
    /// What the last row leaves of the card's own padding under it: the row has room of its own.
    private var foot: CGFloat { row == Size.row ? Space.inset : Space.tight }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: lines()) { rows in
                ForEach(rows) { line in
                    line.frame(maxWidth: .infinity, minHeight: row, alignment: .leading)
                        .overlay(alignment: .top) { if line.id != rows.first?.id { Hairline() } }
                }
            }
        }
        .padding(.top, Space.snug - Space.gap).padding(.bottom, foot - Space.block)
    }
}

/// A Settings switch: a small trailing toggle whose title, hidden, is what VoiceOver reads. The
/// row beside it shows the same title in its own type.
struct SettingsSwitch: View {
    let title: String
    let isOn: Binding<Bool>

    var body: some View {
        Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
}

/// A service's round mark on a Settings card, drawn to `VendorMark`'s recipe — a filled disc with
/// the logo placed by `LogoFit` — so Jira, GitLab, GitHub and iTerm2 sit in the same family as the harness
/// marks.
struct IntegrationMark: View {
    enum Service { case jira, gitlab, github, iterm }

    let service: Service
    let size: CGFloat

    var body: some View {
        ZStack {
            switch service {
            case .jira:
                Circle().fill(Palette.jira.color)
                Icon(.brand(Palette.jira), size: size * LogoFit.jira.scale, tint: Palette.markPaper)
                    .offset(x: size * LogoFit.jira.dx, y: size * LogoFit.jira.dy)
            case .gitlab:
                // White, as the Codex disc is: the four-colour tanuki is drawn for a
                // light ground.
                Circle().fill(Palette.markPaper)
                Icon(.gitlabTanuki, size: size * LogoFit.standard.scale)
            case .github:
                // White, as GitLab's disc is, with the mark in black.
                Circle().fill(Palette.markPaper)
                Icon(.brand(Palette.github), size: size * LogoFit.standard.scale, tint: Palette.markInk)
            case .iterm:
                // The shell mark is iTerm2's own `$` and cursor on black.
                VendorMark(agent: .shell, size: size)
            }
        }
        .frame(width: size, height: size)
    }
}

/// What a card is for, where it has nothing to fill in or that is all it says: nearer the rule and the card's edge than a row.
struct SettingsCardLine: View {
    let text: String
    init(_ text: String) { self.text = text }
    /// The most it runs across, as a card's heading.
    private static let most: CGFloat = 640
    var body: some View { HelpText(text).frame(maxWidth: Self.most, alignment: .leading).padding(.vertical, -Space.snug) }
}

/// Numbered steps below a card's rule: a `Typography.help.tabular` number in
/// `Palette.muted` beside a `Typography.caption` step, `Space.base` apart. The iTerm2 card's mending
/// steps, the Mac card's missing permissions and Backpack Mode's phone steps.
struct NumberedSteps: View {
    let steps: [String]
    /// Steps already done, kept as help: the text in `Palette.muted` like the numbers.
    let receded: Bool

    init(_ steps: [String], receded: Bool = false) {
        self.steps = steps
        self.receded = receded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: Space.base) {
                    Text("\(index + 1)").font(Typography.help.tabular).foregroundStyle(Palette.muted)
                    Text(step).font(Typography.caption).foregroundStyle(receded ? Palette.muted : Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .frame(minHeight: Size.slot)
            }
        }
    }
}

/// A heading over a tab's run of cards — Integrations' Core and Services, Interface's keyboard shortcuts — as a list's
/// groups are headed (`ListSheetGroupHeading`), with a line under it where it needs one. `follows` other cards: it
/// stands clear of them.
struct SettingsSection<Content: View>: View {
    let title: String
    let line: String?
    let follows: Bool
    let content: Content

    init(_ title: String, line: String? = nil, follows: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title; self.line = line; self.follows = follows
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarHeading(title).accessibilityAddTraits(.isHeader)
                .frame(height: follows ? Size.menuRow : Size.slot).padding(.top, follows ? Space.gap : 0).padding(.bottom, follows ? 0 : Space.tight)
            if let line { HelpText(line).padding(.top, -Space.tight).padding(.bottom, Space.tight) }
            FormCards { content }
        }
    }
}
