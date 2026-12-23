import Foundation

/// One entry of an agent's model list. `id` is what goes on the command line; `label` and `detail`
/// are what the CLI itself shows for it, so the sheet reads like the agent's own `/model` picker. `isOlder` is one its own picker keeps apart from the current ones.
public struct AgentModel: Equatable, Hashable, Identifiable, Sendable {
    public var id: String, label: String, detail: String?, efforts: [String], defaultEffort: String?
    public var isOlder: Bool
    public init(id: String, label: String, detail: String?, efforts: [String], defaultEffort: String?, isOlder: Bool = false) {
        self.id = id; self.label = label; self.detail = detail; self.efforts = efforts; self.defaultEffort = defaultEffort; self.isOlder = isOlder
    }
}
