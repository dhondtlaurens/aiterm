import Foundation

/// One read per catalogue load. Only the filesystem portion belongs in SkillCatalog's stamp cache:
/// package sources and enablement can change without touching any of its watched paths.
public struct NativeSkills: Sendable {
    typealias Query = @Sendable (AgentKind, URL?, [String: String]) -> String?
    private var query: Query?

    private init() {}

    init(query: @escaping Query) {
        self.query = query
    }

    public static let filesystem = NativeSkills()
    static let request = #"{"type":"get_commands","id":"aiterm-skills"}"# + "\n"

    public static let live = NativeSkills { agent, cwd, environment in
        let harness = agent.harness
        guard let arguments = harness.skillListArguments, let executable = HarnessCommandRunner.live.locate(harness.executable),
              let output = try? HarnessCommandRunner.launch(executable, arguments, environment, 5, in: cwd,
                  input: agent == .pi ? Data(request.utf8) : nil, limit: 4 * 1024 * 1024),
              output.status == 0, !output.timedOut, !output.stdoutTruncated else { return nil }
        return output.stdout
    }

    public func antigravityPlugins(home: URL) -> [AgentCompletion] {
        struct Plugin: Decodable { let name: String, enabled: Bool, path: String?, skills: [String]? }
        guard let output = query?(.agy, nil, ["HOME": home.path]),
              let plugins = try? JSONDecoder().decode([Plugin].self, from: Data(output.utf8)) else { return [] }
        var found: [AgentCompletion] = []
        for plugin in plugins where plugin.enabled {
            let root = plugin.path.map { URL(fileURLWithPath: $0).appendingPathComponent("skills") }
            for name in plugin.skills ?? [] {
                let leaf = SkillCatalog.leafName(name)
                let description = root.flatMap { SkillCatalog.frontmatter(of: $0.appendingPathComponent(leaf).appendingPathComponent("SKILL.md"))["description"] }
                found.append(AgentCompletion(name: SkillCatalog.qualify(name, with: plugin.name), kind: .skill,
                                             detail: description, source: .plugin(plugin.name)))
            }
        }
        return found
    }

    /// Pi's loose project skills come from disk, as Claude's and Codex's do; its RPC, run in the
    /// checkout, adds the user and package skills (a project's own packages too) its settings enable.
    public func discover(agent: AgentKind, projectPath: String?, home: URL,
                         claudeConfig: ClaudeConfig = ClaudeConfig()) -> [AgentCompletion] {
        let disk = SkillCatalog.discover(agent: agent, projectPath: projectPath, home: home, claudeConfig: claudeConfig)
        switch agent {
        case .agy:
            return SkillCatalog.ordered(disk + antigravityPlugins(home: home))
        case .pi:
            guard let query, let projectPath else { return disk }
            let project = URL(fileURLWithPath: projectPath, isDirectory: true)
            let native = query(.pi, project, ["HOME": home.path, "PI_OFFLINE": "1"]).flatMap(Self.piSkills) ?? []
            let named = Set(disk.map(\.name))
            return SkillCatalog.ordered(disk + native.filter { !named.contains($0.name) })
        default:
            return disk
        }
    }

    static func piSkills(_ output: String) -> [AgentCompletion]? {
        struct Reply: Decodable {
            struct Payload: Decodable {
                struct Command: Decodable {
                    struct Info: Decodable { let scope: String }
                    let name: String, source: String, description: String?, sourceInfo: Info?
                }
                let commands: [Command]
            }
            let id: String, type: String, command: String, success: Bool, data: Payload?
        }
        for line in output.split(whereSeparator: \.isNewline) {
            guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(line.utf8)),
                  reply.id == "aiterm-skills", reply.type == "response", reply.command == "get_commands" else { continue }
            guard reply.success, let payload = reply.data else { return nil }
            var found: [AgentCompletion] = []
            // A skill from a scope this reader does not know is left out; the others stay.
            for item in payload.commands where item.source == "skill" {
                guard item.name.hasPrefix("skill:"), let scope = item.sourceInfo?.scope,
                      ["user", "project"].contains(scope) else { continue }
                found.append(AgentCompletion(name: item.name, kind: .skill, detail: item.description,
                                             source: scope == "project" ? .project : .user))
            }
            return found
        }
        return nil
    }
}
