import Foundation

/// Claude's hooks are off and its Bash sandbox has no network.
private let claudeSettings = #"{"disableAllHooks":true,"sandbox":{"enabled":true,"allowUnsandboxedCommands":false,"network":{"allowedDomains":[]}}}"#
private let claudeSettingSources = ["--setting-sources", "user"]
private let claudeNoWeb = ["WebFetch", "WebSearch"]
private let readTools = ["Read", "Grep", "Glob"]
private let writeTools = ["Bash", "Edit", "Write", "NotebookEdit"]
/// What Claude workers may not do outside a publishing stage: ask through a menu, push or change a request.
private let claudeWorkerDenials = ["AskUserQuestion", "Bash(git push:*)", "Bash(gh pr merge:*)", "Bash(glab mr merge:*)", "Bash(gh pr create:*)", "Bash(glab mr create:*)", "Bash(gh pr ready:*)", "Bash(glab mr update:*)", "Bash(git -C * push:*)", "Bash(git * push:*)"]
/// What a Claude publishing stage may not do: ask through a menu or merge a request (AiTerm alone merges when the signal permits it).
private let claudePublishingDenials = ["AskUserQuestion", "Bash(gh pr merge:*)", "Bash(glab mr merge:*)", "Bash(glab mr accept:*)"]
/// What a Claude review tab may never do on top of its worker denials: write a file or write through git.
private let claudeReviewDenials = ["Edit", "Write", "NotebookEdit"]
    + ["commit", "checkout", "switch", "reset", "rebase", "merge", "stash", "add"].flatMap { command in
        ["Bash(git \(command):*)", "Bash(git -C * \(command):*)", "Bash(git * \(command):*)"]
    }

extension Harness {
    static let claude = claude(config: ClaudeConfig())

    static func claude(config: ClaudeConfig) -> Harness {
        Harness(
            agent: .claude, executable: "claude", displayName: "Claude Code",
            shortName: "Claude", reportsOwnUsage: true, participatesInWeeklySwitch: true,
            usagePageURL: URL(string: "https://claude.ai/settings/usage"),
            hasStatusLineFeed: true,
            statusLineOriginalFilename: "statusline-original.cmd",
            statusLineInstalled: { home, shim in ClaudeSettings.statusLineIsInstalled(home: home, shimPath: shim, claudeConfig: config) },
            configDirectory: { config.directory(home: $0) },
            isUncorroborated: nil,
            makeUsageResetsReader: nil,
            installCommand: "curl -fsSL https://claude.ai/install.sh | bash",
            fallbackEfforts: ["low", "medium", "high"], defaultEffort: "high",
            noModelsExplanation: "No models are available.",
            skillSigil: "/",
            nativeSkills: nil,
            transcriptFile: { conversation, home in
                let fileManager = FileManager.default
                let projects = config.directory(home: home).appendingPathComponent("projects")
                let folders = (try? fileManager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
                return folders.map { $0.appendingPathComponent(conversation + ".jsonl") }.first { fileManager.fileExists(atPath: $0.path) }
            },
            parseTranscriptReply: { record in
                // An assistant record's text blocks, joined; a record of tool calls alone says nothing.
                guard record["type"]?.stringValue == "assistant", let content = record["message"]?["content"]?.arrayValue else { return nil }
                let texts = content.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
                return texts.isEmpty ? nil : texts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            },
            hookEndpoint: "/hook/claude",
            bundledResource: .script("claude-statusline-shim.sh"),
            promptFlag: [],
            launchArguments: { Harness.claude.modelArguments(model: $0, reasoning: $1) },
            modelArguments: { model, reasoning in
                ["--model", model] + (reasoning.map { ["--effort", $0] } ?? [])
            },
            readOnlyLaunchArguments: nil,
            workerArguments: { model, reasoning, readOnly, publishing in
                let denials = (publishing ? claudePublishingDenials : claudeWorkerDenials) + (readOnly ? claudeReviewDenials : [])
                return Harness.claude.modelArguments(model: model, reasoning: reasoning) + ["--disallowedTools"] + denials + ["--permission-mode", "auto"]
            },
            workerGuardSetup: { folder, scopeFile, executable in
                let manager = FileManager.default
                let plugin = folder.appendingPathComponent("claude-guard")
                for path in [plugin.appendingPathComponent(".claude-plugin"), plugin.appendingPathComponent("hooks")] {
                    try manager.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
                }
                let settings = plugin.appendingPathComponent("hooks/hooks.json")
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let check = AgentCommand.shellQuote(executable.path) + " --worker-guard hook " + AgentCommand.shellQuote(scopeFile.path)
                let hooks: JSONValue = ["hooks": ["PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": .string(check), "timeout": 30]]]]]]
                try PrivateFile.write(encoder.encode(hooks), to: settings)
                // Explicit plugins compose with Claude's caller-supplied settings and permission mode.
                try PrivateFile.write(Data(#"{"name":"aiterm-worker-guard"}"#.utf8), to: plugin.appendingPathComponent(".claude-plugin/plugin.json"))
                return settings
            },
            workerGuardShimArguments: { folder in
                ["--plugin-dir", folder.appendingPathComponent("claude-guard").path]
            },
            readOnlyHeadless: { prompt, _, readable, _, model, reasoning in
                // The read tools are the whole tool set, with writes and web tools denied besides.
                ["-p", prompt, "--permission-mode", "dontAsk", "--tools", readTools.joined(separator: ","), "--allowedTools"]
                    + readTools + ["--disallowedTools"] + writeTools + claudeNoWeb
                    + ["--output-format", "json", "--strict-mcp-config", "--settings", claudeSettings]
                    + claudeSettingSources + (readable.isEmpty ? [] : ["--add-dir"] + readable)
                    + (model.isEmpty ? [] : Harness.claude.modelArguments(model: model, reasoning: reasoning))
            },
            readsAnswerFromFile: false,
            headlessAnswer: { stdout, _ in
                struct ClaudeResult: Decodable { var result: String? }
                return (try? JSONDecoder().decode(ClaudeResult.self, from: Data(stdout.utf8)))?.result
            },
            resumeArguments: { ["--resume", $0] },
            models: .files(sources: { ModelFiles.claudeSources(home: $0, claudeConfig: config) },
                           read: { ModelFiles.claudeModels(home: $0, claudeConfig: config) }),
            skillRoots: { home, project in
                // Claude Code keeps a `user-invocable: false` skill out of its `/` menu.
                let user = config.directory(home: home)
                var roots = [SkillRoot(.skills(hidingNonInvocable: true), user.appendingPathComponent("skills"), .user),
                             SkillRoot(.commands(), user.appendingPathComponent("commands"), .user),
                             SkillRoot(.plugins(hidingNonInvocable: true), user, .user)]
                if let project = project?.appendingPathComponent(".claude") {
                    roots += [SkillRoot(.skills(hidingNonInvocable: true), project.appendingPathComponent("skills"), .project),
                              SkillRoot(.commands(), project.appendingPathComponent("commands"), .project)]
                }
                return roots
            },
            makeDriver: { home, endpoint, runtime, shim in
                shim.map { ClaudeDriver(home: home, endpoint: endpoint, shimPath: $0, runtime: runtime, claudeConfig: config) }
            },
            prepareSessionBundle: { context in
                let sessions = try SessionBundle.ensureSessionsDirectory(home: context.home)
                let userData: Data? = switch UserConfigFile(home: context.home, url: config.settingsURL(home: context.home)).read() {
                case .present(let data): data
                case .missing, .refused: nil
                }
                let userObject = userData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let shimPath = context.resources[.claude]
                let installedStop = userObject.flatMap(ClaudeSettings.installedStopCommand(in:))
                let hooksAreComplete: Bool = {
                    guard let userObject, let installedStop,
                          let command = context.runtime.installedCommand(installedStop, endpoint: context.endpoint, route: Harness.claude.hookEndpoint) else {
                        return false
                    }
                    return ClaudeSettings.hooksAreInstalled(userObject, hookCommand: command)
                }()
                let skipHooks = SessionBundle.globalHookLacksSessionSuppression(
                    installedCommand: installedStop,
                    hooksAreComplete: hooksAreComplete,
                    endpoint: context.endpoint,
                    route: Harness.claude.hookEndpoint,
                    runtime: context.runtime
                )

                var arguments: [String] = []
                var environment: [String: String] = [:]

                if !skipHooks {
                    let plugin = sessions.appendingPathComponent("claude-plugin")
                    try SessionBundle.ensurePrivateDirectory(plugin)
                    try SessionBundle.ensurePrivateDirectory(plugin.appendingPathComponent(".claude-plugin"))
                    try SessionBundle.ensurePrivateDirectory(plugin.appendingPathComponent("hooks"))
                    try SessionBundle.writeIfChanged(
                        Data(#"{"name":"aiterm-hooks"}"#.utf8),
                        to: plugin.appendingPathComponent(".claude-plugin/plugin.json")
                    )
                    let hookCommand = context.runtime.postCommand(endpoint: context.endpoint, route: Harness.claude.hookEndpoint, session: true)
                    let hooksData = try ClaudeSettings.sessionPluginHooks(hookCommand: hookCommand)
                    try SessionBundle.writeIfChanged(hooksData, to: plugin.appendingPathComponent("hooks/hooks.json"))
                    arguments += ["--plugin-dir", plugin.path]
                    environment["AITERM_SESSION_BUNDLE"] = "1"
                }

                if let shimPath, HookClientRuntime.currentStatusLine(shimPath) {
                    let prepared = try SessionBundle.prepareStatusLine(
                        userSettingsData: userData,
                        shimPath: shimPath,
                        filename: "claude-statusline-original.cmd",
                        home: context.home,
                        defaultPadding: 0,
                        stackWithDefaultWhenMissing: false
                    )
                    let settingsURL = sessions.appendingPathComponent("claude-settings.json")
                    let settingsData = try JSONSerialization.data(
                        withJSONObject: ["statusLine": prepared.statusLine],
                        options: ClaudeSettings.jsonOptions
                    )
                    try SessionBundle.writeIfChanged(settingsData, to: settingsURL)
                    arguments += ["--settings", settingsURL.path]
                    if let original = prepared.originalFile {
                        environment["AITERM_STATUSLINE_ORIGINAL_FILE"] = original
                    }
                }

                let bundle = SessionBundle(arguments: arguments, environment: environment)
                return bundle.isEmpty ? nil : bundle
            }
        )
    }
}
