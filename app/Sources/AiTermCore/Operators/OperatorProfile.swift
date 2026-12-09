import Foundation

/// The Oracle: another model that checks the Operator, on or off with its agent kept.
public struct OracleSetting: Codable, Equatable, Sendable {
    public var isOn: Bool
    public var agent: AgentKind
    public var model: String
    public var reasoning: String?

    public init(isOn: Bool, agent: AgentKind, model: String, reasoning: String?) {
        self.isOn = isOn; self.agent = agent; self.model = model; self.reasoning = reasoning
    }

    /// On, from another model family than the Claude lead.
    public static let standard = OracleSetting(isOn: true, agent: .codex, model: "gpt-6-astra", reasoning: "medium")
}

/// The Operator's profile: its lead agent, model, reasoning, Oracle, and standing instructions.
public struct OperatorProfile: Codable, Equatable, Sendable {
    public var agent: AgentKind
    public var model: String
    public var reasoning: String?
    public var oracle: OracleSetting
    /// Standing instructions for every signal, from Settings › Operator; empty for none.
    public var instructions: String

    public init(agent: AgentKind = AgentKind.operatorAgent, model: String, reasoning: String?,
                oracle: OracleSetting = .standard, instructions: String = "") {
        self.agent = agent; self.model = model; self.reasoning = reasoning
        self.oracle = oracle; self.instructions = instructions
    }

    private enum CodingKeys: String, CodingKey { case agent, model, reasoning, oracle, instructions }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Profiles saved in UserDefaults before multi-harness Operator omit `agent`.
        agent = try container.decodeIfPresent(AgentKind.self, forKey: .agent) ?? AgentKind.operatorAgent
        model = try container.decode(String.self, forKey: .model)
        reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
        oracle = try container.decode(OracleSetting.self, forKey: .oracle)
        instructions = try container.decode(String.self, forKey: .instructions)
    }
}
