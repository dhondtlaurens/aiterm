import Foundation

/// What an Antigravity Oracle may not do, as its permission rules spell it: run a command, write a file,
/// call an MCP server, fetch a URL or leave the terminal sandbox. It still reads, and searches the web,
/// which no rule stops (docs/research/2026-11-26-antigravity-cli.md).
private let agyReadOnlyDenials = ["command(*)", "write_file(*)", "mcp(*)", "url(*)", "unsandboxed(*)"]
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
        workerGuardSetup: { folder, _, _ in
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
            return nil
        },
        // Antigravity's commands inherit its PATH, so its own shim adds only the question policy.
        workerGuardShimArguments: { folder in
            ["--add-dir", folder.appendingPathComponent("agy-policy").path]
        },
        readOnlyHeadless: { prompt, folder, readable, _, model, reasoning in
            // Settings for this run only, never saved: the folders trusted, so no dialog waits, and
            // the rules that keep it to reading.
            let json = agySettings(["trustedWorkspaces": [folder] + readable, "permissions": ["deny": agyReadOnlyDenials]])
            return ["-p", prompt, "--output-format", "json", "--settings", json]
                + readable.flatMap { ["--add-dir", $0] }
                + (model.isEmpty ? [] : Harness.agy.modelArguments(model: model, reasoning: reasoning))
        },
        readsAnswerFromFile: false,
        headlessAnswer: { stdout, _ in
            struct AgyResult: Decodable { var status: String?; var response: String? }
            guard let result = try? JSONDecoder().decode(AgyResult.self, from: Data(stdout.utf8)),
                  result.status == nil || result.status == "SUCCESS" else { return nil }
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
        }
    )
}
