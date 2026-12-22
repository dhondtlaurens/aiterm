import SwiftUI
import AiTermUI
import AiTermCore

extension DismissAction {
    /// Dismisses on the next main-actor turn rather than inside the event that asked — a click, ⎋,
    /// or ⌘↩ on the primary button; every sheet closes this way. Presented, as the app presents its
    /// sheets, either closes the sheet. Hosted in a plain window, as the tests host them, a dismiss
    /// inside the event closes that window under the event, and a window that releases itself on
    /// close takes the process down with it (`SheetDismissalTests`).
    @MainActor func afterThisEvent() { Task { self() } }
}

/// How tall a sheet is: a fixed height — a flow whose steps must not jump, a sheet whose content scrolls
/// — or as tall as its content up to a most, a sheet of a few fields that would otherwise stand in empty
/// space. Either way never taller than the screen allows (`Sheet.fittingHeight`).
enum SheetHeight: Equatable {
    case fixed(CGFloat)
    /// The content's own height, scrolling only past `upTo`. The sheet follows its content as it
    /// changes, so a fixed content keeps one height for as long as it is open.
    case fitting(upTo: CGFloat)
}

/// Shared modal chrome: a header over the scrolling content and the actions below it. The whole sheet,
/// footer included, is on the sheet's own ground (`Palette.surface`); a hairline under the header and one
/// over the footer set the content off.
///
/// The header is the title in `Typography.title`, cut in the middle, then the optional
/// `header` content `Space.tight` under it: a `SheetSubtitle`, the Archive's search field or
/// Settings' tabs. It is `Space.section` from the top and `Space.margin` from the sides,
/// and `Space.block` from its rule, except when its last line is a `TabBar` (`headerEndsInTabs`): then the
/// tabs stand on the rule and the selected one's underline covers it.
///
/// It frames a form in a window of its own too (`FormWindow`), which has its own `width` and, under its close button,
/// more room over the title (`titleTop`). The lists its fields open are drawn over all of it (`fieldListHost`).
struct SheetLayout<Header: View, Content: View, Footer: View>: View {
    let title: String
    let width: CGFloat
    let height: SheetHeight
    let titleTop: CGFloat
    /// The header ends in a `TabBar`, whose selected underline lies on the header's rule.
    let headerEndsInTabs: Bool
    #if DEBUG
    @Environment(\.snapshotRendering) private var isSnapshot
    #else
    private let isSnapshot = false
    #endif
    let header: Header
    let content: Content
    let footer: Footer

    init(title: String, width: CGFloat = Sheet.width, height: SheetHeight, titleTop: CGFloat = Space.section, headerEndsInTabs: Bool = false,
         @ViewBuilder header: () -> Header,
         @ViewBuilder content: () -> Content,
         @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.width = width
        self.height = height
        self.titleTop = titleTop
        self.headerEndsInTabs = headerEndsInTabs
        self.header = header()
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        SheetStack(width: width, height: resolvedHeight) {
            headerBlock
            Group {
                if isSnapshot {
                    // ImageRenderer cannot materialise a ScrollView’s contents: what lies past the edges is cut.
                    paddedContent
                        .frame(minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                        .clipped()
                } else {
                    ScrollView { paddedContent }.scrollBounceBehavior(.basedOnSize)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(spacing: 0) {
                Hairline()
                footer
                    .padding(.horizontal, Space.margin).padding(.vertical, Space.block)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.surface)
        }
        .fieldListHost()
        .background(Palette.surface)
    }

    /// The height `SheetStack` lays the sheet out at, the screen's limit applied here, on the main actor.
    private var resolvedHeight: SheetHeight {
        switch height {
        case .fixed(let preferred): .fixed(Sheet.fittingHeight(preferred))
        case .fitting(let most): .fitting(upTo: Sheet.fittingHeight(most))
        }
    }

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(title).font(Typography.title).foregroundStyle(Palette.text)
                .lineLimit(1).truncationMode(.middle).help(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            header
        }
        .padding(.horizontal, Space.margin).padding(.top, titleTop)
        .padding(.bottom, headerEndsInTabs ? 0 : Space.block)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Behind the header, so a tab's underline is drawn over it.
        .background(alignment: .bottom) { Hairline() }
    }

    private var paddedContent: some View {
        content.frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(Space.margin)
    }
}

/// A sheet's three parts top to bottom — header, content, footer — the header and footer at their own
/// heights and the content in what is left. Fixed, the sheet is that tall whatever it holds. Fitting, it is
/// the three parts' own heights added up, the content's measured as it would lie unscrolled, but never more
/// than the most: past that the content scrolls in the room left to it.
struct SheetStack: Layout {
    let width: CGFloat
    /// Already fitted to the screen.
    let height: SheetHeight

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: width, height: sheetHeight(subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let header = ownHeight(subviews[0]), footer = ownHeight(subviews[2])
        let content = max(0, bounds.height - header - footer)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: header))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + header),
                          proposal: ProposedViewSize(width: bounds.width, height: content))
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - footer),
                          proposal: ProposedViewSize(width: bounds.width, height: footer))
    }

    /// The sheet's height for these parts.
    func sheetHeight(_ subviews: Subviews) -> CGFloat {
        switch height {
        case .fixed(let fixed): return fixed
        case .fitting(let most):
            guard subviews.count == 3 else { return most }
            return min(most, subviews.reduce(0) { $0 + ownHeight($1) })
        }
    }

    /// A part's height at the sheet's width, as it would lie with no limit on it.
    private func ownHeight(_ subview: LayoutSubview) -> CGFloat {
        subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }
}

/// The line under a sheet's title, on a sheet with no steps and no tabs: one sentence saying what
/// the sheet does. Never a path — where a sheet opens is its `DestinationLine`, at the foot of its
/// content.
struct SheetSubtitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Typography.caption).foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A sheet's primary action: the house primary button (`PushButtonStyle`), answering ⌘↩ and only ⌘↩ — the keycaps it shows.
/// A plain ⏎ stays with the focused control: a newline in the prompt editor, a pick in a dropdown.
struct SheetPrimaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        // The style draws the label on the accent and declares it, so the keycaps and the mark ink for it.
        Button(action: action) {
            HStack(spacing: Space.base) {
                Text(title)
                Kbd("⌘", "↩")
            }
        }
        .keyboardShortcut(.return, modifiers: .command).buttonStyle(.push(.primary))
        .disabled(!enabled)
    }
}

/// The foot of every one-step sheet (a stepped form’s is `StepFooter`): Cancel, or whatever
/// `secondary` says, and the primary action at the trailing edge, with optional `status` text before
/// them. A nil `secondary` or `primary` is an action the sheet does not offer at that moment, absent
/// rather than disabled: the Backpack sheet has only Cancel while it connects, and only Done once it is safe.
///
/// ⎋ is a hidden button of its own (`sheetEscapeKey`), not Cancel's key: an open list closes first — a
/// button's key equivalent would beat the field's own ⎋, and in every other app that list is a window of its own,
/// so closing the whole sheet is not what the key means there — and *clicking* Cancel still cancels.
/// `closeList` closes one and says whether there was one to close — a picker's results, or the
/// prompt editor's completion popup, whose own ⎋ the hidden button hears first; a sheet with no
/// lists needs nothing, and ⎋ is Cancel. `cancel` guards itself when it must.
/// With no `secondary` there is nothing for ⎋ to do, and it does nothing.
///
/// Every button in it is the house push button: Cancel, and whatever `status` carries (a failure's
/// recovery or leading actions), secondary; the primary, primary.
///
/// A pattern, not a primitive: it encodes where *this app* puts a sheet's actions.
struct SheetFooter<Status: View>: View {
    let secondary: String?
    let primary: String?
    let canCancel: Bool
    let canSubmit: Bool
    let closeList: () -> Bool
    let cancel: () -> Void
    let submit: () -> Void
    let status: Status

    init(secondary: String? = "Cancel", primary: String?, canCancel: Bool = true, canSubmit: Bool = true,
         closeList: @escaping () -> Bool = { false }, cancel: @escaping () -> Void, submit: @escaping () -> Void,
         @ViewBuilder status: () -> Status = { EmptyView() }) {
        self.secondary = secondary; self.primary = primary; self.canCancel = canCancel; self.canSubmit = canSubmit
        self.closeList = closeList; self.cancel = cancel; self.submit = submit; self.status = status()
    }

    var body: some View {
        HStack(spacing: Space.base) {
            // At the leading edge, where a stepped form's Cancel is (`StepFooter`).
            if let secondary { Button(secondary, action: cancel).disabled(!canCancel) }
            status
            Spacer(minLength: Space.base)
            if let primary {
                SheetPrimaryButton(title: primary, enabled: canSubmit, action: submit)
            }
        }
        .buttonStyle(.push(.secondary))
        .sheetEscapeKey(active: secondary != nil, closeList: closeList, cancel: cancel)
    }
}

extension View {
    /// ⎋ for a sheet's footer, as a hidden button of its own rather than Cancel's key: `closeList` first,
    /// and `cancel` only when it found no list open. Inactive, ⎋ does nothing here.
    func sheetEscapeKey(active: Bool = true, closeList: @escaping () -> Bool, cancel: @escaping () -> Void) -> some View {
        overlay {
            if active { Button("Close") { if !closeList() { cancel() } }.keyboardShortcut(.cancelAction).hidden() }
        }
    }
}
