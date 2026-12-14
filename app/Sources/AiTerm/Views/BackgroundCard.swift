import SwiftUI
import AiTermUI
import AiTermCore

extension TaskRow {
    var backgroundCard: BackgroundCard { BackgroundCard(jobs: background, reason: waitReason) }
}

extension TerminalRow {
    var backgroundCard: BackgroundCard { BackgroundCard(jobs: background, reason: waitReason) }
}

/// The existing ordered work list, with native short descriptions when available. Raw commands
/// remain on each job for fallback/help; the visual and spoken descriptions use the same label.
/// Idle teammates (`BackgroundJob.idle`) are alive but run nothing: they follow the running work, each wearing a `zzz`
/// corner on its avatar, and the count in the card's heading leaves them out (proposal Background work with vendor
/// avatars, B2 without its heading, 26 Nov 2026).
struct BackgroundCard: Equatable {
    let jobs: [BackgroundJob]
    var reason: WaitReason? = nil
    var isEmpty: Bool { jobs.isEmpty && reason == nil }

    var running: [BackgroundJob] { jobs.filter { !$0.idle } }
    var idle: [BackgroundJob] { jobs.filter(\.idle) }

    var heading: String {
        switch running.count {
        case 0 where !idle.isEmpty: "Background work · none running"
        case 0, 1: "Background work"
        case let count: "Background work · \(count) jobs"
        }
    }

    /// The card's lines under its heading: the running jobs, then the idle ones.
    var lines: [BackgroundJob] { running + idle }

    /// The agents at work as the task row's avatar group, from two up (C1): idle teammates and tools do not count.
    var agents: AvatarGroup? {
        let marks = running.filter(\.kind.isAgent).map(Self.mark)
        return marks.count < 2 ? nil : SidebarModel.avatars(of: marks)
    }

    /// The card in words, the row's value for VoiceOver: every job, which the card may scroll or cut short.
    var spoken: String {
        let what = running.map(\.label).joined(separator: ", ")
        let waiting = idle.map(\.label).joined(separator: ", ")
        var parts: [String] = []
        if !what.isEmpty { parts.append("Background work: " + what) }
        if !waiting.isEmpty { parts.append("Idle, can be messaged: " + waiting) }
        return parts.isEmpty ? TaskStatus.background.label : parts.joined(separator: ". ")
    }

    /// Preserve the turn/input status and the row's other detail, without repeating jobs its
    /// Operator tooltip already names. The visual card stays accessibility-hidden.
    func accessibilityValue(status: TaskStatus, detail: String? = nil) -> String {
        var parts = [status.label]
        if let detail, !detail.isEmpty, detail != status.label { parts.append(detail) }
        if let reason { parts.append(reason.text) }
        let remaining = jobs.filter { !(detail?.contains($0.text) ?? false) && !(detail?.contains($0.label) ?? false) }
        if !remaining.isEmpty { parts.append(BackgroundCard(jobs: remaining).spoken) }
        return parts.joined(separator: ". ")
    }

    /// One line as the card draws it (proposal “The two floating cards”, C, 26 Nov 2026).
    struct Line: Equatable {
        /// The kind in words ahead of a raw command: "Shell". Nil for a description.
        var kind: String?
        /// The description, its first letter raised, or the command exactly as it ran.
        var text: String
        /// The text is a command, drawn in a quiet mono chip.
        var isCommand: Bool
        /// The line's whole text: a described shell's command, else the words.
        var help: String
    }

    /// A job's line: a raw command says "Shell" and its command; anything else says its description, its first letter
    /// raised, as every line of a card starts with a capital.
    static func line(_ job: BackgroundJob) -> Line {
        if job.isCommand { return Line(kind: "Shell", text: job.text, isCommand: true, help: job.text) }
        let text = sentence(job.label)
        return Line(kind: nil, text: text, isCommand: false, help: job.kind == .shell ? job.text : text)
    }

    /// `text` with its first letter raised; the rest as it was written.
    static func sentence(_ text: String) -> String {
        guard let first = text.first, first.isLowercase else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// Whose mark leads a line (A): agent work (a subagent, a teammate, a workflow, a cloud session, a dream) wears the
    /// vendor of the tab it runs in, Claude unless the tab names another; everything else (a shell, a monitor, an MCP
    /// task, a test run) the terminal's.
    static func mark(_ job: BackgroundJob) -> SessionAgent {
        job.kind.isAgent ? job.agent ?? AgentKind.defaultAgent.session : .shell
    }
}

/// Whether a background mark's card is open. It opens once the pointer has rested on the mark for `openDelay`, so a
/// pointer passing over the trailing column leaves the rows alone; it stays while the pointer is on the mark or the
/// card, so the card can be scrolled; and it closes `closeDelay` after the pointer left both, time enough to cross
/// the `Space.tight` between them.
@MainActor @Observable
final class BackgroundCardHover {
    static let openDelay: Duration = .milliseconds(300)
    static let closeDelay: Duration = .milliseconds(150)

    private(set) var isOpen = false
    @ObservationIgnored private var onMark = false
    @ObservationIgnored private var onCard = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    init(isOpen: Bool = false, sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.isOpen = isOpen; self.sleep = sleep
    }

    func mark(_ hovering: Bool) { onMark = hovering; settle() }
    func card(_ hovering: Bool) { onCard = hovering; settle() }
    func close() {
        pending?.cancel(); pending = nil
        onMark = false; onCard = false; isOpen = false
    }

    private func settle() {
        pending?.cancel()
        let wanted = onMark || onCard
        guard wanted != isOpen else { return }
        pending = Task { [sleep] in
            await sleep(wanted ? Self.openDelay : Self.closeDelay)
            guard !Task.isCancelled, (onMark || onCard) == wanted else { return }
            isOpen = wanted
        }
    }
}

/// The waiting reason stays above up to five visible jobs. If both headings, the reason and
/// one job cannot fit, everything below “Needs input” scrolls together.
struct BackgroundCardView: View {
    let card: BackgroundCard
    var availableHeight: CGFloat = .infinity
    @Environment(\.interfaceScale) private var scale
    #if DEBUG
    @Environment(\.motionStill) private var motionStill
    #endif

    private var snapshotDrawing: Bool {
        #if DEBUG
        motionStill == .snapshot
        #else
        false
        #endif
    }

    /// A local item-count policy, not a new shared measurement token.
    static let maximumVisibleJobs = 5
    static let cornerRadius = Radius.control

    /// Every line's mark, agent or tool alike, at the size a vendor mark takes outside an avatar group (A).
    private static let markSize = Size.vendorMark

    /// One heading plus the lines beneath it. A mixed card also has a reason and a second heading.
    static func height(rows: Int, scale: InterfaceScale) -> CGFloat {
        2 * scale(Space.base) + scale(Size.chip) + CGFloat(rows) * (scale(Size.chip) + scale(Space.tight))
    }

    static func visibleRows(_ card: BackgroundCard, availableHeight: CGFloat, scale: InterfaceScale) -> Int {
        let jobs = min(maximumVisibleJobs, card.jobs.count)
        let desired = jobs + (card.reason == nil ? 0 : jobs == 0 ? 1 : 2)
        let room = availableHeight - height(rows: 0, scale: scale)
        return Int(min(CGFloat(desired), max(0, floor(room / (scale(Size.chip) + scale(Space.tight))))))
    }

    var body: some View {
        let rows = Self.visibleRows(card, availableHeight: availableHeight, scale: scale)
        VStack(alignment: .leading, spacing: scale(Space.tight)) {
            if let reason = card.reason {
                HelpText(TaskStatus.needsInput.label, fixedVerticalSize: false)
                    .lineLimit(1).frame(height: scale(Size.chip))
                if !card.jobs.isEmpty && rows < 3 {
                    // Too short to hold both sections and a job. Keep only the first heading fixed.
                    scrollable(rows: rows, scroll: true) {
                        VStack(alignment: .leading, spacing: scale(Space.tight)) {
                            reasonLine(reason)
                            jobsHeading
                            lines
                        }
                    }
                } else {
                    reasonLine(reason)
                    if !card.jobs.isEmpty { jobs(rows: rows - 2) }
                }
            } else { jobs(rows: rows) }
        }
        .modifier(FloatingCardChrome(height: Self.height(rows: rows, scale: scale)))
    }

    private func reasonLine(_ reason: WaitReason) -> some View {
        HStack(spacing: scale(Space.inset)) {
            VendorMark(agent: reason.agent, size: scale(Self.markSize))
            Text(verbatim: reason.text).font(Typography.help).foregroundStyle(Palette.text)
                .lineLimit(1).truncationMode(.tail)
        }
        .frame(height: scale(Size.chip))
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(Text(verbatim: reason.text))
    }

    private var jobsHeading: some View {
        HStack(spacing: scale(Space.tight)) {
            HelpText(card.heading, fixedVerticalSize: false).lineLimit(1)
            Spacer(minLength: 0)
            if let agents = card.agents { AvatarGroupView(group: agents, markSize: Size.vendorMark) }
        }
        .frame(height: scale(Size.chip))
    }

    @ViewBuilder private func jobs(rows: Int) -> some View {
        jobsHeading
        if rows > 0 { scrollable(rows: rows, scroll: card.jobs.count > rows) { lines } }
    }

    private func scrollable<Content: View>(rows: Int, scroll: Bool, @ViewBuilder content: () -> Content) -> some View {
        Group {
            // ImageRenderer cannot materialise a native scroll view. Hosted tests cover scrolling.
            if scroll && !snapshotDrawing { ScrollView(.vertical) { content() } }
            else { content() }
        }
        .frame(height: CGFloat(rows) * scale(Size.chip) + CGFloat(rows - 1) * scale(Space.tight),
               alignment: .topLeading)
        .clipped()
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: scale(Space.tight)) {
            ForEach(Array(card.lines.enumerated()), id: \.offset) { _, job in
                let line = BackgroundCard.line(job)
                // The mark `Space.inset` from its words, as the footer's lines with the same marks.
                HStack(alignment: .center, spacing: scale(Space.inset)) {
                    VendorMark(agent: BackgroundCard.mark(job), size: scale(Self.markSize))
                        .overlay(alignment: .bottomTrailing) {
                            if job.idle { IdleCorner().offset(x: scale(Space.hairline), y: scale(Space.hairline)) }
                        }
                    HStack(spacing: scale(Space.tight)) {
                        if let kind = line.kind { Text(kind).font(Typography.help).fixedSize() }
                        if line.isCommand { CommandChip(text: line.text) }
                        else { Text(line.text).font(Typography.help).lineLimit(1).truncationMode(.tail) }
                    }
                    .foregroundStyle(job.idle ? Palette.muted : Palette.text)
                    .help(line.help)
                }
                .frame(height: scale(Size.chip))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A raw command in a background-work line: `Typography.monoChip` in the secondary ink on the badge wash, `Size.chip`
/// tall, `Space.tight` inside, `Radius.chip`; it shrinks to the card and cuts its command at the end, never recasing it.
private struct CommandChip: View {
    let text: String
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    var body: some View {
        Text(text).font(Typography.monoChip).foregroundStyle(surface.secondaryInk)
            .lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, scale(Space.tight))
            .frame(height: scale(Size.chip))
            .background(RoundedRectangle(cornerRadius: scale(Radius.chip)).fill(Palette.badge))
    }
}

/// An idle teammate's corner (B2): a `Size.cornerBadge` disc in `Palette.controlActive` with `zzz` in `Palette.text`,
/// over the avatar's corner and overhanging it by `Space.hairline`, ringed in the card's ground so it reads apart from
/// the avatar, as `Badge(corner:)`'s check is.
private struct IdleCorner: View {
    @Environment(\.interfaceScale) private var scale
    @Environment(\.surface) private var surface

    /// The glyph inside the disc, in proportion to it, as `SettledMark` draws its check.
    private static let glyphShare: CGFloat = 0.6
    /// The ring that cuts the disc from the avatar beneath, stroked under its fill so a one-point hairline shows outside
    /// it. Unscaled, as every border is.
    private static let ring: CGFloat = 2

    var body: some View {
        let size = scale(Size.cornerBadge)
        Icon(.symbol("zzz"), size: size * Self.glyphShare, tint: Palette.text)
            .frame(width: size, height: size)
            .background(Circle().fill(Palette.controlActive))
            .background { Circle().stroke(surface.occludingBackground, lineWidth: Self.ring) }
    }
}

/// The chrome a floating sidebar card is drawn in, the background-work card's and the signal card's: its padding, at
/// `height`, in `menuChrome` on the menu's surface, so a ring drawn on it occludes in the card's own ground. Hidden from
/// VoiceOver: the row's value says what the card does.
struct FloatingCardChrome: ViewModifier {
    let height: CGFloat
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        content
            .padding(.vertical, scale(Space.base)).padding(.horizontal, scale(Space.gap))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: height)
            .menuChrome(cornerRadius: scale(BackgroundCardView.cornerRadius))
            .surface(.menu)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A source row's hover and native anchor, applied inside SelectableRow's padding. The sidebar
    /// presenter floats the card; standalone debug fixtures draw its content directly.
    func backgroundCard(_ card: BackgroundCard, source: RowSelection,
                        activate: @escaping () -> Void, commands: [[RowCommand]]) -> some View {
        modifier(BackgroundCardOverlay(card: card, source: source, activate: activate, commands: commands))
    }

    /// A row's trailing mark as the hover target that opens its card: the whole `Size.slot` square, or with no `slot`
    /// the view as it is laid out.
    func opensBackgroundCard(slot: CGFloat?) -> some View { modifier(OpensBackgroundCard(slot: slot)) }

    /// A task row's signal card: the hover its avatar's disc opens, on the same delays as the background card's, and
    /// its native anchor, applied inside SelectableRow's padding. `card` is nil for a row with no disc; the sidebar
    /// presenter resolves the open card from the projection, and only standalone debug fixtures call `card`.
    func signalCard(_ card: (() -> SignalCard?)?, source: RowSelection,
                    activate: @escaping () -> Void, commands: [[RowCommand]]) -> some View {
        modifier(SignalCardOverlay(card: card, source: source, activate: activate, commands: commands))
    }

    /// The signals disc as the hover target that opens its card: a `square` centred on it.
    func opensSignalCard(square: CGFloat) -> some View { modifier(OpensSignalCard(square: square)) }
}

private struct BackgroundCardHoverKey: EnvironmentKey { static let defaultValue: BackgroundCardHover? = nil }
private struct SignalCardHoverKey: EnvironmentKey { static let defaultValue: BackgroundCardHover? = nil }

private extension EnvironmentValues {
    var backgroundCardHover: BackgroundCardHover? {
        get { self[BackgroundCardHoverKey.self] }
        set { self[BackgroundCardHoverKey.self] = newValue }
    }
    /// The disc's card's hover, a second `BackgroundCardHover` beside the trailing mark's: the two open and close apart.
    var signalCardHover: BackgroundCardHover? {
        get { self[SignalCardHoverKey.self] }
        set { self[SignalCardHoverKey.self] = newValue }
    }
}

/// The hover lives here rather than in the row: a row view holding a new object on every rebuild would never equal
/// itself, and every row would redraw for any change to the sidebar.
private struct BackgroundCardOverlay: ViewModifier {
    let card: BackgroundCard
    let source: RowSelection
    let activate: () -> Void
    let commands: [[RowCommand]]
    @Environment(\.backgroundCardPresenter) private var presenter
    @Environment(\.interfaceScale) private var scale
    #if DEBUG
    @Environment(\.seededHover) private var seededHover
    #endif
    @State private var own = BackgroundCardHover()

    private var hover: BackgroundCardHover {
        #if DEBUG
        if let hover = seededHover?.backgroundCard { return hover }
        #endif
        return own
    }

    func body(content: Content) -> some View {
        content
            .environment(\.backgroundCardHover, card.isEmpty ? nil : hover)
            .background {
                if let presenter, !card.isEmpty {
                    BackgroundCardAnchor(source: source, presenter: presenter, hover: hover,
                                         activate: activate, commands: commands)
                }
            }
            .overlay(alignment: .topTrailing) {
                // ImageRenderer cannot host a native panel: standalone debug fixtures draw the
                // same content directly. Real sidebar presentation is exclusively the presenter.
                #if DEBUG
                if presenter == nil, hover.isOpen, !card.isEmpty {
                    BackgroundCardView(card: card)
                        .onHover { hover.card($0) }
                        .onDisappear { hover.card(false) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(EdgeInsets(top: -scale(Space.base), leading: -scale(Space.base), bottom: -scale(Space.base),
                                            trailing: SidebarRowLayout.trailingSlot(scale) + scale(Space.tight)))
                }
                #endif
            }
    }
}

private struct OpensBackgroundCard: ViewModifier {
    let slot: CGFloat?
    @Environment(\.backgroundCardHover) private var hover

    func body(content: Content) -> some View {
        content.frame(width: slot, height: slot).contentShape(Rectangle()).onHover { hover?.mark($0) }
    }
}

/// The signal card's hover and anchor, as `BackgroundCardOverlay` holds the background card's.
private struct SignalCardOverlay: ViewModifier {
    let card: (() -> SignalCard?)?
    let source: RowSelection
    let activate: () -> Void
    let commands: [[RowCommand]]
    @Environment(\.backgroundCardPresenter) private var presenter
    @Environment(\.interfaceScale) private var scale
    #if DEBUG
    @Environment(\.seededHover) private var seededHover
    #endif
    @State private var own = BackgroundCardHover()

    private var hover: BackgroundCardHover {
        #if DEBUG
        if let hover = seededHover?.signalCard { return hover }
        #endif
        return own
    }

    func body(content: Content) -> some View {
        content
            .environment(\.signalCardHover, card == nil ? nil : hover)
            .background {
                if let presenter, card != nil {
                    BackgroundCardAnchor(source: source, presenter: presenter, hover: hover,
                                         activate: activate, commands: commands, kind: .signal)
                }
            }
            .overlay(alignment: .topLeading) {
                // As the background card's: standalone debug fixtures draw the card here, after the avatar, from the
                // row's top to the pill's trailing edge.
                #if DEBUG
                if presenter == nil, hover.isOpen, let card {
                    SignalCardFallback(card: card, hover: hover)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(EdgeInsets(top: -scale(Space.base),
                                            leading: AvatarGroupView.columnWidth(scale) + scale(Space.tight),
                                            bottom: -scale(Space.base), trailing: -SidebarRowLayout.trailingInset(scale)))
                }
                #endif
            }
    }
}

#if DEBUG
/// Reads the card only while it is open, so a row with a closed card observes nothing of it.
private struct SignalCardFallback: View {
    let card: () -> SignalCard?
    let hover: BackgroundCardHover

    var body: some View {
        if let card = card() {
            SignalCardView(card: card)
                .onHover { hover.card($0) }
                .onDisappear { hover.card(false) }
        }
    }
}
#endif

private struct OpensSignalCard: ViewModifier {
    let square: CGFloat
    @Environment(\.signalCardHover) private var hover

    func body(content: Content) -> some View {
        content.frame(width: square, height: square).contentShape(Rectangle()).onHover { hover?.mark($0) }
    }
}
