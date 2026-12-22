import SwiftUI
import AiTermUI

/// How a pane is arranged at its window's width.
enum PaneWidth: Equatable {
    /// The cover at the left and what follows at the right, at their full widths, or both narrower.
    case wide, medium
    /// The cover a header, what follows under the step.
    case narrow

    init(_ width: CGFloat) { self = width >= Pane.wide ? .wide : width >= Pane.columns ? .medium : .narrow }

    var cover: CGFloat { self == .wide ? Pane.cover : Pane.coverNarrow }
    var following: CGFloat { self == .wide ? Pane.following : Pane.followingNarrow }
    /// The step's own inset from the frame's edges.
    var margin: CGFloat { self == .wide ? Pane.gutter : Space.margin }

    /// The form column a step gets in a window `width` across.
    func column(in width: CGFloat, hasFollowing: Bool) -> CGFloat {
        let sides = self == .narrow ? 0 : cover + (hasFollowing ? following : 0)
        return max(width - sides - 2 * margin, 0)
    }
}

/// The frame of every pane with steps: its cover with the title, the steps and the stack, the current step, what
/// follows from it, and the footer. It is always exactly its window's height and does not move between steps; only the
/// step and what follows scroll. Under `Sheet.paneWidth` it keeps that width and scrolls sideways.
///
/// Keys and moves are `StepNavigation`'s.
struct SteppedPane<Content: View, Following: View, Notices: View>: View {
    let title: String
    /// The project it is for, said after the title.
    let place: String?
    /// Lines under the title, on what the form is for.
    let details: [Text]
    /// One alone is a form without steps: neither it nor its name is said.
    let steps: [Step]
    @Binding var step: Int
    let createLabel: String
    let creating: () -> Bool
    let create: () async -> Bool
    let content: Content
    let following: Following
    let notices: Notices
    @Environment(\.formClose) private var formClose

    init(title: String, place: String? = nil, details: [Text] = [], steps: [Step], step: Binding<Int>, createLabel: String,
         creating: @autoclosure @escaping () -> Bool, create: @escaping () async -> Bool,
         @ViewBuilder content: () -> Content, @ViewBuilder following: () -> Following, @ViewBuilder notices: () -> Notices) {
        self.title = title; self.place = place; self.details = details; self.steps = steps; self._step = step
        self.createLabel = createLabel; self.creating = creating; self.create = create
        self.content = content(); self.following = following(); self.notices = notices()
    }

    var body: some View {
        let moves = StepNavigation(steps: steps, step: $step, creating: creating, create: create, formClose: formClose)
        PaneRoom { size in frame(moves, size: size) }
    }

    private func frame(_ moves: StepNavigation, size: CGSize) -> some View {
        let width = PaneWidth(size.width), current = moves.current
        return PaneFrame(width: width) {
            PaneCover(title: title, place: place, details: details, steps: steps, step: step, marks: steps.map(\.mark), width: width, short: size.height < Pane.shortWindow,
                      onSelect: moves.navigate)
                .layoutValue(key: PanePartKey.self, value: .cover)
            PaneStep(name: current.name, width: width, fills: current.fills) { content }
                .environment(\.formLabels, FormLabels(columnWidth: width.column(in: size.width, hasFollowing: current.hasFollowing)))
                .environment(\.formColumnWidth, width.column(in: size.width, hasFollowing: current.hasFollowing))
                .layoutValue(key: PanePartKey.self, value: .step)
            if current.hasFollowing {
                PaneFollowing(width: width) { following }.layoutValue(key: PanePartKey.self, value: .following)
            }
            VStack(spacing: 0) {
                Hairline()
                StepFooter(step: step, count: steps.count, createLabel: createLabel, creating: creating(),
                                   canAdvance: current.canAdvance && !creating(), whyNot: current.whyNot, closeList: current.closeList,
                                   cancel: moves.cancel, escape: moves.escape, back: moves.back, advance: moves.advance) { notices }
                    .padding(.horizontal, width.margin).padding(.vertical, Space.block)
            }
            .layoutValue(key: PanePartKey.self, value: .footer)
        }
        .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: moves.closeLists) }
        .fieldListHost()
    }
}

/// The frame of a pane that lists: the same cover, with a line on what it holds where the steps would be, the list with
/// its own scroll, and the footer.
struct ListPane<Content: View, Footer: View>: View {
    let title: String
    /// What the list holds, in a few words; nil leaves the line out.
    var status: String? = nil
    let mark: StackMark
    @ViewBuilder let content: (PaneWidth) -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        PaneRoom { size in
            let width = PaneWidth(size.width)
            PaneFrame(width: width) {
                PaneCover(title: title, place: nil, details: status.map { [Text($0)] } ?? [], steps: [], step: 1, marks: [mark], width: width,
                          short: size.height < Pane.shortWindow, onSelect: { _ in })
                    .layoutValue(key: PanePartKey.self, value: .cover)
                content(width)
                    .padding(.horizontal, width.margin).padding(.top, width == .narrow ? Space.section : Pane.gutter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .layoutValue(key: PanePartKey.self, value: .step)
                VStack(spacing: 0) {
                    Hairline()
                    footer().padding(.horizontal, width.margin).padding(.vertical, Space.block)
                }
                .layoutValue(key: PanePartKey.self, value: .footer)
            }
        }
    }
}

/// The pane window's own size, never narrower than `Sheet.paneWidth`: under it the pane keeps that width and scrolls
/// sideways.
private struct PaneRoom<Content: View>: View {
    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        GeometryReader { room in
            let size = CGSize(width: max(room.size.width, Sheet.paneWidth), height: room.size.height)
            PaneScroll(axis: .horizontal) { content(size).frame(width: size.width, height: size.height) }
        }
        .background(Palette.surface)
    }
}

private struct FormColumnWidthKey: EnvironmentKey { static let defaultValue: CGFloat = Sheet.width }

extension EnvironmentValues {
    /// The width of the form column a control stands in, for what is laid out by it: the agent tiles.
    var formColumnWidth: CGFloat {
        get { self[FormColumnWidthKey.self] }
        set { self[FormColumnWidthKey.self] = newValue }
    }
}

/// The frame's parts.
enum PanePart { case cover, step, following, footer }
struct PanePartKey: LayoutValueKey { static let defaultValue = PanePart.step }

/// Places the parts for the window's width. One layout for every width, so a form keeps what is typed in it, and the
/// keyboard, as its window is resized.
struct PaneFrame: Layout {
    let width: PaneWidth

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
        let cover = part(.cover), step = part(.step), following = part(.following), footer = part(.footer)
        guard width != .narrow else {
            let top = height(cover, bounds.width), foot = height(footer, bounds.width)
            // In a short window the step keeps at least half of what the header and the footer leave.
            let panel = min(height(following, bounds.width), Pane.followingHeight, max((bounds.height - top - foot) / 2, 0))
            place(cover, CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: top))
            place(step, CGRect(x: bounds.minX, y: bounds.minY + top, width: bounds.width, height: bounds.height - top - foot - panel))
            place(following, CGRect(x: bounds.minX, y: bounds.maxY - foot - panel, width: bounds.width, height: panel))
            place(footer, CGRect(x: bounds.minX, y: bounds.maxY - foot, width: bounds.width, height: foot))
            return
        }
        let left = bounds.minX + width.cover, rest = bounds.width - width.cover
        let foot = height(footer, rest), panel = following == nil ? 0 : width.following
        place(cover, CGRect(x: bounds.minX, y: bounds.minY, width: width.cover, height: bounds.height))
        place(step, CGRect(x: left, y: bounds.minY, width: rest - panel, height: bounds.height - foot))
        place(following, CGRect(x: bounds.maxX - panel, y: bounds.minY, width: panel, height: bounds.height - foot))
        place(footer, CGRect(x: left, y: bounds.maxY - foot, width: rest, height: foot))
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
                ScrollView { content().environment(\.formScroll, reader) }.scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}

/// The step itself, under its name. A step whose one field fills it (the prompt) is at least the room's height.
private struct PaneStep<Content: View>: View {
    let name: String
    let width: PaneWidth
    let fills: Bool
    @ViewBuilder let content: () -> Content
    /// Room inside the scroll for a focus ring's halo, which the scroll would cut.
    private static var halo: CGFloat { Space.tight }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section - Self.halo) {
            // A header says the step's name in a narrow pane.
            if width != .narrow, !name.isEmpty { Text(name).font(Typography.title).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader) }
            GeometryReader { room in
                PaneScroll(axis: .vertical) {
                    AtLeastHeight(height: fills ? room.size.height - Self.halo - Space.margin : 0) { content() }
                        .padding(.horizontal, Self.halo).padding(.top, Self.halo).padding(.bottom, Space.margin)
                }
            }
            .padding(.horizontal, -Self.halo)
        }
        .padding(.horizontal, width.margin)
        .padding(.top, width == .narrow ? Space.section : Pane.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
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

/// What follows from the step: at the right, or under it in a narrow pane.
private struct PaneFollowing<Content: View>: View {
    let width: PaneWidth
    @ViewBuilder let content: () -> Content

    var body: some View {
        let narrow = width == .narrow
        PaneScroll(axis: .vertical) {
            VStack(alignment: .leading, spacing: Space.block) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, width == .medium ? Space.section : Space.margin)
                .padding(.top, narrow ? Space.block : Pane.gutter).padding(.bottom, narrow ? Space.block : Space.margin)
        }
        .environment(\.helpStyle, Typography.caption)
        .background(Palette.sidebar)
        .overlay(alignment: narrow ? .top : .leading) {
            Palette.border.frame(maxWidth: narrow ? .infinity : Hairline.thickness, maxHeight: narrow ? Hairline.thickness : .infinity)
        }
    }
}

/// The pane's cover: its title, its steps with what was chosen in each, and the stack; in a narrow pane a header with the
/// steps in a line.
private struct PaneCover: View {
    let title: String
    let place: String?
    let details: [Text]
    /// None in a pane that lists, which has no steps to go through.
    let steps: [Step]
    let step: Int
    let marks: [StackMark]
    let width: PaneWidth
    let short: Bool
    let onSelect: (Int) -> Void

    var body: some View {
        Group {
            if width == .narrow {
                VStack(alignment: .leading, spacing: Space.gap) {
                    heading
                    if steps.count > 1 { PaneSteps(steps: steps, step: step, inLine: true, onSelect: onSelect) }
                }
                    .padding(.trailing, Pane.stackHeader)
                    .padding(.horizontal, Space.margin).padding(.top, Pane.gutter).padding(.bottom, Space.block)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        PaneStack(step: step, marks: marks).frame(width: Pane.stackHeader).padding(.trailing, Space.gap)
                    }
            } else {
                VStack(alignment: .leading, spacing: Space.margin) {
                    heading
                    if steps.count > 1 { PaneSteps(steps: steps, step: step, inLine: false, onSelect: onSelect).padding(.trailing, Space.section) }
                    Spacer(minLength: 0)
                    PaneStack(step: step, marks: marks)
                        .frame(maxHeight: short ? Pane.stackShort : Pane.stack)
                        .padding(.leading, -Space.margin).padding(.horizontal, Space.gap)
                }
                .padding(.leading, Space.margin).padding(.top, Pane.gutter).padding(.bottom, Space.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background {
            ZStack {
                Palette.sidebarFooter
                EllipticalGradient(colors: [Palette.surfaceRaised, .clear], center: width == .narrow ? UnitPoint(x: 0.86, y: 0.5) : UnitPoint(x: 0.5, y: 0.78),
                                   endRadiusFraction: width == .narrow ? 0.6 : 0.5)
            }
        }
        .clipped()
        .overlay(alignment: width == .narrow ? .bottom : .trailing) {
            Palette.border.frame(maxWidth: width == .narrow ? .infinity : Hairline.thickness,
                                 maxHeight: width == .narrow ? Hairline.thickness : .infinity)
        }
    }

    private var heading: some View {
        let words = Text(title).foregroundStyle(Palette.text), full = place.map { "\(title) in \($0)" } ?? title
        return VStack(alignment: .leading, spacing: Space.snug) {
            Group {
                if let place { Text("\(words) \(Text("in \(place)").foregroundStyle(Palette.muted))") } else { words }
            }
            .font(Typography.title).lineLimit(1).truncationMode(.middle).help(full)
            .accessibilityAddTraits(.isHeader)
            if !details.isEmpty {
                VStack(alignment: .leading, spacing: Space.tight) {
                    ForEach(Array(details.enumerated()), id: \.offset) { _, line in
                        line.font(Typography.caption).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        }
        .padding(.trailing, width == .narrow ? 0 : Space.section)
    }
}

/// A pane's steps: a disc with the number, or a check once done, the step's name, and under a done step what was chosen
/// in it. A done step is the way back to it, by a click or ⌘1….
private struct PaneSteps: View {
    let steps: [Step]
    let step: Int
    let inLine: Bool
    let onSelect: (Int) -> Void
    /// A step's room in the column: its name over what was chosen.
    private static let rowHeight: CGFloat = 36
    /// More steps than this say only the current one's name in a line.
    private static let namedInLine = 3

    var body: some View {
        let layout = inLine ? AnyLayout(HStackLayout(spacing: Space.margin)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Space.base))
        layout {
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
                .overlay(alignment: .topLeading) { if index > 0 { connector } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StepNavigation.accessibilityLabel(step: step, names: steps.map(\.name)))
    }

    /// The line from the step before: down between the discs, or across between the names.
    private var connector: some View {
        Palette.borderStrong
            .frame(width: inLine ? Space.gap : Hairline.thickness, height: inLine ? Hairline.thickness : Size.slot)
            .offset(x: inLine ? -(Space.margin + Space.gap) / 2 : (Size.slot - Hairline.thickness) / 2,
                    y: inLine ? Size.slot / 2 : -(Size.slot + Space.hairline))
    }

    private func row(_ item: Step, _ number: Int) -> some View {
        let current = number == step, done = number < step
        return HStack(alignment: .top, spacing: inLine ? Space.snug : Space.gap) {
            Group {
                if done { Image(systemName: "checkmark").font(Typography.micro).foregroundStyle(Palette.text) }
                else { Text("\(number)").font(Typography.micro.tabular).foregroundStyle(current ? Palette.sidebarFooter : Palette.muted) }
            }
            .frame(width: Size.slot, height: Size.slot)
            .background(Circle().fill(current ? Palette.text : .clear))
            .overlay(Circle().strokeBorder(current ? .clear : Palette.borderStrong, lineWidth: 1))
            if !inLine || current || steps.count <= Self.namedInLine {
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.name).font(current ? Typography.card : Typography.bodyEmphasis)
                        .foregroundStyle(current ? Palette.text : Palette.muted).lineLimit(1)
                        .frame(height: Size.slot)
                    if !inLine, done, let picked = item.picked, !picked.isEmpty {
                        Text(picked).font(Typography.help).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
        }
        .frame(minHeight: inLine ? 0 : Self.rowHeight, alignment: .top)
    }
}
