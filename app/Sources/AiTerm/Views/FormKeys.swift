import SwiftUI
import AiTermUI

/// A form's primary action: the house primary button (`PushButtonStyle`), answering ⌘↩ and only ⌘↩ — the keycaps it shows.
/// A plain ⏎ stays with the focused control: a newline in the prompt editor, a pick in a dropdown.
struct PrimaryButton: View {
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

extension View {
    /// ⎋ for a form's footer, as a hidden button of its own rather than Cancel's key: an open list closes first, and a
    /// button's key equivalent would beat the field's own ⎋. `closeList` closes one — a picker's results, or the prompt
    /// editor's completions — and says whether there was one; `cancel` runs only when there was none. Inactive, ⎋ does nothing here.
    func formEscapeKey(active: Bool = true, closeList: @escaping () -> Bool, cancel: @escaping () -> Void) -> some View {
        overlay {
            if active { Button("Close") { if !closeList() { cancel() } }.keyboardShortcut(.cancelAction).hidden() }
        }
    }
}
