import AppKit

/// AiTerm supports dark appearance only. Applying it to the application makes windows,
/// sheets, native controls, and startup alerts inherit the same appearance.
@MainActor
enum Appearance {
    /// Text at the weight it is designed at. macOS thickens light text on a dark ground, by a quarter to a third here; with
    /// `AppleFontSmoothing` 0 as this app's own default it does not. It is read as the application object is made, so this
    /// comes first. Nothing is saved, no other app changes, and a value the person set wins.
    nonisolated static func drawTextUnthickened() {
        UserDefaults.standard.register(defaults: ["AppleFontSmoothing": 0])
    }

    static func apply() {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }
}
