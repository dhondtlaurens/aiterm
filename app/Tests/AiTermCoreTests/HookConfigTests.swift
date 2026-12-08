import Testing
import Foundation
@testable import AiTermTestSupport
@testable import AiTermCore

@Suite(.blocking) struct HookConfigTests {
    let emdashSettings = """
    {"statusLine": {"type": "command", "command": "/Users/me/.claude/statusline/statusline.py", "padding": 1},
     "hooks": {"Stop": [{"matcher": "", "hooks": [{"type": "command", "command": "/Users/me/.emdash/hook.sh", "_emdash": true}]}]},
     "model": "opus"}
    """

    @Test func testClaudeMergeKeepsForeignEntriesWrapsStatusLineAndIsIdempotent() throws {
        let url = HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude")
        let (once, original) = try ClaudeSettings.merge(Data(emdashSettings.utf8), hookCommand: url, shimPath: "/Applications/AiTerm.app/shim.sh")
        let obj = try JSONSerialization.jsonObject(with: once) as! [String: Any]
        let hooks = obj["hooks"] as! [String: [[String: Any]]]
        #expect(hooks["Stop"]!.count == 2, "Emdash entry kept, ours added")
        #expect(Set(hooks.keys) == ["SessionStart", "UserPromptSubmit", "SubagentStart", "SubagentStop", "Stop", "StopFailure",
                                    "Notification", "PermissionRequest"])
        #expect(hooks.filter { $0.key != "SubagentStop" }.values.allSatisfy { $0.allSatisfy { entry in
            (entry["hooks"] as! [[String: Any]]).allSatisfy { $0["_aiterm"] == nil || $0["async"] as? Bool == true }
        } }, "every other AiTerm hook is telemetry, so none may hold the agent up")
        let subagentStop = (hooks["SubagentStop"]![0]["hooks"] as! [[String: Any]])[0]
        #expect(subagentStop["_aiterm"] as? Bool == true && subagentStop["async"] == nil,
                "Claude Code writes a SubagentStop's result into the child's transcript only for a hook it waits on")
        #expect(subagentStop["command"] as? String == url + " >/dev/null 2>&1; printf '{}'",
                "a hook Claude waits on answers {} and exits 0 when AiTerm is closed, never a hook error")
        let notification = (hooks["Notification"]![0]["hooks"] as! [[String: Any]])[0]
        #expect(notification["command"] as? String == url)
        #expect(notification["type"] as? String == "command")
        #expect((obj["statusLine"] as! [String: Any])["command"] as? String == "/Applications/AiTerm.app/shim.sh")
        #expect((obj["statusLine"] as! [String: Any])["padding"] as? Int == 1)
        #expect(original?["command"] as? String == "/Users/me/.claude/statusline/statusline.py")
        #expect(obj["model"] as? String == "opus")
        let (twice, originalAgain) = try ClaudeSettings.merge(once, hookCommand: url, shimPath: "/Applications/AiTerm.app/shim.sh")
        #expect(try JSONSerialization.jsonObject(with: twice) as! NSDictionary == obj as NSDictionary)
        #expect(originalAgain == nil, "shim already installed: nothing to save")
    }

    /// No file (`nil`) and an empty one (as opposed to a malformed one) both merge from an empty
    /// object: every event AiTerm manages, and no original status line to keep.
    @Test(arguments: [nil, Data()] as [Data?])
    func testClaudeMergeFromNoOrEmptySettingsStartsEmpty(_ settings: Data?) throws {
        let (data, original) = try ClaudeSettings.merge(settings, hookCommand: "u", shimPath: "s")
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect((obj["hooks"] as! [String: Any]).count == 8)
        #expect(ClaudeSettings.events.count == 8)
        #expect(original == nil)
    }

    @Test func testTelemetryReinstallPreservesACustomDisplayButDoesNotReviveARemovedOne() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-home-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"statusLine":{"type":"command","command":"my-statusline"}}"#.utf8).write(to: settings)
        let shim = "/Applications/AiTerm.app/claude-statusline-shim.sh"
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).install()
        let command = AiTermPaths.statusLineOriginalURL(home: home, agent: .claude)
        #expect(try String(contentsOf: command, encoding: .utf8) == "my-statusline", "the shim reads the command as plain text")
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).install()
        #expect(try String(contentsOf: command, encoding: .utf8) == "my-statusline")
        try Data("{}".utf8).write(to: settings)
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).install()
        #expect(!FileManager.default.fileExists(atPath: command.path))
        #expect(ClaudeSettings.statusLineIsInstalled(try Data(contentsOf: settings), shimPath: shim, isRunnable: { _ in true }))
    }

    @Test(arguments: ["/missing/python", "/bin/false"]) func anUnusableClientRuntimeCannotInstallHooks(python: String) throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let runtime = HookClientRuntime(python: URL(fileURLWithPath: python), script: HookClientRuntime.fixture.script)
        let driver = ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: runtime)
        #expect(throws: HarnessServiceError.self) { try driver.install() }
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path))
    }

    /// Every telemetry event now uses the same protected command transport.
    @Test func claudesEventsUsePrivateSocketCommands() throws {
        let url = HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude")
        let (data, _) = try ClaudeSettings.merge(nil, hookCommand: url, shimPath: "s")
        let hooks = (try JSONSerialization.jsonObject(with: data) as! [String: Any])["hooks"] as! [String: [[String: Any]]]
        let start = try #require((hooks["SessionStart"]?.first?["hooks"] as? [[String: Any]])?.first)
        #expect(start["type"] as? String == "command")
        let command = try #require(start["command"] as? String)
        #expect(command == url)
        #expect(command.contains(HookEndpoint.fixture.socketPath))
        #expect(start["async"] as? Bool == true && start["_aiterm"] as? Bool == true)
        for (event, entries) in hooks where event != "SessionStart" {
            let hook = try #require((entries.first?["hooks"] as? [[String: Any]])?.first)
            let expected = event == "SubagentStop" ? url + " >/dev/null 2>&1; printf '{}'" : url
            #expect(hook["type"] as? String == "command" && hook["command"] as? String == expected, "\(event)")
        }
    }

    /// An install from before, its `SessionStart` an http hook Claude never posts, is outdated until
    /// Repair writes the command in its place, once, beside a foreign hook that stays.
    @Test func anHTTPSessionStartFromBeforeIsRepairedIntoTheCommand() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).install()
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        var hooks = obj["hooks"] as! [String: [[String: Any]]]
        let old: [String: Any] = ["_aiterm": true, "type": "http", "url": "http://127.0.0.1:47821/hook/claude",
                                  "headers": ["X-AiTerm-Hook": "1"], "timeout": 3, "async": true]
        let foreign: [String: Any] = ["type": "command", "command": "emdash-start"]
        hooks["SessionStart"] = [["matcher": "", "hooks": [old]], ["matcher": "", "hooks": [foreign]]]
        obj["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: obj).write(to: settings)
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).state == .outdated)
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).install()
        let repaired = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        let starts = ((repaired["hooks"] as! [String: [[String: Any]]])["SessionStart"]!).flatMap { $0["hooks"] as! [[String: Any]] }
        #expect(starts.filter { $0["_aiterm"] as? Bool == true }.map { $0["type"] as? String } == ["command"])
        #expect(starts.contains { $0["command"] as? String == "emdash-start" })
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).state == .current)
    }

    /// A tool that re-saves `settings.json` through its own schema drops the `_aiterm` marker, and an http hook's
    /// `async`. The copies it leaves are still AiTerm's: the probe calls the file outdated rather than missing, and a
    /// repair folds them into one current hook per event, including an event AiTerm no longer manages, instead of
    /// adding one more beside them each time. Hooks that only look alike stay.
    @Test func hooksStrippedOfTheirMarkerAreStillOursAndARepairFoldsThem() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        let url = "http://127.0.0.1:47821/hook/claude"
        let curl = "curl -s -m 2 -X POST -H 'Content-Type: application/json' -H 'X-AiTerm-Hook: 1' -H 'Expect:' --data-binary @- " + url
        let strippedHTTP: [String: Any] = ["type": "http", "url": url, "headers": ["X-AiTerm-Hook": "1"], "timeout": 3]
        let strippedCommand: [String: Any] = ["type": "command", "command": curl, "timeout": 3, "async": true]
        let lookalikeHeader: [String: Any] = ["type": "http", "url": url, "headers": ["X-AIterm-Hook": "foreign"]]
        let lookalikeURL: [String: Any] = ["type": "http", "url": "https://example.com/hook/claude", "headers": ["X-AiTerm-Hook": "1"]]
        func entries(_ hook: [String: Any], _ count: Int) -> [[String: Any]] { Array(repeating: ["matcher": "", "hooks": [hook]], count: count) }
        let hooks: [String: Any] = [
            "Stop": entries(strippedHTTP, 3) + [["matcher": "", "hooks": [strippedHTTP, lookalikeHeader]]],
            "SessionStart": entries(strippedHTTP, 2) + entries(strippedCommand, 1),
            "PostModelSwitch": entries(strippedHTTP, 2),
            "Notification": entries(lookalikeURL, 1),
        ]
        try JSONSerialization.data(withJSONObject: ["hooks": hooks]).write(to: settings)
        let driver = ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture)
        #expect(driver.state == .outdated, "the stripped copies are AiTerm's, so the hooks are outdated, not missing")

        try driver.install()
        let repaired = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        let byEvent = repaired["hooks"] as! [String: [[String: Any]]]
        func installed(_ event: String) -> [[String: Any]] { (byEvent[event] ?? []).flatMap { $0["hooks"] as! [[String: Any]] } }
        for event in ClaudeSettings.events {
            #expect(installed(event).filter(ClaudeSettings.isOurHook).count == 1, "one AiTerm hook for \(event)")
        }
        #expect(installed("Stop").count == 2 && installed("Stop").contains { ($0 as NSDictionary) == (lookalikeHeader as NSDictionary) })
        #expect(installed("SessionStart").map { $0["type"] as? String } == ["command"])
        #expect(byEvent["PostModelSwitch"] == nil, "an event AiTerm no longer manages keeps nothing of AiTerm's")
        #expect(installed("Notification").contains { ($0 as NSDictionary) == (lookalikeURL as NSDictionary) })
        #expect(driver.state == .current)
    }

    @Test func testCodexMergeAppendsOnceAndReplacesOwnBlock() {
        let base = "model = \"gpt-5.6\"\n\n[[hooks.SessionStart]]\nmatcher = \"^startup$\"\n[[hooks.SessionStart.hooks]]\ntype = \"command\"\ncommand = 'python3 ~/.codex/hooks/emdash.py'\n"
        let once = CodexHookConfig.merge(base, endpoint: .fixture, runtime: .fixture)
        #expect(once.hasPrefix(base))
        #expect(once.components(separatedBy: "# >>> aiterm hooks >>>").count == 2)
        #expect(once.contains("[[hooks.PermissionRequest]]") && once.contains("/hook/codex"))
        #expect(once.contains("[[hooks.SubagentStart]]") && once.contains("[[hooks.SubagentStop]]"))
        #expect(once.contains(HookClientRuntime.fixture.hookCommand.path))
        #expect(once.contains("env_vars = [\"ITERM_SESSION_ID\"]"))
        #expect(once.contains("[mcp_servers.aiterm_hooks]"))
        #expect(once.contains(HookEndpoint.fixture.socketPath) && once.contains("\"/mcp\""))
        #expect(once.contains("command = ") && once.contains("args = "))
        let stop = once.components(separatedBy: "[[hooks.Stop]]")[1]
        #expect(stop.contains("type = \"mcp_tool\""))
        #expect(stop.contains("tool = \"post_codex_hook\""))
        #expect(stop.contains("hook_event_name = \"${hook_event_name}\""))
        let twice = CodexHookConfig.merge(once, endpoint: HookEndpoint(socketPath: "/tmp/alternate-9999/helper/hooks.sock"), runtime: .fixture)
        #expect(twice.components(separatedBy: "# >>> aiterm hooks >>>").count == 2)
        #expect(twice.contains("/tmp/alternate-9999/helper/hooks.sock") && !twice.contains(HookEndpoint.fixture.socketPath))
        #expect(twice.contains("emdash.py"))
    }


    @Test func claudeRepairReplacesStaleAndDuplicateHooksButKeepsMixedForeignHooks() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).install()
        var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        var hooks = obj["hooks"] as! [String: [[String: Any]]]
        let current = hooks["Stop"]![0]
        let stale: [String: Any] = ["_aiterm": true, "type": "http", "url": "http://127.0.0.1:1/hook/claude", "async": false]
        let foreign: [String: Any] = ["type": "command", "command": "keep-me"]
        hooks["Stop"] = [current, ["matcher": "Bash", "hooks": [stale, foreign]], current]
        obj["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: obj).write(to: settings)
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).state != .current)
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).install()
        let repaired = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        let stops = (repaired["hooks"] as! [String: [[String: Any]]])["Stop"]!
        let owned = stops.flatMap { $0["hooks"] as! [[String: Any]] }.filter { $0["_aiterm"] as? Bool == true }
        #expect(owned.count == 1)
        #expect(owned.first?["command"] as? String == HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude"))
        #expect(owned.first?["async"] as? Bool == true)
        let mixed = try #require(stops.first { $0["matcher"] as? String == "Bash" })
        #expect((mixed["hooks"] as! [[String: Any]]) as NSArray == [foreign] as NSArray)
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: "s", runtime: .fixture).state == .current)
    }

    /// Codex writes its approval records before the file's trailing comment, AiTerm's end marker.
    /// A repair keeps the record, moved out of the span ahead of the new block, byte for byte.
    @Test func anApprovalRecordBetweenTheMarkersSurvivesARepair() throws {
        let input = """
        # >>> aiterm hooks >>>
        [mcp_servers.aiterm_hooks]
        url = "http://127.0.0.1:1/mcp"
        [hooks.state."config:session_start:0:1"]
        trusted_hash = "sha256:keep-me"
        [[hooks.Stop]]
        [[hooks.Stop.hooks]]
        type = "mcp_tool"
        server = "aiterm_hooks"
        tool = "post_codex_hook"
        # <<< aiterm hooks <<<
        """
        let record = "[hooks.state.\"config:session_start:0:1\"]\ntrusted_hash = \"sha256:keep-me\"\n"
        let result = CodexHookConfig.merge(input, endpoint: .fixture, runtime: .fixture)
        #expect(result.contains(record))
        #expect(result.hasSuffix(record + "\n" + CodexHookConfig.block(endpoint: .fixture, runtime: .fixture) + "\n"))
        #expect(result.components(separatedBy: "[[hooks.Stop]]").count - 1 == 1)
        #expect(CodexHookConfig.merge(result, endpoint: .fixture, runtime: .fixture) == result)
    }

    @Test func codexRepairRemovesDuplicateBlocksAndHooksWithMissingMarkers() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".codex/config.toml")
        let block = CodexHookConfig.merge(nil, endpoint: .fixture, runtime: .fixture)
        for input in [block + block, block.replacingOccurrences(of: CodexHookConfig.end, with: "")] {
            try input.write(to: config, atomically: true, encoding: .utf8)
            #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).state != .current)
            try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install()
            let result = try String(contentsOf: config, encoding: .utf8)
            #expect(result.components(separatedBy: "[[hooks.SessionStart]]").count - 1 == 1)
            #expect(result.components(separatedBy: "[[hooks.Stop]]").count - 1 == 1)
            #expect(result.components(separatedBy: "[mcp_servers.aiterm_hooks]").count - 1 == 1)
            #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).state == .current)
        }
    }

    @Test func codexRepairDoesNotInterpretStringsOrCommentsAsOwnedHooks() {
        let foreign = """
        description = '''
        # >>> aiterm hooks >>>
        [[hooks.Stop.hooks]]
        type = "mcp_tool"
        server = "aiterm_hooks"
        tool = "post_codex_hook"
        # <<< aiterm hooks <<<
        '''
        [[hooks.Stop]]
        [[hooks.Stop.hooks]]
        type = "command"
        command = 'echo aiterm'
        # command = 'curl -H "X-AiTerm-Hook: 1" http://127.0.0.1:47821/hook/codex'
        [profiles.keep]
        model = "keep-me"
        """ + "\n"
        let result = CodexHookConfig.merge(foreign, endpoint: .fixture, runtime: .fixture)
        #expect(result.hasPrefix(foreign))
        #expect(CodexHookConfig.merge(result, endpoint: .fixture, runtime: .fixture) == result)
    }

    @Test func codexRepairAcceptsCRLFAndMultilineStringsEndingInQuotes() {
        let block = CodexHookConfig.merge(nil, endpoint: HookEndpoint(socketPath: "/tmp/alternate-1/helper/hooks.sock"), runtime: .fixture)
        for input in [block.replacingOccurrences(of: "\n", with: "\r\n"),
                      "description = \"\"\"hello\"\"\"\"\n" + block] {
            let result = CodexHookConfig.merge(input, endpoint: .fixture, runtime: .fixture)
            #expect(!result.contains(":1/mcp"))
            #expect(result.components(separatedBy: "[[hooks.Stop]]").count - 1 == 1)
            #expect(CodexHookConfig.merge(result, endpoint: .fixture, runtime: .fixture) == result)
        }
    }

    /// The rebuild keeps a CRLF file's own line ending on its last line: no bare `\n` after it, and one added in the
    /// file's own ending where the last line had none.
    @Test(arguments: [("model = \"gpt-5.6\"\r\n", "model = \"gpt-5.6\"\r\n"),
                      ("a = 1\r\nb = 2", "a = 1\r\nb = 2\r\n"),
                      ("a = 1\nb = 2", "a = 1\nb = 2\n")])
    func aRebuildKeepsTheFilesOwnLineEndingOnItsLastLine(input: String, kept: String) {
        let block = CodexHookConfig.block(endpoint: .fixture, runtime: .fixture)
        #expect(CodexHookConfig.merge(input, endpoint: .fixture, runtime: .fixture) == kept + "\n" + block + "\n")
    }

    /// Codex adds a table at the end of the file, before its trailing comment, which is AiTerm's end
    /// marker: a server added with `codex mcp add` lands between the markers and is the person's.
    @Test func aServerAddedBetweenTheMarkersIsKeptAndTheBlockIsStillReplacedOnce() {
        let server = "[mcp_servers.other]\nurl = \"http://127.0.0.1:1/other\"\n"
        let installed = CodexHookConfig.merge("model = \"gpt-5.6\"\n", endpoint: HookEndpoint(socketPath: "/tmp/alternate-1/helper/hooks.sock"), runtime: .fixture)
        let input = installed.replacingOccurrences(of: CodexHookConfig.end, with: server + CodexHookConfig.end)
        let result = CodexHookConfig.merge(input, endpoint: .fixture, runtime: .fixture)
        #expect(result.contains(server))
        #expect(result.components(separatedBy: CodexHookConfig.begin).count - 1 == 1)
        #expect(result.components(separatedBy: "[mcp_servers.aiterm_hooks]").count - 1 == 1)
        #expect(result.components(separatedBy: "[[hooks.Stop]]").count - 1 == 1)
        #expect(!result.contains(":1/mcp"))
        #expect(CodexHookConfig.merge(result, endpoint: .fixture, runtime: .fixture) == result)
    }

    @Test func aStaleBlockIsReplacedInPlace() throws {
        let current = CodexHookConfig.block(endpoint: HookEndpoint(socketPath: "/tmp/alternate-1/helper/hooks.sock"), runtime: .fixture)
        let start = try #require(current.range(of: "[[hooks.SubagentStart]]")).lowerBound
        let next = try #require(current.range(of: "[[hooks.SubagentStop]]")).lowerBound
        var stale = current
        stale.removeSubrange(start..<next)
        let before = "model = \"gpt-5.6\"\n\n", after = "\n[profiles.fast]\nmodel = \"gpt-5.6-mini\"\n"
        let result = CodexHookConfig.merge(before + stale + after, endpoint: .fixture, runtime: .fixture)
        #expect(result == before + CodexHookConfig.block(endpoint: .fixture, runtime: .fixture) + after)
    }

    // MARK: - An unreadable/non-object settings.json must never be silently replaced

    @Test func testClaudeMergeThrowsOnUnparsableSettingsInsteadOfReplacingIt() {
        let malformedError = #expect(throws: (any Error).self) {
            _ = try ClaudeSettings.merge(Data("{nope".utf8), hookCommand: "u", shimPath: "s")
        }
        #expect(malformedError as? ClaudeSettings.Unmergeable == ClaudeSettings.Unmergeable(reason: "is not a JSON object"),
                "malformed JSON must raise a typed error, not fall back to an empty object")

        let nonObjectError = #expect(throws: (any Error).self) {
            _ = try ClaudeSettings.merge(Data("[]".utf8), hookCommand: "u", shimPath: "s")
        }
        #expect(nonObjectError as? ClaudeSettings.Unmergeable == ClaudeSettings.Unmergeable(reason: "is not a JSON object"),
                "a JSON array is not a settings object and must raise a typed error")
    }

    // MARK: - A moved app bundle must not make the shim recurse into itself

    @Test func testClaudeMergeRepointsAMovedShimWithoutRecordingItAsAForeignOriginal() throws {
        let settingsWithOldShimPath = """
        {"statusLine": {"type": "command", "command": "/old/AIterm.app/Contents/Resources/claude-statusline-shim.sh", "padding": 2}}
        """
        let newShimPath = "/new/AiTerm.app/Contents/Resources/claude-statusline-shim.sh"
        let (data, original) = try ClaudeSettings.merge(Data(settingsWithOldShimPath.utf8), hookCommand: HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude"), shimPath: newShimPath)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect((obj["statusLine"] as! [String: Any])["command"] as? String == newShimPath, "the moved bundle's shim path must be repointed to the new location")
        #expect((obj["statusLine"] as! [String: Any])["padding"] as? Int == 2, "padding from the old shim entry is preserved")
        #expect(original == nil, "the old shim path is recognised as ours by filename and must never be saved as a foreign original (that would make the shim recurse into itself)")
    }

    // MARK: - Codex marker handling must never trap and must never eat user content

    @Test func testCodexMergeHandlesEndMarkerBeforeBeginWithoutCrashingAndKeepsUserContent() {
        let corrupted = "keep-me = true\n" + CodexHookConfig.end + "\n" + CodexHookConfig.begin + "\n" + "trailing-line = true\n"
        let merged = CodexHookConfig.merge(corrupted, endpoint: .fixture, runtime: .fixture)
        #expect(merged.contains("keep-me = true"), "non-marker user content before the markers must survive")
        #expect(merged.contains("trailing-line = true"), "non-marker user content after the markers must survive")
        #expect(merged.components(separatedBy: CodexHookConfig.begin).count == 2, "exactly one well-formed block, not two")
        #expect(merged.components(separatedBy: CodexHookConfig.end).count == 2, "exactly one well-formed block, not two")
        #expect(merged.contains("[[hooks.PermissionRequest]]") && merged.contains("/hook/codex"))
    }

    @Test func testCodexMergeStripsOrphanBeginMarkerAndKeepsUserContent() {
        let corrupted = "keep-me = true\n" + CodexHookConfig.begin + "\n" + "trailing-line = true\n"
        let merged = CodexHookConfig.merge(corrupted, endpoint: .fixture, runtime: .fixture)
        #expect(merged.contains("keep-me = true"), "non-marker user content before the orphan marker must survive")
        #expect(merged.contains("trailing-line = true"), "non-marker user content after the orphan marker must survive")
        #expect(merged.components(separatedBy: CodexHookConfig.begin).count == 2, "exactly one well-formed block, not two")
        #expect(merged.components(separatedBy: CodexHookConfig.end).count == 2, "exactly one well-formed block, not two")
    }

    // MARK: - Write the original status line before settings.json so a crash in between can't lose it

    @Test func testInstallWritesOriginalStatusLineBeforeSettingsFileSurvivesASettingsWriteFailure() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-home-\(UUID().uuidString)")
        let claudeDir = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        try Data("""
        {"statusLine": {"type": "command", "command": "/Users/me/.claude/statusline/statusline.py", "padding": 1}}
        """.utf8).write(to: settingsURL)
        // Make the .claude directory read-only so writing (and backing up) settings.json fails,
        // while Library/Application Support/AiTerm (a sibling tree) stays writable. If the
        // installer still writes statusline-original.cmd first, it survives the failed
        // settings.json write below; if it wrote settings.json first, the original would be lost.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: claudeDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claudeDir.path)
            try? FileManager.default.removeItem(at: home)
        }

        #expect(throws: (any Error).self) {
            try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture).install()
        }

        let saved = try String(contentsOf: AiTermPaths.statusLineOriginalURL(home: home, agent: .claude), encoding: .utf8)
        #expect(saved == "/Users/me/.claude/statusline/statusline.py", "the original status line must have been saved before the (failing) settings.json write")
    }

    /// The shim is the only channel Claude usage can arrive through — Claude Code hands out
    /// `rate_limits` to the status line command and nowhere else — and anything may take it back
    /// out of `settings.json` (a `/statusline` change, another tool, the user). A one-shot
    /// "installed" flag therefore cannot be trusted; every launch has to look at the file.
    @Test func testAMissingOrForeignStatusLineIsDetected() {
        let shim = "/Applications/AiTerm.app/Contents/Resources/hooks/claude-statusline-shim.sh"
        let ours = Data(#"{"statusLine":{"type":"command","command":"\#(shim)"}}"#.utf8)
        #expect(ClaudeSettings.statusLineIsInstalled(ours, shimPath: shim, isRunnable: { _ in true }))
        #expect(!ClaudeSettings.statusLineIsInstalled(Data(#"{"hooks":{}}"#.utf8), shimPath: shim),
                "statusLine deleted outright — the usage feed is dead and the footer must say so")
        #expect(!ClaudeSettings.statusLineIsInstalled(Data(#"{"statusLine":{"type":"command","command":"/Users/me/.claude/statusline/statusline.py"}}"#.utf8), shimPath: shim),
                "someone else's status line is not ours")
        #expect(!ClaudeSettings.statusLineIsInstalled(nil, shimPath: shim))
        #expect(!ClaudeSettings.statusLineIsInstalled(Data("not json".utf8), shimPath: shim))
    }

    /// The bundle can move (a rebuild into another directory, a drag to /Applications) without the
    /// shim ceasing to be ours — `ClaudeSettings.merge` already repoints it by filename rather than
    /// treating it as a foreign original, and the launch check has to agree, or every move would
    /// report the feed as broken. What it must not agree with is a path nothing answers at.
    @Test func testTheShimIsStillOursAfterTheBundleMovesButNotAfterItVanishes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-shim-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let moved = dir.appendingPathComponent("claude-statusline-shim.sh")
        try FileManager.default.copyItem(at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent()
            .appendingPathComponent("claude-statusline-shim.sh"), to: moved)
        try FileManager.default.copyItem(at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent()
            .appendingPathComponent("hook-transport.sh"), to: dir.appendingPathComponent("hook-transport.sh"))
        let settings = Data(#"{"statusLine":{"type":"command","command":"\#(moved.path)"}}"#.utf8)
        let shim = "/Applications/AiTerm.app/Contents/Resources/hooks/claude-statusline-shim.sh"
        #expect(ClaudeSettings.statusLineIsInstalled(settings, shimPath: shim))
        try FileManager.default.removeItem(at: moved)
        #expect(!ClaudeSettings.statusLineIsInstalled(settings, shimPath: shim),
                "a command Claude Code can only fail to exec is not an installed status line")
    }

    /// A user's machine: macOS ran the quarantined bundle from an AppTranslocation mount,
    /// the installer wrote that ephemeral path into settings.json, and the mount died with the
    /// app. Claude Code got exit 127 on every tick while the footer reported the feed as healthy,
    /// because the filename still matched.
    @Test func testATranslocatedStatusLineCommandIsReportedAsDisconnected() {
        let gone = "/private/var/folders/t8/251d/T/AppTranslocation/729DBBB2-661E/d/AiTerm 2.app/Contents/Resources/hooks/claude-statusline-shim.sh"
        #expect(!ClaudeSettings.statusLineIsInstalled(
            Data(#"{"statusLine":{"type":"command","command":"\#(gone)"}}"#.utf8),
            shimPath: "/Applications/AiTerm.app/Contents/Resources/hooks/claude-statusline-shim.sh"))
    }

    @Test func testATranslocatedBundleIsRecognisedByItsPath() {
        #expect(BundleLocation.isTranslocated("/private/var/folders/t8/251d/T/AppTranslocation/729DBBB2-661E/d/AiTerm 2.app/Contents/Resources"))
        #expect(!BundleLocation.isTranslocated("/Applications/AiTerm.app/Contents/Resources"))
        #expect(!BundleLocation.isTranslocated("/Users/me/Sites/AiTerm/build/AiTerm.app/Contents/Resources"))
    }

    @Test func testClaudeAndCodexInstallersAreIsolatedAndIdempotent() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-installers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let codexURL = home.appendingPathComponent(".codex/config.toml")
        let claudeURL = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "model = \"foreign\"\n".write(to: codexURL, atomically: true, encoding: .utf8)

        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture).install()
        let codexBefore = try Data(contentsOf: codexURL)
        let claudeAfterFirstInstall = try Data(contentsOf: claudeURL)
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture).install()
        #expect(try Data(contentsOf: codexURL) == codexBefore)
        #expect(try Data(contentsOf: claudeURL) == claudeAfterFirstInstall)

        try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install()
        let claudeBefore = try Data(contentsOf: claudeURL)
        let codexAfterFirstInstall = try Data(contentsOf: codexURL)
        try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install()
        #expect(try Data(contentsOf: claudeURL) == claudeBefore)
        #expect(try Data(contentsOf: codexURL) == codexAfterFirstInstall)
    }

    @Test func testPerHarnessInstallationProbesReadOnlyTheirOwnConfiguration() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-probes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let shim = "/Applications/AiTerm.app/shim.sh"

        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).state != .current)
        #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).state != .current)
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).install()
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).state == .current)
        #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).state != .current)
        try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install()
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).state == .current)
        #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).state == .current)
    }


    // MARK: - Merge-only means the user's file stays theirs

    func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        return home
    }

    /// Dotfile managers keep `settings.json` and `config.toml` as symlinks into a repository. An
    /// atomic write replaced the link with a regular file, silently forking the user's config.
    @Test func symlinkedConfigFilesStaySymlinksAndTheirTargetsAreMerged() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let dotfiles = home.appendingPathComponent("dotfiles")
        try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let claudeTarget = dotfiles.appendingPathComponent("claude-settings.json")
        let codexTarget = dotfiles.appendingPathComponent("codex-config.toml")
        try Data(emdashSettings.utf8).write(to: claudeTarget)
        try "model = \"foreign\"\n".write(to: codexTarget, atomically: true, encoding: .utf8)
        let claudeLink = home.appendingPathComponent(".claude/settings.json"), codexLink = home.appendingPathComponent(".codex/config.toml")
        try fm.createSymbolicLink(at: claudeLink, withDestinationURL: claudeTarget)
        try fm.createSymbolicLink(at: codexLink, withDestinationURL: codexTarget)

        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture).install()
        try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install()

        #expect(try fm.destinationOfSymbolicLink(atPath: claudeLink.path) == claudeTarget.path)
        #expect(try fm.destinationOfSymbolicLink(atPath: codexLink.path) == codexTarget.path)
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture).state == .current)
        #expect(try String(contentsOf: codexTarget, encoding: .utf8).contains(CodexHookConfig.begin))
        // The backup is a copy of what the link pointed at, not a second link to the merged file.
        for (link, original) in [(claudeLink, Data(emdashSettings.utf8)), (codexLink, Data("model = \"foreign\"\n".utf8))] {
            let backup = link.appendingPathExtension("aiterm-backup")
            #expect(try fm.attributesOfItem(atPath: backup.path)[.type] as? FileAttributeType == .typeRegular)
            #expect(try Data(contentsOf: backup) == original)
        }
    }

    /// A link whose target is gone is not "no settings yet": writing would replace the link with a
    /// regular file and cut the user's config off from the repository it lives in.
    @Test func aDanglingSymlinkIsLeftAloneAndReported() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let missing = home.appendingPathComponent("dotfiles/gone")
        let claudeLink = home.appendingPathComponent(".claude/settings.json"), codexLink = home.appendingPathComponent(".codex/config.toml")
        try fm.createSymbolicLink(atPath: claudeLink.path, withDestinationPath: missing.appendingPathExtension("json").path)
        try fm.createSymbolicLink(atPath: codexLink.path, withDestinationPath: missing.appendingPathExtension("toml").path)

        let claudeError = #expect(throws: HarnessDriverError.self) {
            try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture).install()
        }
        let codexError = #expect(throws: HarnessDriverError.self) { try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install() }
        #expect(claudeError?.localizedDescription
                == "Refusing to change ~/.claude/settings.json: it links to \(missing.appendingPathExtension("json").path), which does not exist.")
        #expect(codexError?.localizedDescription
                == "Refusing to change ~/.codex/config.toml: it links to \(missing.appendingPathExtension("toml").path), which does not exist.")
        for (link, ext) in [(claudeLink, "json"), (codexLink, "toml")] {
            #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == missing.appendingPathExtension(ext).path)
            #expect(!fm.fileExists(atPath: missing.appendingPathExtension(ext).path), "the missing target is not created")
            #expect(!fm.fileExists(atPath: link.appendingPathExtension("aiterm-backup").path))
        }
    }

    /// `JSONSerialization` escapes `/` by default, so every path in the user's file came back as `\/`.
    @Test func mergedSettingsKeepSlashesUnescaped() throws {
        let (merged, _) = try ClaudeSettings.merge(Data(emdashSettings.utf8), hookCommand: HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude"), shimPath: "/Applications/AiTerm.app/shim.sh")
        let text = try #require(String(data: merged, encoding: .utf8))
        #expect(text.contains(#""/Users/me/.emdash/hook.sh""#))
        #expect(!text.contains(#"\/"#))
    }

    /// Another tool's formatting — compact, escaped slashes, a float that `JSONSerialization` would
    /// print as `1.1000000000000001` — is not a reason to rewrite a file that already says the same.
    @Test func anAlreadyCorrectFileIsNotRewrittenOrBackedUp() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let shim = "/Applications/AiTerm.app/shim.sh"
        let settings = home.appendingPathComponent(".claude/settings.json")
        let (merged, _) = try ClaudeSettings.merge(nil, hookCommand: HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude"), shimPath: shim)
        var obj = try JSONSerialization.jsonObject(with: merged) as! [String: Any]
        obj["model"] = "opus"
        let compact = try JSONSerialization.data(withJSONObject: obj)
        let foreign = String(data: compact, encoding: .utf8)!.replacingOccurrences(of: #""model":"opus""#, with: #""model":"opus","ratio":1.1"#)
        try Data(foreign.utf8).write(to: settings)

        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).install()
        #expect(try String(contentsOf: settings, encoding: .utf8) == foreign)
        #expect(!FileManager.default.fileExists(atPath: settings.appendingPathExtension("aiterm-backup").path))
    }

    /// An unreadable file is not a missing one: merging "nothing" and writing the result would
    /// replace the user's settings with AiTerm's entries alone.
    @Test func anUnreadableSettingsFileIsLeftAloneAndReported() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try Data(emdashSettings.utf8).write(to: settings)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: settings.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: settings.path) }

        #expect(throws: HarnessDriverError.self) {
            try ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture).install()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: settings.path)
        #expect(try Data(contentsOf: settings) == Data(emdashSettings.utf8))
    }

    @Test func aCodexConfigThatIsNotUTF8IsLeftAloneAndReported() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".codex/config.toml")
        let latin1 = Data("name = \"caf".utf8) + Data([0xE9]) + Data("\"\n".utf8)
        try latin1.write(to: config)

        #expect(throws: HarnessDriverError.self) { try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install() }
        #expect(try Data(contentsOf: config) == latin1)
    }

    /// Whatever the user (or `codex` itself) appends after AiTerm's block is theirs. The block
    /// still reads as current, and a repair rewrites it where it stands instead of moving it last.
    @Test func codexContentAfterTheBlockNeitherOutdatesNorMovesIt() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".codex/config.toml")
        let installed = CodexHookConfig.merge("model = \"gpt-5.6\"\n", endpoint: .fixture, runtime: .fixture)
        let text = installed + "\n[profiles.fast]\nmodel = \"gpt-5.6-mini\"\n"
        try text.write(to: config, atomically: true, encoding: .utf8)

        #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).state == .current)
        try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install()
        #expect(try String(contentsOf: config, encoding: .utf8) == text)

        #expect(CodexDriver(home: home, endpoint: HookEndpoint(socketPath: "/tmp/alternate-9999/helper/hooks.sock"), runtime: .fixture).state != .current)
        let repaired = CodexHookConfig.merge(text, endpoint: HookEndpoint(socketPath: "/tmp/alternate-9999/helper/hooks.sock"), runtime: .fixture)
        #expect(repaired == text.replacingOccurrences(of: HookEndpoint.fixture.socketPath, with: "/tmp/alternate-9999/helper/hooks.sock"))
    }

    /// TOML forbids extending an array or table that is already set inline, by a dotted key or by
    /// a plain `[hooks.<event>]` header, so appending `[[hooks.<event>]]` after one would make
    /// Codex refuse the whole config. The file is reported and left alone instead.
    @Test(arguments: [
        ("hooks.Stop = [{ matcher = \"\" }]\n", "hooks.Stop"),
        ("[hooks]\nStop = [{ matcher = \"\" }]\n", "hooks.Stop"),
        ("[hooks]\nSessionStart.matcher = \"x\"\n", "hooks.SessionStart"),
        ("hooks = { Stop = [] }\n", "hooks"),
        ("[hooks.PermissionRequest]\nmatcher = \"\"\n", "hooks.PermissionRequest"),
        ("\"hooks\" . 'UserPromptSubmit' = []\n", "hooks.UserPromptSubmit"),
    ])
    func aCodexEventSetInAFormTOMLCannotExtendIsRefused(text: String, key: String) throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".codex/config.toml")
        try text.write(to: config, atomically: true, encoding: .utf8)
        let driver = CodexDriver(home: home, endpoint: .fixture, runtime: .fixture)

        #expect(driver.probe() == DriverProbe(state: .unreadable,
                                              explanation: "~/.codex/config.toml sets \(key) in a form AiTerm cannot merge."))
        #expect(throws: HarnessDriverError.refused(path: "~/.codex/config.toml", reason: "sets \(key) in a form AiTerm cannot merge")) {
            try driver.install()
        }
        #expect(try String(contentsOf: config, encoding: .utf8) == text)
    }

    /// Another event, or AiTerm's own array-of-tables entries, are no conflict.
    @Test(arguments: ["[hooks]\nPreToolUse = []\n", "hooks.PostToolUse = []\n", "[[hooks.Stop]]\nmatcher = \"x\"\n[hooks.Stop.extra]\na = 1\n"])
    func otherHookAssignmentsStillMerge(text: String) throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        try text.write(to: home.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
        let driver = CodexDriver(home: home, endpoint: .fixture, runtime: .fixture)
        #expect(driver.state == .missing)
        try driver.install()
        #expect(driver.state == .current)
    }

    // MARK: - The Claude card tells the truth about the status line

    /// The footer asks whether Claude Code can run the status line; the card asks whether it is
    /// this bundle's. A path that was this bundle's once and runs nothing now agrees with neither,
    /// so the card has to offer the Repair that repoints it.
    @Test func aStatusLineNamingAShimThatNoLongerRunsIsOutdatedNotCurrent() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let gone = "/old/AiTerm.app/Contents/Resources/hooks/claude-statusline-shim.sh"
        let now = "/new/AiTerm.app/Contents/Resources/hooks/claude-statusline-shim.sh"
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: gone, runtime: .fixture).install()
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: gone, runtime: .fixture).state == .current)

        let moved = ClaudeDriver(home: home, endpoint: .fixture, shimPath: now, runtime: .fixture)
        #expect(moved.state == .outdated)
        try moved.install()
        #expect(moved.state == .current, "Repair repoints it")
    }

    /// A shim that still runs from another place is a working feed: the card agrees with the footer.
    @Test func aStatusLineNamingAnotherShimThatStillRunsStaysCurrent() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let elsewhere = home.appendingPathComponent("claude-statusline-shim.sh")
        try "#!/bin/zsh\n# AiTerm status-line schema: 2\nexit 0\n".write(to: elsewhere, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: elsewhere.path)
        try FileManager.default.copyItem(at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent()
            .appendingPathComponent("hook-transport.sh"), to: home.appendingPathComponent("hook-transport.sh"))
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: elsewhere.path, runtime: .fixture).install()
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/new/AiTerm.app/hooks/claude-statusline-shim.sh", runtime: .fixture).state == .current)
    }

    // MARK: - The Claude merge refuses what it cannot merge

    /// A value the merge cannot read is refused and the file left untouched, not replaced: a hooks
    /// value that is no object, an event that is no array of objects, a status line that is no
    /// object, and one malformed element beside Emdash's entry, which used to void the whole array,
    /// Emdash's valid entries with it.
    @Test(arguments: [
        (#"{"hooks": ["something"], "model": "opus"}"#, "hooks"),
        (#"{"hooks": {"Stop": "echo done"}}"#, "hooks.Stop"),
        (#"{"hooks": {"Notification": [{"matcher": "", "hooks": [{"type": "command", "command": "/e/hook.sh", "_emdash": true}]}, 7]}}"#,
         "hooks.Notification"),
        (#"{"statusLine": "~/bin/line.sh"}"#, "statusLine"),
    ])
    func aValueTheMergeCannotReadIsRefusedNotReplaced(settings: String, key: String) throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".claude/settings.json")
        try settings.write(to: file, atomically: true, encoding: .utf8)
        let driver = ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture)
        let reason = "sets \(key) in a form AiTerm cannot merge"

        #expect(driver.probe() == DriverProbe(state: .unreadable, explanation: "~/.claude/settings.json \(reason)."))
        #expect(throws: HarnessDriverError.refused(path: "~/.claude/settings.json", reason: reason)) { try driver.install() }
        #expect(try String(contentsOf: file, encoding: .utf8) == settings, "refused means untouched")
        #expect(!FileManager.default.fileExists(atPath: file.appendingPathExtension("aiterm-backup").path))
    }

    /// JSON's `null` says the key is unset, which is how a tool that clears a value writes it: the
    /// merge fills it in as it would a missing key, rather than refusing the file.
    @Test(arguments: [#"{"hooks": null, "model": "opus"}"#, #"{"hooks": {"Stop": null}}"#, #"{"statusLine": null}"#])
    func aNullIsAnAbsentKeyNotARefusal(_ settings: String) throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".claude/settings.json")
        try settings.write(to: file, atomically: true, encoding: .utf8)
        let driver = ClaudeDriver(home: home, endpoint: .fixture, shimPath: "/Applications/AiTerm.app/shim.sh", runtime: .fixture)

        #expect(driver.probe() == DriverProbe(.missing))
        try driver.install()
        #expect(driver.probe() == DriverProbe(.current))
        let support = home.appendingPathComponent("Library/Application Support/AiTerm")
        #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("statusline-original.cmd").path),
                "a null status line is no original to keep")
    }

    @Test func anEventAiTermDoesNotManageIsNeverARefusal() throws {
        let (data, _) = try ClaudeSettings.merge(
            Data(#"{"hooks": {"PostToolUse": "whatever"}}"#.utf8), hookCommand: "u", shimPath: "s")
        let hooks = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["hooks"] as? [String: Any])
        #expect(hooks["PostToolUse"] as? String == "whatever")
    }

    /// Only `type` and `command` are ours to set; whatever else the user or a newer Claude Code
    /// put on the status line stays, whether it was theirs or our shim at an old path.
    @Test func repointingTheStatusLineKeepsItsOtherKeys() throws {
        let theirs = #"{"statusLine": {"type": "command", "command": "/u/line.py", "padding": 3, "refreshInterval": 5}}"#
        let (data, original) = try ClaudeSettings.merge(Data(theirs.utf8), hookCommand: "u", shimPath: "/n/shim.sh")
        let line = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["statusLine"] as? [String: Any])
        #expect(line["command"] as? String == "/n/shim.sh" && line["type"] as? String == "command")
        #expect(line["padding"] as? Int == 3 && line["refreshInterval"] as? Int == 5)
        #expect(original?["command"] as? String == "/u/line.py")

        let moved = #"{"statusLine": {"type": "command", "command": "/old/claude-statusline-shim.sh", "refreshInterval": 5}}"#
        let (again, none) = try ClaudeSettings.merge(Data(moved.utf8), hookCommand: "u", shimPath: "/n/claude-statusline-shim.sh")
        let repointed = try #require((try JSONSerialization.jsonObject(with: again) as? [String: Any])?["statusLine"] as? [String: Any])
        #expect(repointed["refreshInterval"] as? Int == 5 && repointed["padding"] as? Int == 0)
        #expect(none == nil)
    }

    // MARK: - TOML the Codex merge cannot extend, or cannot parse

    @Test(arguments: [
        ("[hooks.Stop.hooks]\ntype = \"command\"\n", "hooks.Stop"),
        ("[hooks.Stop.x]\na = 1\n", "hooks.Stop"),
        ("[[hooks.SessionStart.hooks]]\ntype = \"command\"\n", "hooks.SessionStart"),
    ])
    func aSubTableThatImpliesTheEventIsATableIsRefused(text: String, key: String) throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent(".codex/config.toml")
        try text.write(to: config, atomically: true, encoding: .utf8)
        let driver = CodexDriver(home: home, endpoint: .fixture, runtime: .fixture)
        #expect(CodexHookConfig.conflict(in: text) == key)
        #expect(throws: HarnessDriverError.refused(path: "~/.codex/config.toml", reason: "sets \(key) in a form AiTerm cannot merge")) {
            try driver.install()
        }
        #expect(try String(contentsOf: config, encoding: .utf8) == text)
    }

    @Test func aSubTableAfterItsArrayParentIsNoConflict() {
        #expect(CodexHookConfig.conflict(in: "[[hooks.Stop]]\nmatcher = \"\"\n[hooks.Stop.x]\na = 1\n[[hooks.Stop.hooks]]\n") == nil)
        #expect(CodexHookConfig.conflict(in: "[hooks.PreToolUse.x]\na = 1\n") == nil, "an event AiTerm does not manage")
    }

    @Test(arguments: ["[a]\nx = 1]\n", "[a]\nx = [1, 2\n", "x = { a = 1 \n[b]\n", "x = 1 }\n"])
    func unbalancedTOMLIsRefusedByTheCodexDriver(text: String) throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(at: home) }
        let codex = home.appendingPathComponent(".codex/config.toml")
        try text.write(to: codex, atomically: true, encoding: .utf8)
        #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).probe()
                == DriverProbe(state: .unreadable, explanation: "~/.codex/config.toml cannot be parsed."))
        #expect(throws: HarnessDriverError.refused(path: "~/.codex/config.toml", reason: "cannot be parsed")) {
            try CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).install()
        }
        #expect(try String(contentsOf: codex, encoding: .utf8) == text)
    }

    @Test func bracketsInStringsAndCommentsAreBalanced() {
        #expect(TOMLStatements.parsed("a = \"]\"\nb = '['\n# ] [ {\nc = [ [1], {x = 2} ]\n[t]\n[[u]]\nd = \"\"\"]\n\"\"\"\n").balanced)
        #expect(!TOMLStatements.parsed("a = 1]\n").balanced)
        #expect(!TOMLStatements.parsed("a = [1\n").balanced)
        #expect(!TOMLStatements.parsed("a = \"open\n").balanced)
    }
}
