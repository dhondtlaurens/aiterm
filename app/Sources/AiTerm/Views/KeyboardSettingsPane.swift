import SwiftUI
import AiTermUI

/// One key the app answers to, as Settings › Interface lists it.
struct KeyBinding: Equatable, Identifiable {
    let action: String
    let keys: [String]
    var id: String { action }

    /// The keys as VoiceOver should say them. It names the glyphs by their Unicode names otherwise
    /// — ⎋ is "broken circle with northwest arrow" — so the ones the tab lists are spelt out.
    var spokenKeys: String {
        keys.map { Self.spokenNames[$0] ?? $0 }.joined(separator: " ")
    }

    private static let spokenNames = [
        "⌘": "Command", "⇧": "Shift", "⌥": "Option", "⌃": "Control", "↩": "Return", "⎋": "Escape",
        "⌫": "Delete", "⇥": "Tab", "↑": "Up Arrow", "↓": "Down Arrow", "←": "Left Arrow", "→": "Right Arrow",
        "−": "minus", "+": "plus", "1–4": "1 to 4",
    ]
}

/// A group of keys that work in the same place.
struct KeyBindingGroup: Equatable, Identifiable {
    let title: String
    let help: String
    let bindings: [KeyBinding]
    var id: String { title }
}

enum KeyBindings {
    /// Every key AiTerm answers to, plus the one macOS key that moves between it and iTerm2.
    /// Ordered by reach, widest first — each group works only where the one before it does — and,
    /// within a group, in the order they are used. Written out by hand: the handlers live in the
    /// menu bar, the sidebar list, the forms and the pickers, and `KeyboardSettingsTests` checks
    /// the menu's against this list.
    static let all: [KeyBindingGroup] = [
        KeyBindingGroup(title: "Switching apps",
                        help: "macOS’s own switcher, not AiTerm’s. A quick press goes back to the app you were last in.",
                        bindings: [KeyBinding(action: "Switch between AiTerm and iTerm2", keys: ["⌘", "⇥"])]),
        // Each row is a menu item, titled verbatim: File's, View's, then the AiTerm menu's, each in
        // its menu's order.
        KeyBindingGroup(title: "Anywhere in AiTerm", help: "The menu bar’s keys. ⌘A opens the Archive outside a text field.", bindings: [
            KeyBinding(action: "Add Project…", keys: ["⌘", "P"]),
            KeyBinding(action: "Add Divider…", keys: ["⌘", "D"]),
            KeyBinding(action: "New Task…", keys: ["⌘", "N"]),
            KeyBinding(action: "New Review…", keys: ["⌘", "R"]),
            KeyBinding(action: "New Terminal…", keys: ["⌘", "T"]),
            KeyBinding(action: "New Signal…", keys: ["⌘", "S"]),
            KeyBinding(action: "Discard Draft", keys: ["⌘", "W"]),
            KeyBinding(action: "Zoom In", keys: ["⌘", "+"]),
            KeyBinding(action: "Zoom Out", keys: ["⌘", "−"]),
            KeyBinding(action: "Actual Size", keys: ["⌘", "0"]),
            KeyBinding(action: "Focus View", keys: ["⌘", "F"]),
            KeyBinding(action: "List View", keys: ["⌘", "L"]),
            KeyBinding(action: "Show Archive", keys: ["⌘", "A"]),
            KeyBinding(action: "Review Decisions…", keys: ["⇧", "⌘", "D"]),
            KeyBinding(action: "Backpack Mode", keys: ["⌘", "B"]),
            KeyBinding(action: "Settings…", keys: ["⌘", ","]),
            KeyBinding(action: "Hide AiTerm", keys: ["⌘", "H"]),
            KeyBinding(action: "Hide Others", keys: ["⌥", "⌘", "H"]),
            KeyBinding(action: "Quit AiTerm", keys: ["⌘", "Q"]),
        ]),
        KeyBindingGroup(title: "Sidebar", help: "While the list has the keyboard.", bindings: [
            KeyBinding(action: "Peek at a row’s window", keys: ["↑", "↓"]),
            KeyBinding(action: "Go to the row’s window, fold or open a project or signal, or start a task or terminal in an empty project", keys: ["↩"]),
            KeyBinding(action: "Open the row on its work, then its next tab", keys: ["→"]),
            KeyBinding(action: "The open row’s previous tab", keys: ["←"]),
            KeyBinding(action: "Close the open row", keys: ["⎋"]),
            KeyBinding(action: "Remove the task, review or terminal", keys: ["⌘", "⌫"]),
        ]),
        KeyBindingGroup(title: "Forms", help: "New Task, New Review, New Signal, Add Project and their edits beside the sidebar, the Archive, Settings, Backpack Mode, Review Decisions, New Terminal, Rename and Add Divider.", bindings: [
            KeyBinding(action: "Go to a completed creation step", keys: ["⌘", "1–4"]),
            KeyBinding(action: "Continue, create or save", keys: ["⌘", "↩"]),
            KeyBinding(action: "Close the list; then back to the sidebar from a draft, or cancel", keys: ["⎋"]),
            // One row for the four: the tabs are numbered in the order the tab bar draws them.
            KeyBinding(action: "Switch Settings tabs", keys: ["⌘", "1–4"]),
            KeyBinding(action: "Remove the selected Archive item", keys: ["⌘", "⌫"]),
        ]),
        KeyBindingGroup(title: "Lists and the prompt", help: "A picker’s results, and the prompt’s completions.", bindings: [
            KeyBinding(action: "Move through the list", keys: ["↑", "↓"]),
            KeyBinding(action: "Pick the highlighted item", keys: ["↩"]),
            KeyBinding(action: "Close the list", keys: ["⎋"]),
            KeyBinding(action: "Commands and skills", keys: ["/"]),
            KeyBinding(action: "Files and folders", keys: ["@"]),
        ]),
    ]
}

/// The Interface tab's "Keyboard shortcuts" section: every key, read-only for now, under one line of
/// help. Each group is a card, as "Sidebar badges" is above it, with rows split by a
/// `Hairline` and the keys in `Kbd`'s caps, inked for the card they lie on, at the trailing edge.
struct KeyboardSettingsPane: View {
    /// A line of one key to read.
    private static let line: CGFloat = 36

    var body: some View {
        SettingsSection("Keyboard shortcuts", line: "Shortcuts can’t be changed yet.", follows: true) {
            ForEach(KeyBindings.all) { group($0) }
        }
    }

    private func group(_ group: KeyBindingGroup) -> some View {
        FormCard(grouped: true) {
            FormCardHeading(group.title, group.help)
            SettingsLines(row: Self.line) {
                ForEach(group.bindings) { binding in
                    HStack(spacing: Space.block) {
                        Text(binding.action).font(Typography.body).foregroundStyle(Palette.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Kbd(binding.keys)
                    }
                    // The caps are hidden from VoiceOver, so the row reads its keys out in words.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(binding.action)
                    .accessibilityValue(binding.spokenKeys)
                }
            }
        }
    }
}
