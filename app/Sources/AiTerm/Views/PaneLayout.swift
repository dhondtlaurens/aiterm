import SwiftUI
import AiTermUI

/// How a pane is laid out at its window's width: one column of at most `Pane.column`, on which the header, the cards and
/// the footer all stand.
struct PaneMeasures: Equatable {
    let width: CGFloat

    init(_ width: CGFloat) { self.width = width }

    /// Under `Pane.columns` what follows from the step stands under it, and the header says no more than the steps' names.
    var isNarrow: Bool { width < Pane.columns }
    /// The column's distance to either side of the window.
    var edge: CGFloat { max(Space.margin, (width - Pane.column) / 2) }

    /// Many steps reach under the stack in a narrow pane, where it is small enough to end above them.
    func stepsReachUnderStack(isLong: Bool) -> Bool { isLong && width < Pane.stackBeside }
    func stack(isLong: Bool) -> CGFloat { stepsReachUnderStack(isLong: isLong) ? Pane.stackSmall : Pane.stack }

    /// The width of the cards' column, beside what follows when that stands there.
    func main(hasFollowing: Bool) -> CGFloat {
        max(width - 2 * edge - (hasFollowing && !isNarrow ? Pane.beside + Space.block : 0), 0)
    }
}

/// The frame of every pane with steps: a header with the title, the steps and the stack, the current step's cards, what
/// follows from it beside or under them, and the footer. It is always exactly its window's height; only the step scrolls,
/// and what follows on its own while it stands beside. Under `Pane.least` it keeps that width and scrolls sideways.
///
/// Keys and moves are `StepNavigation`'s.
struct SteppedPane<Content: View, Following: View, Notices: View>: View {
    let title: String
    /// The project it is for, said after the title.
    let place: String?
    /// The line under the title, on what the form is for. A form of many steps says there what was picked in them.
    let summary: Text?
    /// One alone is a form without steps: neither it nor its name is said.
    let steps: [Step]
    @Binding var step: Int
    let createLabel: String
    let creating: () -> Bool
    let fix: FooterFix?
    let create: () async -> Bool
    let content: Content
    let following: Following
    let notices: Notices
    @Environment(\.formClose) private var formClose

    init(title: String, place: String? = nil, summary: Text? = nil, steps: [Step], step: Binding<Int>, createLabel: String,
         creating: @autoclosure @escaping () -> Bool, fix: FooterFix? = nil, create: @escaping () async -> Bool,
         @ViewBuilder content: () -> Content, @ViewBuilder following: () -> Following, @ViewBuilder notices: () -> Notices) {
        self.title = title; self.place = place; self.summary = summary; self.steps = steps; self._step = step
        self.createLabel = createLabel; self.creating = creating; self.fix = fix; self.create = create
        self.content = content(); self.following = following(); self.notices = notices()
    }

    var body: some View {
        let moves = StepNavigation(steps: steps, step: $step, creating: creating, create: create, formClose: formClose)
        PaneRoom { size in frame(moves, size: size) }
    }

    private func frame(_ moves: StepNavigation, size: CGSize) -> some View {
        let measures = PaneMeasures(size.width), current = moves.current
        let main = measures.main(hasFollowing: current.hasFollowing)
        // Under the fields it scrolls with them, unless the step's one field takes the height.
        let flows = current.hasFollowing && measures.isNarrow && !current.fills
        return PaneFrame(measures: measures) {
            PaneHeader(title: title, place: place, summary: summary ?? PaneSteps.summary(steps, at: step).map { Text($0) },
                       isLong: steps.count > PaneSteps.named, marks: steps.map(\.mark), top: step, measures: measures) {
                if steps.count > 1 { PaneSteps(steps: steps, step: step, isNarrow: measures.isNarrow, onSelect: moves.navigate) }
            }
            .layoutValue(key: PanePartKey.self, value: .header)
            PaneStep(measures: measures, beside: current.hasFollowing && !measures.isNarrow, fills: current.fills, onGround: moves.closeLists) {
                // What is being created is what was approved: no step takes a change until the answer, so none is lost
                // when the form closes on it, a draft left and come back to meanwhile included.
                // Its open list goes too: it is drawn over the step, out of reach of `disabled`, and a lookup still on its
                // way can open one.
                content.disabled(creating()).transformPreference(FieldListKey.self) { if creating() { $0 = [] } }
            } under: {
                if flows { PaneFollowing { following } }
            }
            .environment(\.formLabels, FormLabels(columnWidth: main))
            .environment(\.formColumnWidth, main)
            .layoutValue(key: PanePartKey.self, value: .step)
            if current.hasFollowing, !flows {
                PaneScroll(axis: .vertical) { PaneFollowing { following } }.layoutValue(key: PanePartKey.self, value: .following)
            }
            VStack(spacing: 0) {
                Hairline()
                StepFooter(step: step, count: steps.count, createLabel: createLabel, creating: creating(),
                           canAdvance: current.canAdvance && !creating(), whyNot: current.whyNot,
                           fix: fix, canFix: moves.canFix, runFix: moves.run, closeList: current.closeList,
                           cancel: moves.cancel, escape: moves.escape, back: moves.back, advance: moves.advance) { notices }
                    .padding(.horizontal, measures.edge)
            }
            .layoutValue(key: PanePartKey.self, value: .footer)
        }
        .background { PaneGround(onClick: moves.closeLists) }
        .fieldListHost()
    }
}

/// The frame of a pane that lists: the same header, with a line on what it holds, the list with its own scroll, and the
/// footer.
struct ListPane<Content: View, Footer: View>: View {
    let title: String
    /// What the list holds, in a few words; nil leaves the line out.
    var status: String? = nil
    let mark: StackMark
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        PaneRoom { size in
            let measures = PaneMeasures(size.width)
            PaneFrame(measures: measures) {
                PaneHeader(title: title, summary: status.map { Text($0) }, marks: [mark], measures: measures) {}
                    .layoutValue(key: PanePartKey.self, value: .header)
                content()
                    .padding(.horizontal, measures.edge).padding(.top, Space.margin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .layoutValue(key: PanePartKey.self, value: .step)
                VStack(spacing: 0) {
                    Hairline()
                    footer().padding(.horizontal, measures.edge).padding(.vertical, Space.block)
                }
                .layoutValue(key: PanePartKey.self, value: .footer)
            }
        }
    }
}

/// The frame of a pane that is one form without steps: the header with a line on what it is for, its cards in their
/// scroll, what follows from them beside or under them, and the footer.
struct FormPane<Content: View, Following: View, Footer: View>: View {
    let title: String
    /// What it is about, said after the title.
    var place: String? = nil
    var summary: String? = nil
    let mark: StackMark
    var hasFollowing = true
    @ViewBuilder let content: () -> Content
    @ViewBuilder let following: () -> Following
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        CardPane(title: title, place: place, summary: summary, marks: [mark], top: 1, part: 0, onGround: {}, hasFollowing: hasFollowing,
                 rail: {}, content: content, following: following, footer: footer)
    }
}

extension FormPane where Following == EmptyView {
    init(title: String, summary: String? = nil, mark: StackMark, @ViewBuilder content: @escaping () -> Content, @ViewBuilder footer: @escaping () -> Footer) {
        self.init(title: title, summary: summary, mark: mark, hasFollowing: false, content: content, following: {}, footer: footer)
    }
}

/// The frame of a pane of several parts that are one form, a tab each: the tabs on the header's rule with a sheet of the
/// stack for each, the part's cards in their scroll, which every part opens at its top, and the footer.
struct TabbedPane<Tab: Hashable, Content: View, Footer: View>: View {
    let title: String
    let tabs: [Tab]
    let name: (Tab) -> String
    let mark: (Tab) -> StackMark
    @Binding var selection: Tab
    /// A click on the pane's ground, which closes an open list.
    let onGround: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        CardPane(title: title, marks: tabs.map(mark), top: (tabs.firstIndex(of: selection) ?? 0) + 1, part: selection, onGround: onGround, rail: {
            TabBar(values: tabs, selection: $selection) { Text(name($0)) }
        }, content: content, following: {}, footer: footer)
    }
}

/// What `FormPane` and `TabbedPane` share.
private struct CardPane<Part: Hashable, Rail: View, Content: View, Following: View, Footer: View>: View {
    let title: String
    var place: String? = nil
    var summary: String? = nil
    let marks: [StackMark]
    let top: Int
    /// The part shown: another one's scroll starts at its top.
    let part: Part
    let onGround: () -> Void
    var hasFollowing = false
    @ViewBuilder let rail: () -> Rail
    @ViewBuilder let content: () -> Content
    @ViewBuilder let following: () -> Following
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        PaneRoom { size in
            let measures = PaneMeasures(size.width), main = measures.main(hasFollowing: hasFollowing)
            PaneFrame(measures: measures) {
                PaneHeader(title: title, place: place, summary: summary.map { Text($0) }, marks: marks, top: top, measures: measures, rail: rail)
                    .layoutValue(key: PanePartKey.self, value: .header)
                PaneStep(measures: measures, beside: hasFollowing && !measures.isNarrow, fills: false, onGround: onGround, content: content) {
                    if hasFollowing, measures.isNarrow { PaneFollowing(content: following) }
                }
                    .id(part)
                    .environment(\.formLabels, FormLabels(columnWidth: main))
                    .environment(\.formColumnWidth, main)
                    .environment(\.helpStyle, Typography.caption)
                    .layoutValue(key: PanePartKey.self, value: .step)
                if hasFollowing, !measures.isNarrow {
                    PaneScroll(axis: .vertical) { PaneFollowing(content: following) }.layoutValue(key: PanePartKey.self, value: .following)
                }
                VStack(spacing: 0) {
                    Hairline()
                    footer().padding(.horizontal, measures.edge).padding(.vertical, Space.block)
                }
                .layoutValue(key: PanePartKey.self, value: .footer)
            }
            .background { PaneGround(onClick: onGround) }
            .fieldListHost()
        }
    }
}

/// The pane window's own size, never narrower than `Pane.least`: under it the pane keeps that width and scrolls
/// sideways.
private struct PaneRoom<Content: View>: View {
    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        GeometryReader { room in
            let size = CGSize(width: max(room.size.width, Pane.least), height: room.size.height)
            PaneScroll(axis: .horizontal) { content(size).frame(width: size.width, height: size.height) }
        }
        .background(Palette.surface)
    }
}

private struct FormColumnWidthKey: EnvironmentKey { static let defaultValue: CGFloat = Pane.leastColumn }

extension EnvironmentValues {
    /// The width of the form column a control stands in, for what is laid out by it: the agent tiles.
    var formColumnWidth: CGFloat {
        get { self[FormColumnWidthKey.self] }
        set { self[FormColumnWidthKey.self] = newValue }
    }
}

/// The frame's parts.
enum PanePart { case header, step, following, footer }
struct PanePartKey: LayoutValueKey { static let defaultValue = PanePart.step }

/// Places the parts for the window's width. One layout for every width, so a form keeps what is typed in it, and the
/// keyboard, as its window is resized.
struct PaneFrame: Layout {
    let measures: PaneMeasures

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        func part(_ part: PanePart) -> LayoutSubview? { subviews.first { $0[PanePartKey.self] == part } }
        func height(_ part: LayoutSubview?, _ width: CGFloat) -> CGFloat {
            part?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        }
        func place(_ part: LayoutSubview?, _ frame: CGRect) {
            part?.place(at: frame.origin, proposal: ProposedViewSize(width: max(frame.width, 0), height: max(frame.height, 0)))
        }
        let header = part(.header), step = part(.step), following = part(.following), footer = part(.footer)
        let top = height(header, bounds.width), foot = height(footer, bounds.width)
        let room = max(bounds.height - top - foot, 0)
        var stepFrame = CGRect(x: bounds.minX, y: bounds.minY + top, width: bounds.width, height: room)
        var panel = CGRect.zero
        if following != nil {
            if measures.isNarrow {
                // Under the prompt, which keeps at least half of what the header and the footer leave.
                let width = bounds.width - 2 * measures.edge
                let tall = min(height(following, width), Pane.followingHeight, max((room - Space.block) / 2, 0))
                panel = CGRect(x: bounds.minX + measures.edge, y: stepFrame.maxY - Space.block - tall, width: width, height: tall)
                stepFrame.size.height = panel.minY - stepFrame.minY
            } else {
                panel = CGRect(x: bounds.maxX - measures.edge - Pane.beside, y: stepFrame.minY + Space.margin, width: Pane.beside,
                               height: max(room - 2 * Space.margin, 0))
                stepFrame.size.width = panel.minX - bounds.minX
            }
        }
        place(header, CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: top))
        place(step, stepFrame)
        place(following, panel)
        place(footer, CGRect(x: bounds.minX, y: bounds.maxY - foot, width: bounds.width, height: foot))
    }
}

/// A scroll along one axis; laid out whole and cut in an `ImageRenderer`, which cannot draw a scroll view's contents.
struct PaneScroll<Content: View>: View {
    let axis: Axis
    @ViewBuilder let content: () -> Content
    #if DEBUG
    @Environment(\.snapshotRendering) private var isSnapshot
    #else
    private let isSnapshot = false
    #endif

    var body: some View {
        if isSnapshot {
            content().frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading).clipped()
        } else if axis == .horizontal {
            ScrollView(.horizontal, content: content).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        } else {
            ScrollViewReader { reader in
                ScrollView { content().background(OverlayScroller(enclosing: true)).environment(\.formScroll, reader) }.scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}

/// A form's bare ground, where a click closes the step's open list.
private struct PaneGround: View {
    let onClick: () -> Void
    var body: some View { Color.clear.contentShape(Rectangle()).onTapGesture(perform: onClick) }
}

/// The step's cards, and under them what flows with them. A step whose one field fills it (the prompt) is at least the
/// room's height.
private struct PaneStep<Content: View, Under: View>: View {
    let measures: PaneMeasures
    /// What follows stands beside: the scroll ends at it, its scroller in the gap between.
    let beside: Bool
    let fills: Bool
    /// The scroll keeps its clicks from the pane's ground, so it has a ground of its own.
    let onGround: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let under: () -> Under

    var body: some View {
        GeometryReader { room in
            PaneScroll(axis: .vertical) {
                VStack(alignment: .leading, spacing: Space.block) {
                    AtLeastHeight(height: fills ? room.size.height - Space.margin - bottom : 0) { content() }
                    under()
                }
                .padding(.leading, measures.edge).padding(.trailing, beside ? Space.block : measures.edge)
                .padding(.top, Space.margin).padding(.bottom, bottom)
                .frame(minHeight: room.size.height, alignment: .top)
                .background { PaneGround(onClick: onGround) }
            }
        }
    }

    /// A prompt over what follows ends as far above it as cards stand apart.
    private var bottom: CGFloat { fills && measures.isNarrow ? Space.block : Space.margin }
}

/// Its content at its own height, or stretched to `height` when that is more: a field that takes what is left does so.
private struct AtLeastHeight: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let own = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: proposal.width ?? own.map(\.width).max() ?? 0, height: max(own.reduce(0) { $0 + $1.height }, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// What follows from the step, a card of its own: matches, next runs, what will happen.
private struct PaneFollowing<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.snug) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.block + Hairline.thickness)
            .raisedCard(clickThrough: true)
            .environment(\.helpStyle, Typography.caption)
    }
}

/// The dark header of every pane: its title, a line on what it is for, what stands on the rule under it (`rail`: its
/// steps or its tabs), and the stack at the right.
private struct PaneHeader<Rail: View>: View {
    let title: String
    var place: String? = nil
    var summary: Text? = nil
    /// With so many steps that what was picked in them has a line of its own.
    var isLong = false
    let marks: [StackMark]
    /// The sheet on top of the stack, from 1.
    var top = 1
    let measures: PaneMeasures
    @ViewBuilder let rail: () -> Rail

    /// The most lines the summary takes: a prompt's first line can be a page long, and the header never scrolls.
    private static var summaryLines: Int { 3 }

    private var stack: CGFloat { measures.stack(isLong: isLong) }
    private var clear: CGFloat { stack + Space.block }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading.padding(.trailing, clear)
            Spacer(minLength: isLong ? Space.inset : Space.block)
            rail().padding(.trailing, measures.stepsReachUnderStack(isLong: isLong) ? 0 : clear)
        }
        .padding(.horizontal, measures.edge).padding(.top, Pane.gutter)
        .frame(maxWidth: .infinity, minHeight: Pane.header, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .trailing) {
            PaneStack(step: top, marks: marks).frame(width: stack)
                .padding(.trailing, measures.isNarrow ? Pane.stackInset : measures.edge)
        }
        // The current step's line lies over the rule. None of the ground takes a click, which closes the step's list.
        .background(alignment: .bottom) { Hairline() }
        .background { PaneGlow() }
        .clipped()
        .surface(.header)
    }

    private var heading: some View {
        let words = Text(title).foregroundStyle(Palette.text), full = place.map { "\(title) in \($0)" } ?? title
        return VStack(alignment: .leading, spacing: Space.snug) {
            Group {
                if let place { Text("\(words) \(Text("in \(place)").foregroundStyle(Palette.muted))") } else { words }
            }
            .font(Typography.title).lineLimit(1).truncationMode(.middle).frame(minHeight: Pane.titleLine).help(full)
            .accessibilityAddTraits(.isHeader)
            if let summary {
                summary.font(Typography.caption).foregroundStyle(Palette.muted).lineLimit(PaneHeader<Rail>.summaryLines).fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Size.chip).help(summary)
            }
        }
    }
}

/// The header's ground, lit behind the stack.
private struct PaneGlow: View {
    /// Where the light falls and how far it reaches, in shares of the header.
    private static let centre: CGFloat = 0.82, across: CGFloat = 0.4, down: CGFloat = 1.2

    var body: some View {
        GeometryReader { room in
            Palette.sidebarFooter
            EllipticalGradient(colors: [Palette.surfaceRaised, .clear])
                .frame(width: room.size.width * Self.across * 2, height: room.size.height * Self.down * 2)
                .position(x: room.size.width * Self.centre, y: room.size.height / 2)
        }
        .allowsHitTesting(false)
    }
}

/// A pane's steps on the header's rule: a disc with the number, or a check once done, and the step's name; the current
/// one underlined. After a done step stands what was picked in it, where there is room. A done step is the way back to
/// it, by a click or ⌘1….
struct PaneSteps: View {
    let steps: [Step]
    let step: Int
    let isNarrow: Bool
    let onSelect: (Int) -> Void
    /// With more steps than this what was picked is said in the header's own line, not beside each.
    static let named = 3
    /// What was picked in the steps before `step`, in one line, for a form of many steps.
    static func summary(_ steps: [Step], at step: Int) -> String? {
        guard steps.count > named else { return nil }
        let picked = steps.prefix(max(step - 1, 0)).compactMap(\.picked).filter { !$0.isEmpty }
        return picked.isEmpty ? nil : picked.joined(separator: " · ")
    }

    private var isLong: Bool { steps.count > Self.named }

    var body: some View {
        HStack(spacing: isLong && isNarrow ? Space.section : Space.margin) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, item in
                let number = index + 1
                Group {
                    if StepNavigation.canNavigate(from: step, to: number, count: steps.count) {
                        Button { onSelect(number) } label: { row(item, number).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
                            .help(item.name + " · ⌘" + String(number))
                            .accessibilityLabel("Go to " + item.name).accessibilityValue(item.picked ?? "")
                    } else { row(item, number) }
                }
                .overlay(alignment: .leading) {
                    if index > 0, !(isLong && isNarrow) {
                        Palette.borderStrong.frame(width: Space.gap, height: Hairline.thickness).offset(x: -(Space.margin + Space.gap) / 2)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StepNavigation.accessibilityLabel(step: step, names: steps.map(\.name)))
    }

    private func row(_ item: Step, _ number: Int) -> some View {
        let current = number == step, done = number < step
        return HStack(spacing: Space.snug) {
            Group {
                if done { Image(systemName: "checkmark").font(Typography.micro).foregroundStyle(Palette.text) }
                else { Text("\(number)").font(Typography.micro.tabular).foregroundStyle(current ? Palette.sidebarFooter : Palette.muted) }
            }
            .frame(width: Size.slot, height: Size.slot)
            .background(Circle().fill(current ? Palette.text : .clear))
            .overlay(Circle().strokeBorder(current ? .clear : Palette.borderStrong, lineWidth: 1))
            HStack(alignment: .firstTextBaseline, spacing: Space.base) {
                Text(item.name).font(Typography.body).foregroundStyle(current ? Palette.text : Palette.muted).fixedSize()
                if done, !isNarrow, !isLong, let picked = item.picked, !picked.isEmpty {
                    WidthLimit(most: Pane.pick) {
                        Text(picked).font(Typography.help).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
        }
        .frame(height: Pane.rail)
        .overlay(alignment: .bottom) { if current { Palette.text.frame(height: Size.tabIndicator) } }
    }
}

/// Its content at its own width, never more than `most`: a `frame(maxWidth:)` would take the whole of it for a word.
private struct WidthLimit: Layout {
    let most: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? most, most), height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        subviews.first.map { $0.dimensions(in: ProposedViewSize(bounds.size))[guide] }
    }
}
