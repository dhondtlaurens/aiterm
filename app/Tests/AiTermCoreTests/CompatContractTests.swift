import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

/// The app's half of the compatibility check (`scripts/compat-check.sh`, docs/testing.md). The
/// check drives each agent CLI live with what the app would install and launch, and saves what the
/// CLI sent and wrote into `daemon/tests/fixtures/compat/<agent>/`. This suite keeps the check's
/// inputs in step with the app (`compat/launch.json`, `compat/drivers/`), so a flag or hook the app
/// gains is one the next capture exercises, and reads each capture with the app's own readers: the
/// model lists, the headless answers, and every flag the app passes in the CLI's own help. A failure
/// after a new capture means the CLI changed what the app reads; never regenerate a capture to pass.
/// Each test judges one agent's capabilities (`compat/capabilities.json`, `swiftTests`), and runs
/// for the agents `CompatAgent` selects.
@Suite struct CompatContractTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let compat = repo.appendingPathComponent("compat")
    /// Set to 1 to write the templates from the app instead of comparing: a deliberate change only.
    static let recording = ProcessInfo.processInfo.environment["AITERM_RECORD_COMPAT"] == "1"
    /// What stands for a value in a template; the capture fills each in.
    static let endpoint = HookEndpoint(socketPath: "__AITERM_HOOK_SOCKET__"), shim = "__AITERM_SHIM__"
    static let runtime = HookClientRuntime(python: URL(fileURLWithPath: "/__AITERM_PYTHON__"),
                                          script: URL(fileURLWithPath: "/__AITERM_RESOURCE__/daemon/aitermd/hook_client.py"))

    // -- the templates the capture launches and installs from --

    /// Every command line the app runs a CLI with, by agent and use, its variable parts as `{name}`.
    static func launches() -> [String: [String: [String]]] {
        let (model, reasoning) = ("{model}", "{reasoning}")
        func oracle(_ agent: AgentKind) -> [String] {
            let run = OracleLaunch.invocation(OracleSetting(isOn: true, agent: agent, model: model, reasoning: reasoning),
                                                 prompt: "{prompt}", folder: "{folder}", projects: ["{project}"], answerFile: "{answer}")
            return [run.executable] + run.arguments
        }
        let folder = URL(fileURLWithPath: "/{run}")
        var result: [String: [String: [String]]] = [:]
        for agent in AgentKind.allCases {
            let harness = agent.harness
            var uses: [String: [String]] = [
                "task": harness.launchWords(model: model, reasoning: reasoning),
                "resume": harness.resumeWords(conversation: "{conversation}", model: model, reasoning: reasoning),
                "challenge": oracle(agent),
            ]
            if AgentCommand.workerAgents.contains(agent) {
                uses["worker"] = AgentCommand.workerWords(agent: agent, model: model, reasoning: reasoning)
                uses["review"] = AgentCommand.workerWords(agent: agent, model: model, reasoning: reasoning, readOnly: true)
            }
            if harness.supportsOperator {
                uses["operator"] = OperatorLaunch.launchWords(agent: agent, model: model, effort: reasoning, folder: folder)
                uses["operatorResume"] = OperatorLaunch.launchWords(agent: agent, model: model, effort: reasoning, folder: folder, resuming: "{conversation}")
            }
            uses["sessionBundle"] = switch agent {
            case .claude: ["claude", "--plugin-dir", "{plugin}", "--settings", "{settings}"]
            case .codex: ["codex", "-c", "mcp_servers.aiterm_hooks={mcp}"]
            case .agy: ["agy", "--add-dir", "{bundle}", "--settings", "{settings}"]
            case .pi: ["pi", "-e", "{extension}"]
            }
            result[agent.rawValue] = uses
        }
        return result
    }

    static func claudeSettings() throws -> Data {
        try ClaudeSettings.merge(nil, hookCommand: runtime.postCommand(endpoint: endpoint, route: Harness.claude.hookEndpoint), shimPath: shim).0
    }

    static func codexBlock() -> String {
        CodexHookConfig.block(endpoint: endpoint, runtime: runtime) + "\n"
    }

    private static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }

    private static func check(_ name: String, _ expected: Data) throws {
        let url = compat.appendingPathComponent(name)
        if recording {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Atomic: each agent's launch case records the whole file, in parallel, with the same bytes.
            try expected.write(to: url, options: .atomic)
            return
        }
        let found = try Data(contentsOf: url)
        #expect(found == expected, "compat/\(name) differs from what the app builds: run this suite with AITERM_RECORD_COMPAT=1, then capture again (scripts/compat-check.sh)")
    }

    @Test(arguments: CompatAgent.agents())
    func theLaunchTemplatesAreWhatTheAppRuns(_ agent: AgentKind) throws {
        let launches = Self.launches()
        if Self.recording { return try Self.check("launch.json", Self.json(launches)) }
        let found = Self.object(try Data(contentsOf: Self.compat.appendingPathComponent("launch.json")))
        #expect(Set(found.keys) == Set(launches.keys), "compat/launch.json names other agents than the app runs")
        #expect(try Self.json(found[agent.rawValue] ?? [:]) == Self.json(launches[agent.rawValue] ?? [:]),
                "compat/launch.json differs from what the app runs \(agent.rawValue) with: run this suite with AITERM_RECORD_COMPAT=1, then capture again (scripts/compat-check.sh)")
    }

    @Test(.enabled(if: CompatAgent.runs(.claude)))
    func theClaudeDriverTemplateIsWhatTheAppMerges() throws {
        try Self.check("drivers/claude-settings.json", Self.claudeSettings() + Data("\n".utf8))
    }

    @Test(.enabled(if: CompatAgent.runs(.claude)))
    func theClaudeSessionPluginTemplateIsWhatTheAppWrites() throws {
        let hooks = try ClaudeSettings.sessionPluginHooks(
            hookCommand: Self.runtime.postCommand(endpoint: Self.endpoint, route: Harness.claude.hookEndpoint, session: true)
        )
        try Self.check("drivers/claude-session-plugin.json", hooks + Data("\n".utf8))
    }

    @Test(.enabled(if: CompatAgent.runs(.codex)))
    func theCodexDriverTemplateIsWhatTheAppMerges() throws {
        try Self.check("drivers/codex-hooks.toml", Data(Self.codexBlock().utf8))
    }

    @Test(.enabled(if: CompatAgent.runs(.codex)))
    func theCodexSessionFlagsTemplateIsWhatTheAppWrites() throws {
        let flags = CodexHookConfig.sessionFlags(endpoint: Self.endpoint, runtime: Self.runtime)
        try Self.check("drivers/codex-session-flags.json", Self.json(flags))
    }

    /// The `aiterm` named hook as the app merges it, which the capture installs in its scratch workspace.
    @Test(.enabled(if: CompatAgent.runs(.agy)))
    func theAntigravityDriverTemplateIsWhatTheAppMerges() throws {
        let hooks = try JSONSerialization.data(withJSONObject: [AgyHooks.name: AgyHooks.entry(hookCommand: Self.runtime.postCommand(endpoint: Self.endpoint, route: Harness.agy.hookEndpoint, timeout: "1"))],
                                               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try Self.check("drivers/agy-hooks.json", hooks + Data("\n".utf8))
    }

    @Test(.enabled(if: CompatAgent.runs(.agy)))
    func theAntigravitySessionHooksTemplateIsWhatTheAppWrites() throws {
        let hooks = try AgyHooks.sessionHooks(
            hookCommand: Self.runtime.postCommand(endpoint: Self.endpoint, route: Harness.agy.hookEndpoint, timeout: "1", session: true)
        )
        try Self.check("drivers/agy-session-hooks.json", hooks + Data("\n".utf8))
    }

    /// PI loads AiTerm's extension from `~/.pi/agent/extensions/`, where the app installs the bundled
    /// `hooks/pi-aiterm-status.ts` with its socket filled in; the capture installs the same file, the
    /// socket filled in the same way (a JSON string literal), into its scratch agent dir.
    @Test(.enabled(if: CompatAgent.runs(.pi)))
    func thePiDriverInstallsTheExtensionTheCaptureLoads() throws {
        let home = try ScratchFolder.make("aiterm-pi-driver-")
        defer { try? FileManager.default.removeItem(at: home) }
        let hooks = Self.repo.appendingPathComponent("hooks")
        let source = try #require(Harness.pi.bundledResource?.load(fromHooks: hooks), "PI's bundled extension does not load")
        // A socket path that JSON writes the same in Swift and Python, which escape a slash differently.
        try PiDriver(home: home, endpoint: HookEndpoint(socketPath: "hooks.sock"), source: source).install()
        let installed = try String(contentsOf: home.appendingPathComponent(PiDriver.path), encoding: .utf8)
        let captured = try String(contentsOf: hooks.appendingPathComponent("pi-aiterm-status.ts"), encoding: .utf8)
        #expect(captured.components(separatedBy: "__AITERM_HOOK_SOCKET__").count == 2,
                "the capture fills one socket placeholder, __AITERM_HOOK_SOCKET__ (compat_capture.SOCKET_WORD)")
        #expect(captured.components(separatedBy: "__AITERM_SESSION_BUNDLE__").count == 2,
                "the capture fills one session-bundle placeholder, __AITERM_SESSION_BUNDLE__ (compat_capture.SESSION_BUNDLE_WORD)")
        #expect(installed == captured
            .replacingOccurrences(of: "__AITERM_HOOK_SOCKET__", with: "\"hooks.sock\"")
            .replacingOccurrences(of: "__AITERM_SESSION_BUNDLE__", with: "false"),
                "the extension the app installs is not the one the capture loads")
        let sessionRendered = PiDriver.render(source: source, endpoint: HookEndpoint(socketPath: "hooks.sock"), sessionBundle: true)
        #expect(sessionRendered == captured
            .replacingOccurrences(of: "__AITERM_HOOK_SOCKET__", with: "\"hooks.sock\"")
            .replacingOccurrences(of: "__AITERM_SESSION_BUNDLE__", with: "true"),
                "the per-session extension the app renders is not the one the capture loads")
    }

    @Test(.enabled(if: CompatAgent.runs(.claude)))
    func theClaudeOperatorGateTemplateIsWhatTheAppWrites() throws {
        let token = URL(fileURLWithPath: "/__AITERM_OPERATOR_TOKEN__")
        let gate = try OperatorLaunch.gateSettings(for: .claude, endpoint: Self.endpoint, runtime: Self.runtime, tokenFile: token)
        try Self.check("drivers/claude-operator-gate.json", Self.json(Self.object(Data(gate.utf8))))
    }

    @Test(.enabled(if: CompatAgent.runs(.claude)))
    func theClaudeOperatorMcpTemplateIsWhatTheAppWrites() throws {
        let token = URL(fileURLWithPath: "/__AITERM_OPERATOR_TOKEN__")
        let mcp = try OperatorLaunch.mcpConfig(endpoint: Self.endpoint, runtime: Self.runtime, tokenFile: token)
        try Self.check("drivers/claude-operator-mcp.json", Self.json(Self.object(Data(mcp.utf8))))
    }

    @Test(.enabled(if: CompatAgent.runs(.codex)))
    func theCodexOperatorFlagsTemplateIsWhatTheAppWrites() throws {
        let token = URL(fileURLWithPath: "/__AITERM_OPERATOR_TOKEN__")
        let flags = CodexHookConfig.operatorFlags(
            endpoint: Self.endpoint,
            runtime: Self.runtime,
            credentialFile: token,
            physicalFolder: "/{run}",
            brief: "{brief}",
            includeSessionTelemetry: false
        )
        try Self.check("drivers/codex-operator-flags.json", Self.json(flags))
    }

    @Test(arguments: CompatAgent.agents([.claude, .codex, .agy]))
    func workerGuardInjectsWorkerMcpTemplates(_ agent: AgentKind) throws {
        let home = try ScratchFolder.make("aiterm-compat-worker-mcp-")
        defer { try? FileManager.default.removeItem(at: home) }
        let workerMcp = WorkerMcpConfig(endpoint: Self.endpoint, runtime: Self.runtime)
        let prepared = try WorkerGuardLaunch.prepare(
            scope: .init(task: UUID(), worktree: home.path, branch: "task", remote: "", allowsPush: false),
            home: home, executable: URL(fileURLWithPath: "/usr/bin/false"), workerMcp: workerMcp
        )
        switch agent {
        case .claude:
            let data = try Data(contentsOf: prepared.folder.appendingPathComponent("worker-mcp.json"))
            try Self.check("drivers/worker-mcp.json", Self.json(Self.object(data)))
        case .agy:
            let data = try Data(contentsOf: prepared.folder.appendingPathComponent("agy-policy/.agents/plugins/aiterm-worker/mcp_config.json"))
            try Self.check("drivers/agy-worker-mcp.json", Self.json(Self.object(data)))
        case .codex:
            let flags = CodexHookConfig.workerMcpFlag(endpoint: Self.endpoint, runtime: Self.runtime)
            try Self.check("drivers/codex-worker-mcp.json", Self.json(flags))
        case .pi:
            break
        }
    }

    @Test(.enabled(if: CompatAgent.runs(.agy)))
    func antigravityWorkersLaunchWithTheQuestionDenial() throws {
        let home = try ScratchFolder.make("aiterm-agy-question-")
        defer { try? FileManager.default.removeItem(at: home) }
        let prepared = try WorkerGuardLaunch.prepare(scope: .init(task: UUID(), worktree: home.path, branch: "task",
                                                                  remote: "", allowsPush: false),
                                                     home: home, executable: URL(fileURLWithPath: "/usr/bin/false"))
        let directory = prepared.folder.appendingPathComponent("agy-policy")
        let shim = try String(contentsOf: prepared.folder.appendingPathComponent("bin/agy"), encoding: .utf8)
        #expect(shim.contains("--add-dir " + AgentCommand.shellQuote(directory.path)))
        let hook = try Data(contentsOf: directory.appendingPathComponent(".agents/hooks.json"))
        let template = try Data(contentsOf: Self.compat.appendingPathComponent("drivers/agy-worker-hooks.json"))
        #expect(try Self.json(Self.object(hook)) == Self.json(Self.object(template)))
    }

    // -- the captures, read as the app reads the CLI --

    static let captures = repo.appendingPathComponent("daemon/tests/fixtures/compat")

    static func captured(_ agent: AgentKind, _ path: String) throws -> Data {
        let url = captures.appendingPathComponent(agent.rawValue).appendingPathComponent(path)
        guard let data = FileManager.default.contents(atPath: url.path) else {
            Issue.record("no \(path) in the \(agent.rawValue) capture: run scripts/compat-check.sh --agents \(agent.rawValue)")
            throw CancellationError()
        }
        return data
    }

    static func text(_ agent: AgentKind, _ path: String) throws -> String { String(decoding: try captured(agent, path), as: UTF8.self) }

    static func object(_ data: Data) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:] }

    /// What the capture's own model is, as the capture note names it.
    static func capturedModel(_ agent: AgentKind) throws -> String { try object(captured(agent, "capture.json"))["model"] as? String ?? "" }

    @Test(arguments: CompatAgent.agents([.agy, .pi]))
    func nativeSkillQueriesMatchTheCapturedTerminalCatalogues(_ agent: AgentKind) throws {
        struct Probe: Decodable { let arguments: [String], request: String? }
        let probe = try JSONDecoder().decode(Probe.self, from: Self.captured(agent, "skills/probe.json"))
        #expect(agent.harness.skillListArguments == probe.arguments)
        let output = try Self.text(agent, "skills/commands.jsonl")
        let reader = NativeSkills { _, _, _ in output }
        let home = try ScratchFolder.make()
        if agent == .agy {
            #expect(reader.discover(agent: .agy, projectPath: nil, home: home).map(\.name) == ["fixture-pack:fixture-check"])
            return
        }
        #expect(probe.request == agent.harness.skillListInput)
        let project = try ScratchFolder.make()
        #expect(reader.discover(agent: .pi, projectPath: project.path, home: home).map(\.name) == ["skill:fixture-check"])
    }

    @Test(.enabled(if: CompatAgent.runs(.claude)))
    func claudesCatalogueReadsAsItsOwnModelsAndEfforts() throws {
        let folder = Self.captures.appendingPathComponent("claude/model-catalog")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("-cc.json") }
        try #require(names.count == 1, "the capture holds no single Claude Code model catalogue: \(names)")
        let data = try Data(contentsOf: folder.appendingPathComponent(names[0]))
        // The catalogue's own ids and published efforts, read without the app's reader.
        let raw = ((Self.object(data)["catalog"] as? [String: Any])?["config"] as? [String: Any])?["models"] as? [[String: Any]] ?? []
        let expected = raw.compactMap { entry -> (String, [String])? in
            guard let id = entry["id"] as? String else { return nil }
            let thinking = entry["thinking"] as? [String: Any]
            let efforts = (thinking?["type"] as? String) == "effort"
                ? (thinking?["effort_options"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } : []
            return (id, efforts)
        }
        try #require(!expected.isEmpty, "the catalogue lists no models where the app looks: catalog.config.models")
        let read = ModelFiles.claudeModels(catalogJSON: data, settingsJSON: nil, claudeJSON: nil)
        #expect(read.map(\.id) == expected.map(\.0))
        #expect(read.map(\.efforts) == expected.map(\.1))
        #expect(read.map(\.id) != ModelFiles.claudeAliases, "the catalogue read as the fallback aliases")
        #expect(expected.contains { !$0.1.isEmpty }, "no model publishes efforts in the catalogue")
        let model = try Self.capturedModel(.claude)
        #expect(read.contains { $0.id.contains(model) }, "the catalogue lacks the model the capture ran")
    }

    /// The extra options Claude Code keeps in `.claude.json` (`additionalModelOptionsCache`, its
    /// 1M-context variants) join the catalogue's models, each under its own id and label. The list may be
    /// empty, as it is since 2.1.357, whose catalogue has every model; a missing one means it moved.
    @Test(.enabled(if: CompatAgent.runs(.claude)))
    func claudesStateAddsItsExtraModelOptions() throws {
        let state = try Self.captured(.claude, "claude-state.json")
        let cached = try #require(Self.object(state)["additionalModelOptionsCache"] as? [[String: Any]],
                                  "claude-state.json holds no additionalModelOptionsCache where the app looks")
        let options = cached.compactMap { option in (option["value"] as? String).map { ($0, option["label"] as? String) } }
        #expect(options.count == cached.count, "an extra option no longer names its model in `value`")
        let folder = Self.captures.appendingPathComponent("claude/model-catalog")
        let catalogue = try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix("-cc.json") }
            .map { try Data(contentsOf: folder.appendingPathComponent($0)) }
        let read = ModelFiles.claudeModels(catalogJSON: catalogue, settingsJSON: nil, claudeJSON: state)
        for (id, label) in options {
            let model = read.first { $0.id == id }
            #expect(model != nil, "the extra option \(id) does not read as a model")
            #expect(model?.label == label ?? id)
        }
    }

    @Test(.enabled(if: CompatAgent.runs(.codex)))
    func codexsModelCacheReadsAsItsOwnModelsAndEfforts() throws {
        let data = try Self.captured(.codex, "models_cache.json")
        let raw = Self.object(data)["models"] as? [[String: Any]] ?? []
        let expected = raw.compactMap { entry -> (String, [String])? in
            guard let slug = entry["slug"] as? String, (entry["visibility"] as? String) != "hide" else { return nil }
            return (slug, (entry["supported_reasoning_levels"] as? [[String: Any]] ?? []).compactMap { $0["effort"] as? String })
        }
        try #require(!expected.isEmpty, "models_cache.json lists no visible models where the app looks")
        let read = ModelFiles.codexModels(modelsCacheJSON: data)
        #expect(read.map(\.id) == expected.map(\.0))
        #expect(read.map(\.efforts) == expected.map(\.1), "a model no longer publishes its reasoning levels")
        #expect(read.map(\.id).contains(try Self.capturedModel(.codex)))
    }

    @Test(.enabled(if: CompatAgent.runs(.pi)))
    func pisModelListReadsAsEveryRow() throws {
        let output = try Self.text(.pi, "list-models.txt")
        let rows = output.split(whereSeparator: \.isNewline).dropFirst().filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let read = try PiModelCatalog.parse(output)
        #expect(read.count == rows.count)
        #expect(read.map(\.id).contains(try Self.capturedModel(.pi)))
    }

    @Test(.enabled(if: CompatAgent.runs(.agy)))
    func antigravitysModelListReadsAsEveryRow() throws {
        let output = try Self.text(.agy, "list-models.txt")
        let rows = output.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let read = try AgyModelCatalog.parse(output)
        // Each row is one model at one effort, folded into its model's levels.
        let ids = read.flatMap { model in model.efforts.isEmpty ? [model.id] : model.efforts.map { AgyModelCatalog.cliModel(model.id, reasoning: $0) } }
        #expect(ids.count == rows.count)
        #expect(Set(read.map(\.id)).count == read.count, "two of Antigravity's models read as one id: \(read.map(\.id))")
        let captured = try Self.object(Self.captured(.agy, "capture.json"))
        #expect(ids.contains(AgyModelCatalog.cliModel(captured["model"] as? String ?? "", reasoning: captured["reasoning"] as? String)))
    }

    private static func ran(_ stdout: String) -> ProcessOutput { ProcessOutput(status: 0, stdout: stdout, stderr: "", timedOut: false) }

    /// Each agent's headless answer as the capture saved it, and the file the app reads it from.
    static let headless: [AgentKind: (output: String, answer: String?, how: String)] = [
        .claude: ("headless/challenge.json", nil, "Claude's -p --output-format json answer"),
        .codex: ("headless/challenge.jsonl", "codex/headless/challenge-answer.txt", "codex exec's -o answer"),
        .pi: ("headless/challenge.txt", nil, "PI's -p answer"),
        .agy: ("headless/challenge.json", nil, "Antigravity's -p --output-format json answer"),
    ]

    @Test(arguments: CompatAgent.agents())
    func eachHeadlessAnswerReadsAsTheAppReadsIt(_ agent: AgentKind) throws {
        let saved = try #require(Self.headless[agent])
        let answer = saved.answer.map { Self.captures.appendingPathComponent($0).path }
        let read = OracleLaunch.critique(agent, output: Self.ran(try Self.text(agent, saved.output)), answerFile: answer)
        #expect(read?.contains("OK") == true, "\(saved.how) no longer reads: \(String(describing: read))")
    }

    /// Every option the app passes `agent`, from its templates: a word that starts with a dash, but
    /// not `--` alone, which ends PI's options.
    static func flags(_ agent: AgentKind) -> Set<String> {
        Set((launches()[agent.rawValue] ?? [:]).values.joined().filter { $0.hasPrefix("-") && $0 != "--" && !$0.contains("{") })
    }

    @Test(arguments: CompatAgent.agents())
    func everyFlagTheAppPassesIsOneTheCLIKnows(_ agent: AgentKind) throws {
        let help = try Self.text(agent, "help.txt")
        // Flags --help leaves out are proved by a headless run instead: its answer carries the marker
        // the flag's file asked for.
        let probesFile = Self.captures.appendingPathComponent("\(agent.rawValue)/probes.json").path
        let probes = FileManager.default.contents(atPath: probesFile).map(Self.object) ?? [:]
        for flag in Self.flags(agent).sorted() {
            let listed = help.range(of: "(^|[\\s,\\[])\(NSRegularExpression.escapedPattern(for: flag))([\\s,=\\]]|$)",
                                    options: .regularExpression) != nil
            let probe = probes[flag] as? [String: Any]
            let proved = probe.map { (($0["answer"] as? String) ?? "").contains(($0["marker"] as? String) ?? "\u{0}") } ?? false
            #expect(listed || proved, "\(agent.rawValue) no longer knows \(flag): it is not in its --help, and no probe proved it")
        }
    }
}
