import SwiftUI
import AiTermUI
import AiTermCore

/// The one editor for a prompt, a description, a query or standing instructions: the text view with its placeholder,
/// focus ring and completions. `height` nil takes what its form has left, down to `minimumHeight`.
struct PromptField: View {
    /// Made as the field draws rather than as its form is built: a `Binding` reads its value when it is made, and a
    /// form that read the prompt would be redrawn whole on every keystroke.
    private let text: () -> Binding<String>
    let agent: AgentKind
    let completions: PromptCompletions
    let placeholder: String?
    let height: CGFloat?
    let focusOnAppear: Bool
    /// Whether ⇥ in the empty editor writes the placeholder in: for a query, whose example is often what is wanted.
    let tabFillsPlaceholder: Bool
    /// Snapshots can supply a fixed popup while the editor continues to handle its own input.
    @Environment(PromptCompletions.self) private var exampleCompletions: PromptCompletions?
    @State private var focused = false

    init(text: @autoclosure @escaping () -> Binding<String>, agent: AgentKind, completions: PromptCompletions,
         placeholder: String? = "Describe what the agent should do.", height: CGFloat? = nil, focusOnAppear: Bool = true,
         tabFillsPlaceholder: Bool = false) {
        self.text = text; self.agent = agent; self.completions = completions; self.placeholder = placeholder
        self.height = height; self.focusOnAppear = focusOnAppear; self.tabFillsPlaceholder = tabFillsPlaceholder
    }

    /// The shortest a prompt that fills its step gets, before the step scrolls.
    static let minimumHeight: CGFloat = 150

    var body: some View {
        let text = self.text()
        ZStack(alignment: .topLeading) {
            PromptEditor(text: text, agent: agent, completions: completions,
                         onFocusChange: { if focused != $0 { focused = $0 } }, focusOnAppear: focusOnAppear,
                         tabFill: tabFillsPlaceholder ? placeholder : nil)
                .frame(minHeight: height ?? Self.minimumHeight, idealHeight: height ?? Self.minimumHeight, maxHeight: height ?? .infinity)
                .fieldBox(focused: focused)
            PromptPlaceholder(text: text, placeholder: placeholder)
        }
        .modifier(CompletionList(completions: exampleCompletions ?? completions))
    }
}

/// The completions as a list of the field, opened from the caret's own line.
private struct CompletionList: ViewModifier {
    let completions: PromptCompletions

    func body(content: Content) -> some View {
        content.background(alignment: .topLeading) { CompletionLine(completions: completions) }
    }
}

/// The caret's line as something a list opens from. Alone in reading the popup's state: a caret move redraws this, not the
/// editor.
private struct CompletionLine: View {
    let completions: PromptCompletions

    var body: some View {
        let line = completions.line
        Color.clear.frame(width: completions.fieldWidth, height: line.height)
            .overlay(alignment: .topLeading) {
                Color.clear.frame(width: CompletionPopup.width(in: completions.fieldWidth), height: line.height)
                    .fieldList(isOpen: completions.isOpen, current: completions.visible.indices.contains(completions.index) ? completions.visible[completions.index].id : nil) { CompletionPopup.list(completions) }
                    .offset(x: CompletionPopup.leading(anchorX: line.minX, width: CompletionPopup.width(in: completions.fieldWidth),
                                                       fieldWidth: completions.fieldWidth))
            }
            .offset(y: line.minY)
    }
}

/// A prompt as the one field of its step: its label, the editor, which takes the height that is left, its hint, and
/// `extras`, the checkboxes for what goes to the agent with it, beside each other where they fit.
struct FilledPrompt<Field: View, Extras: View>: View {
    let label: String
    var hint = CompletionHint.text
    @ViewBuilder let field: () -> Field
    @ViewBuilder let extras: () -> Extras

    var body: some View {
        VStack(alignment: .leading, spacing: Space.snug) {
            Text(label).font(Typography.label).foregroundStyle(Palette.muted)
            field()
            HelpText(hint).environment(\.helpStyle, Typography.caption)
            Group(subviews: extras()) { rows in
                if !rows.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Space.margin) { rows }
                        VStack(alignment: .leading, spacing: Space.snug) { rows }
                    }
                }
            }
        }
    }
}

/// Reads the changing prompt here, so placeholder updates do not redraw the step. Any `PromptEditor` lays it over itself.
struct PromptPlaceholder: View {
    @Binding var text: String
    let placeholder: String?
    /// The empty-prompt placeholder sits where `PromptEditor`'s first glyph would: across, its text
    /// inset plus the container's line-fragment padding; down, its text inset plus
    /// ``placeholderDrop``. Read from the editor, so the two move together if its inset changes.
    private static var placeholderInsetX: CGFloat { PromptEditor.textInset.width + PromptEditor.lineFragmentPadding }
    private static var placeholderInsetY: CGFloat { PromptEditor.textInset.height + placeholderDrop }
    /// A point further down, fitted to where the text view draws its first line rather than derived
    /// from it; bespoke to this one overlay.
    private static var placeholderDrop: CGFloat { 1 }

    var body: some View {
        if text.isEmpty, let placeholder {
            Text(placeholder).font(Typography.promptMono).foregroundStyle(Palette.placeholder)
                .padding(.horizontal, Self.placeholderInsetX).padding(.top, Self.placeholderInsetY).allowsHitTesting(false)
        }
    }
}
