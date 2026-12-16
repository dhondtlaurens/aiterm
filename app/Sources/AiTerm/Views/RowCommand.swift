import SwiftUI
import AiTermCore

/// One command shared by a row's menu and its spoken actions.
struct RowCommand {
    enum Role { case normal, destructive }
    let title: String
    var role: Role = .normal
    var enabled = true
    /// A switch's state: the menu checks it while on, and VoiceOver hears `spoken`. Nil for a plain command.
    var checked: Bool? = nil
    /// What VoiceOver calls the action, when the title alone would not say what it does: a switch's name.
    var spoken: String? = nil
    let action: () -> Void

    var accessibilityTitle: String { spoken ?? (title.hasSuffix("…") ? String(title.dropLast()) : title) }

    /// Whether a menu of `groups` has anything to choose: without, its gear greys.
    static func anyEnabled(in groups: [[Self]]) -> Bool { groups.contains { $0.contains(where: \.enabled) } }

    static func accessible(in groups: [[Self]]) -> [Self] {
        groups.flatMap { $0 }.filter(\.enabled)
    }

    /// The moves of a project heading or a divider. `up` and `down` say whether anything lies that way: at an end,
    /// the step and the jump toward it grey together.
    static func moves(enabled: Bool, up: Bool, down: Bool, perform: @escaping (ItemMove) -> Void) -> [Self] {
        ItemMove.allCases.map { move in
            let title = switch move {
            case .top: "Move to Top"
            case .up: "Move Up"
            case .down: "Move Down"
            case .bottom: "Move to Bottom"
            }
            return Self(title: title, enabled: enabled && (move.isUpward ? up : down)) { perform(move) }
        }
    }

    static func open(path: String) -> [Self] {
        var commands = [Self(title: "Open in Finder") { ExternalApps.openInFinder(path: path) }]
        if ExternalApps.vscode != nil {
            commands.append(Self(title: "Open in VS Code") { ExternalApps.openInVSCode(path: path) })
        }
        return commands
    }
}

/// Empty groups contribute neither buttons nor separators.
struct RowCommandMenu: View {
    let groups: [[RowCommand]]

    var body: some View {
        let groups = groups.filter { !$0.isEmpty }
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index].indices, id: \.self) { item in
                let command = groups[index][item]
                if let checked = command.checked {
                    Toggle(command.title, isOn: Binding(get: { checked }, set: { _ in command.action() }))
                        .disabled(!command.enabled)
                } else {
                    Button(command.title, role: command.role == .destructive ? .destructive : nil, action: command.action)
                        .disabled(!command.enabled)
                }
            }
        }
    }
}

/// VoiceOver cannot grey actions, so it offers only enabled commands, in menu order.
struct RowCommandActions: ViewModifier {
    let groups: [[RowCommand]]

    func body(content: Content) -> some View {
        let commands = RowCommand.accessible(in: groups)
        content.accessibilityActions {
            ForEach(commands.indices, id: \.self) { index in
                let command = commands[index]
                Button(command.accessibilityTitle, action: command.action)
            }
        }
    }
}

/// A heading with no commands has no context menu.
struct RowCommandContextMenu: ViewModifier {
    let groups: [[RowCommand]]

    func body(content: Content) -> some View {
        if groups.contains(where: { !$0.isEmpty }) {
            content.contextMenu { RowCommandMenu(groups: groups) }
        } else {
            content
        }
    }
}
