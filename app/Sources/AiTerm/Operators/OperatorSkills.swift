import Foundation
import AiTermCore

enum OperatorSkills {
    /// The workers' agents (`AgentKind.fullSupport`), whose skills a signal's prompt can name.
    static var agents: [AgentKind] { AgentKind.fullSupport }

    /// The skills of each of `agents` at each of `paths` (nil: the home alone), every name once, in that order. Blocking.
    static func listed(of agents: [AgentKind] = agents, at paths: [String?], _ skills: (AgentKind, String?) -> [AgentCompletion]) -> [AgentCompletion] {
        var seen = Set<String>(), all: [AgentCompletion] = []
        for agent in agents {
            for path in paths {
                for item in skills(agent, path) where seen.insert(item.name).inserted { all.append(item) }
            }
        }
        return all
    }
}
