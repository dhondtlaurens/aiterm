import Foundation

/// What an Antigravity Oracle may not do, as its permission rules spell it: run a command, write a file,
/// call an MCP server, fetch a URL or leave the terminal sandbox. It still reads, and searches the web,
/// which no rule stops. agy 1.5 ignores a rule whose action it does not know, as it did `url(*)`.
private let agyReadOnlyDenials = ["command(*)", "write_file(*)", "mcp(*)", "execute_url(*)", "unsandboxed(*)"]
/// What an Antigravity Oracle may do without asking: read any file, as Claude's and Codex's Oracles may.
/// Print mode cannot ask, so a read agy gates (a repository's `.git` files under the home folder) is
/// denied and the whole run cancelled. A deny rule still beats this (docs/plans/2026-12-09-agy-oracle-reads.md).
private let agyReadOnlyAllows = ["read_file(*)"]
/// What an Antigravity review tab may not do: write a file, or write through git, so the commit it
/// reviews is the one it reads. Rules match a command by its start, as Claude's review denials do.
private let agyReviewDenials = ["write_file(*)"] + ["commit", "checkout", "switch", "reset", "rebase", "merge", "stash", "add"]
    .map { "command(git \($0))" }

/// Settings for one Antigravity run only, never saved (`--settings`), as JSON.
private func agySettings(_ settings: [String: Any]) -> String {
    (try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes]))
        .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
}

extension Harness {
    static let agy: Harness = Harness(
        agent: .agy, executable: "agy", displayName: "Antigravity",
        shortName: "Antigravity", reportsOwnUsage: true, participatesInWeeklySwitch: false,
        usagePageURL: nil,
        hasStatusLineFeed: true,
        statusLineOriginalFilename: "statusline-original-agy.cmd",
        statusLineInstalled: { home, shim in AgyStatusLine.isInstalled(home: home, shimPath: shim) },
        configDirectory: nil,
        // A quiet agy tab at its initial blank prompt still reports `contextPercent` (`0`), whereas a freshly
        // discovered process before its first `/statusline/agy` post has neither `conversationId` nor `contextPercent`.
        isUncorroborated: { $0.conversationId == nil && $0.contextPercent == nil },
        makeUsageResetsReader: nil,
        installCommand: "curl -fsSL https://antigravity.google/cli/install.sh | bash",
        // The CLI's ids name their effort (`gemini-4-neon-high`); its catalogue folds them into a
        // model and its levels (`AgyModelCatalog`), and the launch joins the two again.
        fallbackEfforts: [], defaultEffort: "",
        noModelsExplanation: "No Antigravity models are available. Run agy to sign in.",
        skillSigil: "/", skillListArguments: ["plugin", "list", "--json"],
        nativeSkills: { query, disk, _, home in
            struct Plugin: Decodable { let name: String, enabled: Bool, path: String?, skills: [String]? }
            guard let output = query(.agy, nil, ["HOME": home.path]),
                  let plugins = try? JSONDecoder().decode([Plugin].self, from: Data(output.utf8)) else {
                return SkillCatalog.ordered(disk)
            }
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
            return SkillCatalog.ordered(disk + found)
        },
        transcriptFile: { conversation, home in
            let file = home.appendingPathComponent(".gemini/antigravity-cli/brain")
                .appendingPathComponent(conversation).appendingPathComponent(".system_generated/logs/transcript.jsonl")
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        },
        parseTranscriptReply: { record in
            // Antigravity's model step: a `PLANNER_RESPONSE` with text. One that only calls tools says nothing.
            guard record["type"]?.stringValue == "PLANNER_RESPONSE", record["source"]?.stringValue == "MODEL" else { return nil }
            return record["content"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        },
        hookEndpoint: "/hook/agy",
        bundledResource: .script("agy-statusline-shim.sh"),
        // Every launch approves its own tools, as a Codex task bypasses its approvals.
        promptFlag: ["-i"],
        launchArguments: { model, reasoning in
            ["--dangerously-skip-permissions"] + Harness.agy.modelArguments(model: model, reasoning: reasoning)
        },
        modelArguments: { model, reasoning in ["--model", AgyModelCatalog.cliModel(model, reasoning: reasoning)] },
        // Deny rules hold whatever approves the rest (`--dangerously-skip-permissions`).
        readOnlyLaunchArguments: { model, reasoning in
            ["--dangerously-skip-permissions", "--settings", agySettings(["permissions": ["deny": agyReviewDenials]])]
                + Harness.agy.modelArguments(model: model, reasoning: reasoning)
        },
        workerArguments: nil,
        workerGuardSetup: { folder, _, _, workerMcp in
            let manager = FileManager.default
            let agyPolicy = folder.appendingPathComponent("agy-policy/.agents")
            try manager.createDirectory(at: agyPolicy, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agyPolicy.path)
            // Antigravity 1.5 loads workspace hooks from --add-dir, including in an interactive resumed worker.
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let deny = #"printf '%s' '{"decision":"deny","reason":"End your turn with a Question: paragraph."}'"#
            let question: JSONValue = ["aiterm-worker": ["PreToolUse": [["matcher": "^ask_question$",
                "hooks": [["type": "command", "command": .string(deny), "timeout": 5]]]]]]
            try PrivateFile.write(encoder.encode(question), to: agyPolicy.appendingPathComponent("hooks.json"))
            let workerPlugin = agyPolicy.appendingPathComponent("plugins/aiterm-worker")
            if let workerMcp {
                try manager.createDirectory(at: workerPlugin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workerPlugin.path)
                try PrivateFile.write(Data(#"{"name":"aiterm-worker"}"#.utf8), to: workerPlugin.appendingPathComponent("plugin.json"))
                let mcpConfig: JSONValue = [
                    "mcpServers": [
                        "aiterm_worker": [
                            "command": .string(workerMcp.runtime.python.path),
                            "args": .array(workerMcp.arguments.map(JSONValue.string)),
                        ],
                    ],
                ]
                try PrivateFile.write(encoder.encode(mcpConfig), to: workerPlugin.appendingPathComponent("mcp_config.json"))
            } else {
                try? manager.removeItem(at: workerPlugin)
            }
            return nil
        },
        // Antigravity's commands inherit its PATH, so its own shim adds only the policy/plugin dir.
        workerGuardShimArguments: { folder, _ in
            ["--add-dir", folder.appendingPathComponent("agy-policy").path]
        },
        readOnlyHeadless: { prompt, folder, readable, _, model, reasoning in
            // Settings for this run only, never saved: the folders trusted, so no dialog waits, the
            // reads it may make unasked, and the rules that keep it to reading.
            let json = agySettings(["trustedWorkspaces": [folder] + readable,
                                    "permissions": ["allow": agyReadOnlyAllows, "deny": agyReadOnlyDenials]])
            return ["-p", prompt, "--output-format", "json", "--settings", json]
                + readable.flatMap { ["--add-dir", $0] }
                + (model.isEmpty ? [] : Harness.agy.modelArguments(model: model, reasoning: reasoning))
        },
        readsAnswerFromFile: false,
        headlessAnswer: { stdout, _ in
            // A run with a denied action was cancelled at the denial, though it says SUCCESS: what it
            // wrote before is cut off, never an answer.
            struct Denied: Decodable {}
            struct AgyResult: Decodable { var status: String?; var response: String?; var denied_actions: [Denied]? }
            guard let result = try? JSONDecoder().decode(AgyResult.self, from: Data(stdout.utf8)),
                  result.status == nil || result.status == "SUCCESS", result.denied_actions?.isEmpty ?? true else { return nil }
            return result.response
        },
        resumeArguments: { ["--conversation", $0] },
        models: .launch(sources: { AgyModelCatalog.sources(home: $0) },
                        list: { try AgyModelCatalog.discover(executable: $0, runner: $1) }),
        skillRoots: { home, project in
            // Antigravity reads skills from a customization root: `~/.gemini/config` globally and
            // `.agents` in the project, and runs one as `/<name>`.
            var roots = [SkillRoot(.skills(), home.appendingPathComponent(".gemini/config/skills"), .user)]
            if let project {
                roots.append(SkillRoot(.skills(), project.appendingPathComponent(".agents/skills"), .project))
            }
            return roots
        },
        makeDriver: { home, endpoint, runtime, shim in
            shim.map { AgyDriver(home: home, endpoint: endpoint, shimPath: $0, runtime: runtime) }
        },
        prepareSessionBundle: { context in
            let sessions = try SessionBundle.ensureSessionsDirectory(home: context.home)
            let userSettingsData: Data? = switch UserConfigFile(home: context.home, AgyStatusLine.path).read() {
            case .present(let data): data
            case .missing, .refused: nil
            }
            let userHooksData: Data? = switch UserConfigFile(home: context.home, AgyHooks.path).read() {
            case .present(let data): data
            case .missing, .refused: nil
            }
            let userHooksObject = userHooksData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let shimPath = context.resources[.agy]
            let installedHook = userHooksObject.flatMap(AgyHooks.installedHookCommand(in:))
            let hooksAreComplete: Bool = {
                guard let userHooksObject, let installedHook,
                      let command = context.runtime.installedCommand(installedHook, endpoint: context.endpoint, route: Harness.agy.hookEndpoint, timeout: "1") else {
                    return false
                }
                return AgyHooks.state(userHooksObject, hookCommand: command) == .current
            }()
            let skipHooks = SessionBundle.globalHookLacksSessionSuppression(
                installedCommand: installedHook,
                hooksAreComplete: hooksAreComplete,
                endpoint: context.endpoint,
                route: Harness.agy.hookEndpoint,
                timeout: "1",
                runtime: context.runtime
            )

            var arguments: [String] = []
            var environment: [String: String] = [:]
            var replacesSettingsFlag = false

            if !skipHooks {
                let agyDir = sessions.appendingPathComponent("agy")
                try SessionBundle.ensurePrivateDirectory(agyDir)
                try SessionBundle.ensurePrivateDirectory(agyDir.appendingPathComponent(".agents"))
                let hookCommand = context.runtime.postCommand(endpoint: context.endpoint, route: Harness.agy.hookEndpoint, timeout: "1", session: true)
                let hooksData = try AgyHooks.sessionHooks(hookCommand: hookCommand)
                try SessionBundle.writeIfChanged(hooksData, to: agyDir.appendingPathComponent(".agents/hooks.json"))
                arguments += ["--add-dir", agyDir.path]
                environment["AITERM_SESSION_BUNDLE"] = "1"
            }

            if let shimPath, HookClientRuntime.currentStatusLine(shimPath) {
                let prepared = try SessionBundle.prepareStatusLine(
                    userSettingsData: userSettingsData,
                    shimPath: shimPath,
                    filename: "agy-statusline-original.cmd",
                    home: context.home,
                    defaultPadding: nil,
                    stackWithDefaultWhenMissing: true
                )
                var settings: [String: Any] = ["statusLine": prepared.statusLine]
                if context.readOnly {
                    settings["permissions"] = ["deny": agyReviewDenials]
                    replacesSettingsFlag = true
                }
                let settingsFilename = context.readOnly ? "agy-review-settings.json" : "agy-settings.json"
                let settingsURL = sessions.appendingPathComponent(settingsFilename)
                let settingsData = try JSONSerialization.data(withJSONObject: settings, options: ClaudeSettings.jsonOptions)
                try SessionBundle.writeIfChanged(settingsData, to: settingsURL)
                arguments += ["--settings", settingsURL.path]
                if let original = prepared.originalFile {
                    environment["AITERM_STATUSLINE_ORIGINAL_FILE"] = original
                }
            }

            let bundle = SessionBundle(arguments: arguments, environment: environment, replacesSettingsFlag: replacesSettingsFlag)
            return bundle.isEmpty ? nil : bundle
        }
    )
}
