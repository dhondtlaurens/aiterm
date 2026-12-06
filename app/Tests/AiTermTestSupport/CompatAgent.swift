import Foundation
import AiTermCore

/// The agent a compatibility run judges (`scripts/compat-check.sh`). xUnit output names a
/// parametrised test once, without its argument, so the check runs the compatibility suites once
/// per agent with `AITERM_COMPAT_AGENT=<agent>`: a parametrised test then runs for that agent alone,
/// and a test of one agent runs only in its own agent's run. Unset, as in the gate, every agent runs.
public enum CompatAgent {
    public static var selected: AgentKind? {
        ProcessInfo.processInfo.environment["AITERM_COMPAT_AGENT"].flatMap(AgentKind.init(rawValue:))
    }

    /// The arguments a test over several agents runs with.
    public static func agents(_ candidates: [AgentKind] = AgentKind.allCases) -> [AgentKind] {
        selected.map { chosen in candidates.filter { $0 == chosen } } ?? candidates
    }

    /// Whether a test of `agent` alone runs.
    public static func runs(_ agent: AgentKind) -> Bool { selected.map { $0 == agent } ?? true }
}
