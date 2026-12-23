import SwiftUI
import AiTermUI
import AiTermCore

/// `AgentPicker` behind one field that says the choice, wherever an agent is one setting among others. The picker opens
/// from it as a list does, over the form and in its window: Escape, a click elsewhere and the field itself close it.
struct AgentField: View {
    let picker: AgentPicker
    /// What VoiceOver calls it: the row's own label.
    var label = "Agent"
    @Binding var isOpen: Bool
    @FocusState private var focused: Bool
    @State private var older = OlderModels()
    /// The most room the picker takes from a wide field: its own columns need no more.
    private static let pickerWidth: CGFloat = 560

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: Space.base) {
                if let agent = picker.agent { VendorMark(agent: agent.session, size: Size.chip) }
                if let agent = picker.shownAgent {
                    Text(agent.displayName).font(Typography.body).foregroundStyle(Palette.text).lineLimit(1).layoutPriority(1)
                }
                Text(picker.choice).font(Typography.body)
                    .foregroundStyle(picker.shownAgent == nil ? Palette.text : Palette.muted).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(Typography.micro).foregroundStyle(Palette.muted)
                    .frame(width: Size.menuRow)
            }
            .padding(.leading, Space.inset)
            .frame(height: Size.control)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fieldBox(focused: focused || isOpen)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(keys: [.space, .return, .downArrow], phases: .down) { press in
            guard press.modifiers.subtracting(.numericPad).isEmpty else { return .ignored }
            isOpen = true
            return .handled
        }
        .onChange(of: isOpen) { _, open in if !open { focused = true; older = OlderModels() } }
        .fieldList(isOpen: isOpen, maxWidth: Self.pickerWidth, close: { isOpen = false }) { AgentPanel(picker: picker, label: label, older: $older) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(picker.spoken)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { isOpen.toggle() }
    }
}

/// The picker as it opens from a field: its rows under each other with their labels above, on a floating ground. It
/// takes the keyboard as it appears, on the first thing it lets choose, or on the models when unfolding them drew it anew.
private struct AgentPanel: View {
    let picker: AgentPicker
    let label: String
    @Binding var older: OlderModels
    @Environment(\.formScroll) private var formScroll
    @FocusState private var inReasoning: Bool
    private static let reasoning = "reasoning row"

    var body: some View {
        VStack(alignment: .leading, spacing: Space.gap) {
            if !picker.agents.isEmpty { picker.tiles(takesFocus: !older.wasAsked) }
            picker.modelRow(takesFocus: picker.agents.isEmpty || older.wasAsked, older: $older)
            picker.reasoningRow.focused($inReasoning).id(Self.reasoning)
        }
        .onChange(of: inReasoning) { _, entered in if entered { formScroll?.scrollTo(Self.reasoning) } }
        .environment(\.formLabels, .above)
        // Never as wide as four tiles in a line need.
        .environment(\.formColumnWidth, Pane.labelsBeside)
        .padding(Space.block)
        .fieldListChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
