import SwiftUI

/// How what stands in the pane window closes: a draft's form, a list, Settings and the other forms without a row.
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
    /// The window's close actions for the form it holds; nil in a drawing.
    var formClose: FormClose? {
        get { self[FormCloseKey.self] }
        set { self[FormCloseKey.self] = newValue }
    }
}
