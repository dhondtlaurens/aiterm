import SwiftUI
import AiTermUI
import AiTermCore

/// Whether a signals disc's card is open. It opens once the pointer has rested on the disc for `openDelay`, so a
/// pointer passing over the avatars leaves the rows alone; it stays while the pointer is on the disc or the card; and it
/// closes `closeDelay` after the pointer left both, time enough to cross the `Space.tight` between them.
@MainActor @Observable
final class SignalCardHover {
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

/// The chrome a floating sidebar card is drawn in, the signal card's: its padding, at `height`, in `menuChrome` on the menu's surface, so a ring drawn on it occludes in the card's own ground. Hidden from
/// VoiceOver: the row's value says what the card does.
struct FloatingCardChrome: ViewModifier {
    static let cornerRadius = Radius.control
    let height: CGFloat
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        content
            .padding(.vertical, scale(Space.base)).padding(.horizontal, scale(Space.gap))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: height, alignment: .top)
            .menuChrome(cornerRadius: scale(Self.cornerRadius))
            .surface(.menu)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A task row's signal card: the hover its avatar's disc opens and its native anchor, applied inside
    /// SelectableRow's padding. `card` is nil for a row with no disc; the sidebar presenter resolves the open card from
    /// the projection, and only standalone debug fixtures call `card`.
    func signalCard(_ card: (() -> SignalCard?)?, source: RowSelection,
                    activate: @escaping () -> Void, commands: [[RowCommand]]) -> some View {
        modifier(SignalCardOverlay(card: card, source: source, activate: activate, commands: commands))
    }

    /// The signals disc as the hover target that opens its card: a `square` centred on it.
    func opensSignalCard(square: CGFloat) -> some View { modifier(OpensSignalCard(square: square)) }
}

private struct SignalCardHoverKey: EnvironmentKey { static let defaultValue: SignalCardHover? = nil }

private extension EnvironmentValues {
    var signalCardHover: SignalCardHover? {
        get { self[SignalCardHoverKey.self] }
        set { self[SignalCardHoverKey.self] = newValue }
    }
}

/// The hover lives here rather than in the row: a row view holding a new object on every rebuild would never equal
/// itself, and every row would redraw for any change to the sidebar.
private struct SignalCardOverlay: ViewModifier {
    let card: (() -> SignalCard?)?
    let source: RowSelection
    let activate: () -> Void
    let commands: [[RowCommand]]
    @Environment(\.signalCardPresenter) private var presenter
    @Environment(\.interfaceScale) private var scale
    #if DEBUG
    @Environment(\.seededHover) private var seededHover
    #endif
    @State private var own = SignalCardHover()

    private var hover: SignalCardHover {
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
                    SignalCardAnchor(source: source, presenter: presenter, hover: hover,
                                         activate: activate, commands: commands)
                }
            }
            .overlay(alignment: .topLeading) {
                // ImageRenderer cannot host a native panel: standalone debug fixtures draw the card here, after the avatar, from the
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
    let hover: SignalCardHover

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
