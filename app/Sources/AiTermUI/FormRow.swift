import SwiftUI

/// Where a form's labels stand: beside their control, or above it in a column too narrow for both.
public enum FormLabels: Equatable, Sendable {
    case beside, above

    /// For a column `width` across.
    public init(columnWidth width: CGFloat) { self = width < Pane.labelsBeside ? .above : .beside }
}

private struct FormLabelsKey: EnvironmentKey { static let defaultValue = FormLabels.above }
private struct HelpStyleKey: EnvironmentKey { static let defaultValue = Typography.help }

public extension EnvironmentValues {
    /// Set once by whatever lays the form out: the pane's frame, or a window of its own.
    var formLabels: FormLabels {
        get { self[FormLabelsKey.self] }
        set { self[FormLabelsKey.self] = newValue }
    }
    /// The face of `HelpText`: `Typography.help`, and `Typography.caption` for a form's own explanations.
    var helpStyle: TypeStyle {
        get { self[HelpStyleKey.self] }
        set { self[HelpStyleKey.self] = newValue }
    }
}

/// A form's rows, a hairline between each two. The first stands at the column's top.
public struct FormRows<Content: View>: View {
    @Environment(\.formLabels) private var labels
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let gap = labels == .beside ? Space.block : Space.gap
        VStack(alignment: .leading, spacing: gap) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Hairline() }
                    row
                }
            }
        }
    }
}

/// The one labelled row of every form: its label at the left, centred on the control's first line, and at the right
/// the control with its explanation under it, as wide as the control. The label's column holds the label and at most
/// one button, `accessory`. In a narrow column the label goes above and its button to the label's end
/// (`EnvironmentValues.formLabels`).
public struct FormRow<Accessory: View, Content: View>: View {
    let label: String
    let accessory: Accessory
    let content: Content
    @Environment(\.formLabels) private var labels

    public init(_ label: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.label = label; self.accessory = accessory(); self.content = content()
    }

    public var body: some View {
        // One layout that changes, not two views: a field keeps what is typed in it as the window is resized.
        FormRowLayout(labels: labels) {
            Text(label)
                .font(labels == .beside ? Typography.bodyEmphasis : Typography.label)
                .foregroundStyle(labels == .beside ? Palette.text : Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: labels == .beside ? Size.control : Size.slot)
            accessory
            VStack(alignment: .leading, spacing: Space.snug) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.helpStyle, Typography.caption)
        }
    }
}

public extension FormRow where Accessory == EmptyView {
    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.init(label, accessory: { EmptyView() }, content: content)
    }
}

/// Label, optional button, control.
struct FormRowLayout: Layout {
    let labels: FormLabels

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? Pane.labelsBeside
        return CGSize(width: width, height: frames(subviews, width: width).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        guard let label = subviews.first, let control = subviews.last, subviews.count > 1 else { return [] }
        let button = subviews.count > 2 ? subviews[1] : nil
        let buttonSize = button?.sizeThatFits(.unspecified) ?? .zero
        func height(_ view: LayoutSubview, _ width: CGFloat) -> CGFloat { view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        var frames: [CGRect]
        switch labels {
        case .beside:
            let left = height(label, Pane.label), x = Pane.label + Space.margin, rest = max(width - x, 0)
            frames = [CGRect(x: 0, y: 0, width: Pane.label, height: left)]
            if button != nil { frames.append(CGRect(origin: CGPoint(x: 0, y: left + Space.tight), size: buttonSize)) }
            frames.append(CGRect(x: x, y: 0, width: rest, height: height(control, rest)))
        case .above:
            let room = max(width - (button == nil ? 0 : buttonSize.width + Space.base), 0)
            let line = max(height(label, room), buttonSize.height)
            frames = [CGRect(x: 0, y: (line - height(label, room)) / 2, width: room, height: height(label, room))]
            if button != nil { frames.append(CGRect(origin: CGPoint(x: width - buttonSize.width, y: (line - buttonSize.height) / 2), size: buttonSize)) }
            frames.append(CGRect(x: 0, y: line + Space.snug, width: width, height: height(control, width)))
        }
        return frames
    }
}

/// Subordinate copy under a control: what a field means, why an option is unavailable, what went
/// wrong: `Typography.help`, or a form's own size inside a `FormRow` (`helpStyle`). It inks itself by `tone` — a caller's `.foregroundStyle` outside it would lose to the ink
/// set inside, which is how three warnings once drew grey.
public struct HelpText: View {
    /// What the copy is saying.
    public enum Tone: Equatable, Sendable {
        /// Explanation: the default, in secondary ink.
        case secondary
        /// Something needs attention — a failed search, a missing CLI — in the warning semantic.
        case warning
    }

    let text: Text
    let tone: Tone
    let fixedVerticalSize: Bool
    @Environment(\.surface) private var surface
    @Environment(\.helpStyle) private var style

    /// Paragraph help takes its full height; inline captions keep their container's height proposal.
    public init(_ text: String, tone: Tone = .secondary, fixedVerticalSize: Bool = true) {
        self.init(Text(text), tone: tone, fixedVerticalSize: fixedVerticalSize)
    }

    /// Composed text keeps its own emphasis, with the same help face and surface-aware secondary ink.
    public init(_ text: Text, tone: Tone = .secondary, fixedVerticalSize: Bool = true) {
        self.text = text
        self.tone = tone
        self.fixedVerticalSize = fixedVerticalSize
    }

    public var body: some View {
        text.font(style)
            .foregroundStyle(tone == .warning && !surface.isOnAccent ? Palette.amber : surface.secondaryInk)
            .fixedSize(horizontal: false, vertical: fixedVerticalSize)
    }
}
