import SwiftUI

/// How a form in the pane window, or in a window of its own, closes. A one-field sheet has none: it closes through
/// SwiftUI's own `dismiss`, which only a sheet answers.
struct FormClose {
    /// Cancel, and ⌘W: the draft goes, after asking when something was typed into it.
    let cancel: @MainActor () -> Void
    /// Its create went through: the draft is done, and its row gives way to what it made.
    let done: @MainActor () -> Void
    /// ⎋ with no list open: the keyboard goes back to the sidebar, and the draft stays where it is.
    let leave: @MainActor () -> Void
}

private struct FormCloseKey: EnvironmentKey { static let defaultValue: FormClose? = nil }

extension EnvironmentValues {
    /// The window's close actions for the form it holds; nil in a sheet and in a drawing.
    var formClose: FormClose? {
        get { self[FormCloseKey.self] }
        set { self[FormCloseKey.self] = newValue }
    }
}
