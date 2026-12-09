import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite(.blocking) struct WorkerGuardLaunchTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static var probe: URL { root.appendingPathComponent("app/.build/debug/AiTermWorkerGuardProbe") }

    @Test func aRealPushChainsTheProjectsHookAndPreservesExistingGitEnvironment() throws {
        let f = try Fixture()
        let script = """
        #!/bin/sh
        /usr/bin/printf '%s' "$GIT_CONFIG_COUNT" > \(AgentCommand.shellQuote(f.folder.appendingPathComponent("count").path))
        git config --get gc.auto > \(AgentCommand.shellQuote(f.folder.appendingPathComponent("existing").path))
        git push origin HEAD
        """
        let result = try f.run(script)
        #expect(result.status == 0, "\(result.stderr)")
        #expect(try f.git.run(["rev-parse", "refs/heads/feat/pay-1"], in: f.origin) == f.sha)
        #expect(try String(contentsOf: f.folder.appendingPathComponent("count"), encoding: .utf8) == "3")
        #expect(try String(contentsOf: f.folder.appendingPathComponent("existing"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        let line = try String(contentsOf: f.folder.appendingPathComponent("project-input"), encoding: .utf8)
        #expect(line.contains(f.sha) && line.contains("refs/heads/feat/pay-1"))
    }
    @Test(arguments: ["git push --no-verify origin HEAD", "git push --force-with-lease origin HEAD", "git push origin HEAD:main"])
    func theLaunchEnvironmentRefusesBypasses(command: String) throws {
        let f = try Fixture()
        let before = try f.git.run(["for-each-ref", "--format=%(refname) %(objectname)"], in: f.origin)
        let result = try f.run("#!/bin/sh\n" + command + "\n")
        #expect(result.status != 0)
        #expect(try f.git.run(["for-each-ref", "--format=%(refname) %(objectname)"], in: f.origin) == before)
        #expect(!FileManager.default.fileExists(atPath: f.folder.appendingPathComponent("project-input").path))
    }
    @Test func theHostsProtectionAndTheProjectsOwnRefusalBothPreventAPush() throws {
        let protected = try Fixture(protected: true)
        #expect(try protected.run("#!/bin/sh\ngit push origin HEAD\n").status != 0)
        #expect(!FileManager.default.fileExists(atPath: protected.folder.appendingPathComponent("project-input").path))
        let refused = try Fixture(hookExit: 7)
        #expect(try refused.run("#!/bin/sh\ngit push origin HEAD\n").status != 0)
        #expect(FileManager.default.fileExists(atPath: refused.folder.appendingPathComponent("project-input").path))
        #expect(try refused.git.ask(["rev-parse", "--verify", "refs/heads/feat/pay-1"], in: refused.origin, none: [128]) == nil)
    }

    @Test func aStaleLaunchCannotRestoreAuthorityAfterTakeOver() throws {
        let home = try ScratchFolder.make("aiterm-guard-authority-")
        defer { try? FileManager.default.removeItem(at: home) }
        var scope = WorkerGuard.Scope(task: UUID(), worktree: home.path, branch: "task", remote: "origin", allowsPush: true)
        scope.ownership = 1
        _ = try WorkerGuardLaunch.prepare(scope: scope, home: home, executable: Self.probe)
        scope.ownership = 0
        #expect(throws: (any Error).self) { try WorkerGuardLaunch.prepare(scope: scope, home: home, executable: Self.probe) }
        #expect(WorkerGuardLaunch.recordedScope(task: scope.task, home: home)?.ownership == 1)
    }

    @Test(arguments: ["claude", "codex", "agy", "pi"])
    func nestedCLIReceivesWholeArgumentsAndStreams(_ tool: String) throws {
        let f = try Fixture()
        let parent = f.folder.appendingPathComponent("outer-agent")
        let receiver = f.folder.appendingPathComponent("receive")
        let payload = String(repeating: "q'\n ", count: 25_000)
        let argument = f.folder.appendingPathComponent("argument")
        try Data(payload.utf8).write(to: argument)
        let options: [String] = switch tool {
        case "claude": ["--settings", "{\"permissions\":{}}", "--permission-mode", "plan", "--tools", "Read", "--allowedTools", "Read", "--output-format", "stream-json", "-p"]
        case "codex": ["exec", "-s", "read-only"]
        case "agy": ["--sandbox", "--disable-slash-commands", "--output-format", "stream-json", "-p"]
        default: ["-p"]
        }
        let check = """
        #!/usr/bin/python3
        import json, os, sys
        from pathlib import Path
        options = json.loads(Path(__file__).with_name("options").read_text())
        assert sys.argv[-len(options)-2:-2] == options
        assert sys.argv[-2] == Path(__file__).with_name("argument").read_text()
        assert sys.argv[-1] == ""
        assert sys.stdin.buffer.read() == b"stream\\x00input"
        print("output")
        print("diagnostic", file=sys.stderr)
        sys.exit(23)
        """
        try JSONEncoder().encode(options).write(to: f.folder.appendingPathComponent("options"))
        try Data(check.utf8).write(to: receiver)
        let run = "#!/bin/sh\nprintf 'stream\\000input' | " + tool + " " + options.map(AgentCommand.shellQuote).joined(separator: " ")
            + " \"$(cat " + AgentCommand.shellQuote(argument.path) + ")\" ''\n"
        try Data(run.utf8).write(to: parent)
        for file in [receiver, parent] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        // Give the outer CLI and nested receiver separate executables.
        let outer = tool == "pi" ? "codex" : "pi"
        let script = "export AITERM_REAL_" + outer.uppercased() + "=" + AgentCommand.shellQuote(parent.path)
            + " AITERM_REAL_" + tool.uppercased() + "=" + AgentCommand.shellQuote(receiver.path) + "\n" + outer
        let result = try f.run("#!/bin/sh\n" + script + "\n")
        #expect(result.status == 23 && result.stdout.contains("output") && result.stderr.contains("diagnostic"), "\(result.stderr)")
    }

    @Test func workerCommandComposesSessionBundleInsideLaunchScriptWithoutDoubleWrapping() throws {
        let home = try ScratchFolder.make("aiterm-guard-sb-")
        defer { try? FileManager.default.removeItem(at: home) }
        let repo = try GitFixture.withOrigin(branch: "feat/sb-1")
        defer { try? FileManager.default.removeItem(atPath: repo.path) }

        let provider = SessionBundleProvider(prepare: { agent, _ in
            switch agent {
            case .codex:
                return SessionBundle(
                    arguments: ["-c", "hooks.SessionStart=[]"],
                    environment: ["AITERM_SESSION_BUNDLE": "1"],
                    wrapperScript: "/should/not/be/used/codex-launch.sh"
                )
            case .claude:
                return SessionBundle(
                    arguments: ["--plugin-dir", "/sessions/claude-plugin", "--settings", "/sessions/claude-settings.json"],
                    environment: ["AITERM_SESSION_BUNDLE": "1", "AITERM_STATUSLINE_ORIGINAL_FILE": "/sessions/orig.cmd"]
                )
            default:
                return nil
            }
        })

        // Codex worker: inlines `-c` flags inside launch-codex.sh without double-wrapping codex-launch.sh,
        // and bin/codex shim prepends allow_login_shell=false cleanly.
        let codexTask = TaskItem.make(project: UUID(), title: "Codex worker", branch: "feat/sb-1",
                                      worktreePath: repo.path, agent: .codex, model: "gpt-5.6")
        let codexWrapped = try WorkerGuardLaunch.workerCommand(
            task: codexTask, prompt: "Go", resuming: nil, slot: "main", remote: repo.origin,
            home: home, executable: Self.probe, git: GitRunner.hermetic(), sessionBundles: provider
        )
        let codexScriptPath = AiTermPaths.supportDirectory(home: home)
            .appendingPathComponent("workers/\(codexTask.id.uuidString)/main/launch-codex.sh").path
        let codexScript = try String(contentsOfFile: codexScriptPath, encoding: .utf8)
        #expect(codexScript.contains("AITERM_SESSION_BUNDLE=1\nexport AITERM_SESSION_BUNDLE"))
        #expect(!codexScript.contains("codex-launch.sh"))
        #expect(codexScript.contains("codex -c 'hooks.SessionStart=[]'"))

        let fakeCodex = home.appendingPathComponent("real-codex")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$AITERM_SESSION_BUNDLE\"\nprintf '%s\\0' \"$@\"\n".utf8).write(to: fakeCodex)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCodex.path)
        var codexEnv = ProcessRunner.inheritedEnvironment.filter { !$0.key.hasPrefix("GIT_") }
        codexEnv.merge(HermeticGit.environment) { _, own in own }
        codexEnv["AITERM_REAL_CODEX"] = fakeCodex.path
        let codexRun = try ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", codexWrapped],
                                             environment: codexEnv, in: URL(fileURLWithPath: repo.path), timeout: 15)
        #expect(codexRun.status == 0, "\(codexRun.stderr)")
        #expect(codexRun.stdout.hasPrefix("1\n"))
        #expect(codexRun.stdout.contains("-c\0allow_login_shell=false\0"))
        #expect(codexRun.stdout.contains("-c\0hooks.SessionStart=[]\0"))

        // Claude worker: exports both env vars and composes claude-guard + session --plugin-dir.
        let claudeTask = TaskItem.make(project: UUID(), title: "Claude worker", branch: "feat/sb-1",
                                       worktreePath: repo.path, agent: .claude, model: "opus")
        let claudeWrapped = try WorkerGuardLaunch.workerCommand(
            task: claudeTask, prompt: "Go", resuming: nil, slot: "main", remote: repo.origin,
            home: home, executable: Self.probe, git: GitRunner.hermetic(), sessionBundles: provider
        )
        let fakeClaude = home.appendingPathComponent("real-claude")
        try Data("#!/bin/sh\nprintf '%s|%s\\n' \"$AITERM_SESSION_BUNDLE\" \"$AITERM_STATUSLINE_ORIGINAL_FILE\"\nprintf '%s\\0' \"$@\"\n".utf8).write(to: fakeClaude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeClaude.path)
        var claudeEnv = codexEnv
        claudeEnv["AITERM_REAL_CLAUDE"] = fakeClaude.path
        let claudeRun = try ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", claudeWrapped],
                                              environment: claudeEnv, in: URL(fileURLWithPath: repo.path), timeout: 15)
        #expect(claudeRun.status == 0, "\(claudeRun.stderr)")
        #expect(claudeRun.stdout.hasPrefix("1|/sessions/orig.cmd\n"))
        #expect(claudeRun.stdout.contains("--plugin-dir\0"))
        #expect(claudeRun.stdout.contains("claude-guard\0"))
        #expect(claudeRun.stdout.contains("/sessions/claude-plugin\0"))
    }

    @Test func workerGuardInjectsTokenlessWorkerMcpAcrossClaudeCodexAndAgy() throws {
        let home = try ScratchFolder.make("aiterm-guard-worker-mcp-")
        defer { try? FileManager.default.removeItem(at: home) }
        let endpoint = HookEndpoint(socketPath: home.appendingPathComponent("helper/hooks.sock").path)
        let runtime = HookClientRuntime(
            python: URL(fileURLWithPath: "/usr/bin/python3"),
            script: Self.root.appendingPathComponent("daemon/aitermd/hook_client.py")
        )
        let workerMcp = WorkerMcpConfig(endpoint: endpoint, runtime: runtime)
        let scope = WorkerGuard.Scope(task: UUID(), worktree: home.path, branch: "feat/mcp", remote: "origin", allowsPush: true)
        let prepared = try WorkerGuardLaunch.prepare(scope: scope, home: home, executable: Self.probe, workerMcp: workerMcp)

        // Claude: writes 0600 worker-mcp.json with /worker route (no token file) and passes --mcp-config + --allowedTools
        // without --strict-mcp-config so user MCP servers stay intact.
        let claudeMcpFile = prepared.folder.appendingPathComponent("worker-mcp.json")
        #expect(FileManager.default.fileExists(atPath: claudeMcpFile.path))
        let claudeMcpJSON = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: claudeMcpFile))
        let claudeServer = claudeMcpJSON["mcpServers"]?["aiterm_worker"]
        #expect(claudeServer?["type"] == "stdio")
        #expect(claudeServer?["command"] == .string(runtime.python.path))
        let claudeArgs = try #require(claudeServer?["args"]?.arrayValue).compactMap(\.stringValue)
        #expect(claudeArgs.contains("--route") && claudeArgs.contains("/worker"))
        #expect(!claudeArgs.contains("--token-file") && !claudeArgs.contains("--token-file-env"))
        let claudeShim = try String(contentsOf: prepared.folder.appendingPathComponent("bin/claude"), encoding: .utf8)
        #expect(claudeShim.contains("--mcp-config"))
        #expect(claudeShim.contains(claudeMcpFile.path))
        #expect(claudeShim.contains("--allowedTools"))
        #expect(claudeShim.contains("mcp__aiterm_worker__worker_report"))
        #expect(!claudeShim.contains("--strict-mcp-config"))

        // Codex: bin/codex shim prepends allow_login_shell=false and -c mcp_servers.aiterm_worker={...}.
        let codexShim = try String(contentsOf: prepared.folder.appendingPathComponent("bin/codex"), encoding: .utf8)
        #expect(codexShim.contains("allow_login_shell=false"))
        #expect(codexShim.contains("mcp_servers.aiterm_worker="))
        #expect(codexShim.contains("/worker"))
        #expect(codexShim.contains("enabled=true,required=false"))
        #expect(!codexShim.contains("--token-file"))

        // Antigravity: writes plugin.json and mcp_config.json inside agy-policy/.agents/plugins/aiterm-worker/.
        let agyPlugin = prepared.folder.appendingPathComponent("agy-policy/.agents/plugins/aiterm-worker")
        let agyPluginJSON = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: agyPlugin.appendingPathComponent("plugin.json")))
        #expect(agyPluginJSON["name"] == "aiterm-worker")
        let agyMcpJSON = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: agyPlugin.appendingPathComponent("mcp_config.json")))
        let agyServer = agyMcpJSON["mcpServers"]?["aiterm_worker"]
        #expect(agyServer?["command"] == .string(runtime.python.path))
        let agyArgs = try #require(agyServer?["args"]?.arrayValue).compactMap(\.stringValue)
        #expect(agyArgs.contains("/worker") && !agyArgs.contains("--token-file"))
        let agyShim = try String(contentsOf: prepared.folder.appendingPathComponent("bin/agy"), encoding: .utf8)
        #expect(agyShim.contains("--add-dir") && agyShim.contains("agy-policy"))

        // Preparing again without workerMcp removes stale worker MCP files and shim flags cleanly.
        _ = try WorkerGuardLaunch.prepare(scope: scope, home: home, executable: Self.probe, workerMcp: nil)
        #expect(!FileManager.default.fileExists(atPath: claudeMcpFile.path))
        #expect(!FileManager.default.fileExists(atPath: agyPlugin.path))
        let claudeShimWithout = try String(contentsOf: prepared.folder.appendingPathComponent("bin/claude"), encoding: .utf8)
        #expect(!claudeShimWithout.contains("--mcp-config"))
        let codexShimWithout = try String(contentsOf: prepared.folder.appendingPathComponent("bin/codex"), encoding: .utf8)
        #expect(!codexShimWithout.contains("mcp_servers.aiterm_worker"))
    }

    private struct Fixture {
        let folder: URL, config: URL, path: String, origin: String, sha: String
        let git = GitRunner.hermetic()
        let launch: WorkerGuardLaunch.Prepared
        init(protected: Bool = false, hookExit: Int = 0) throws {
            folder = try ScratchFolder.make("aiterm-guard-launch-")
            let repo = try GitFixture.withOrigin(branch: "feat/pay-1")
            path = repo.path; origin = repo.origin; sha = repo.sha
            config = folder.appendingPathComponent("facts.json")
            try JSONEncoder().encode(JSONValue.object(["defaultBranch": "main", "protected": .bool(protected)])).write(to: config)
            let hook = "#!/bin/sh\n/bin/cat > " + AgentCommand.shellQuote(folder.appendingPathComponent("project-input").path) + "\nexit \(hookExit)\n"
            let hookPath = path + "/.git/hooks/pre-push"
            try Data(hook.utf8).write(to: URL(fileURLWithPath: hookPath))
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hookPath)
            launch = try WorkerGuardLaunch.prepare(scope: .init(task: UUID(), worktree: path, branch: "feat/pay-1", remote: origin, allowsPush: true),
                                                   home: folder, executable: WorkerGuardLaunchTests.probe)
        }
        func run(_ script: String) throws -> ProcessOutput {
            let fake = folder.appendingPathComponent("agent.sh")
            try Data(script.utf8).write(to: fake)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
            let command = try launch.wrap(AgentCommand.shellQuote(fake.path), agent: .codex)
            var environment = ProcessRunner.inheritedEnvironment.filter { !$0.key.hasPrefix("GIT_") }
            environment.merge(HermeticGit.environment) { _, own in own }
            environment["AITERM_GUARD_PROBE_FACTS"] = config.path
            return try ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", command], environment: environment,
                                         in: URL(fileURLWithPath: path), timeout: 30)
        }
    }
}
