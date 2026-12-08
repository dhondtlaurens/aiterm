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

    public static let live = NativeSkills { agent, cwd, environment in
        let harness = agent.harness
        guard let arguments = harness.skillListArguments, let executable = HarnessCommandRunner.live.locate(harness.executable),
              let output = try? HarnessCommandRunner.launch(executable, arguments, environment, 5, in: cwd,
                  input: harness.skillListInput.map { Data($0.utf8) }, limit: 4 * 1024 * 1024),
              output.status == 0, !output.timedOut, !output.stdoutTruncated else { return nil }
        return output.stdout
    }

    /// Reads on-disk skills (`SkillCatalog`), then lets the harness's native skill adapter add CLI-discovered skills.
    public func discover(agent: AgentKind, projectPath: String?, home: URL,
                         config: HarnessConfig = HarnessConfig()) -> [AgentCompletion] {
        let disk = SkillCatalog.discover(agent: agent, projectPath: projectPath, home: home, config: config)
        guard let query, let native = agent.harness.nativeSkills else { return disk }
        return native(query, disk, projectPath, home)
    }
}
