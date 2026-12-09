import Foundation
#if canImport(Darwin)
import Darwin
#endif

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
/// What the Claude Operator's shell is refused whatever the Oracle says: backstop for `ShellGate.hardDenial`.
private let claudeOperatorShellDenials = ["Bash(git push:*)", "Bash(gh pr merge:*)", "Bash(glab mr merge:*)", "Bash(gh pr create:*)", "Bash(glab mr create:*)", "Bash(gh pr ready:*)", "Bash(glab mr update:*)", "Bash(git -C * push:*)", "Bash(git * push:*)"] + [
    "Bash(git commit:*)", "Bash(git * commit:*)", "Bash(git reset --hard:*)", "Bash(git checkout:*)", "Bash(git switch:*)",
    "Bash(git clean:*)", "Bash(git -C * checkout:*)", "Bash(git -C * reset:*)", "Bash(git -C * switch:*)", "Bash(git -C * clean:*)",
    "Bash(git -c * reset:*)", "Bash(git -c * checkout:*)", "Bash(git -c * switch:*)", "Bash(git -c * clean:*)",
    "Bash(gh pr close:*)", "Bash(gh pr reopen:*)", "Bash(gh pr edit:*)", "Bash(gh pr review:*)", "Bash(gh pr comment:*)",
    "Bash(glab mr close:*)", "Bash(glab mr reopen:*)", "Bash(glab mr approve:*)", "Bash(glab mr note:*)", "Bash(glab mr rebase:*)",
]

private func claudeOperatorLaunchWords(model: String, reasoning: String?, folder: URL, resuming conversation: String? = nil,
                                       clientFolder: URL? = nil, pluginDir: String? = nil) -> [String] {
    let clientFolder = clientFolder ?? folder
    let head = conversation.map { Harness.claude.resumeWords(conversation: $0, model: model, reasoning: reasoning) }
        ?? Harness.claude.launchWords(model: model, reasoning: reasoning)
    // Claude otherwise reuses the conversation's first system prompt, ignoring a rewritten brief.
    return head
        + (conversation == nil ? [] : ["--system-prompt-snapshot", "off"])
        + ["--append-system-prompt-file", folder.appendingPathComponent(OperatorLaunch.briefFile).path, "--tools", "Read,Grep,Glob,Bash"]
        + ["--settings", clientFolder.appendingPathComponent(OperatorLaunch.gateFile).path]
        + (pluginDir.map { ["--plugin-dir", $0] } ?? [])
        + ["--disallowedTools"] + claudeOperatorShellDenials
        + ["--mcp-config", clientFolder.appendingPathComponent(OperatorLaunch.mcpFile).path, "--allowedTools", "mcp__aiterm__*", "Bash",
           "Read", "Grep", "Glob", "--strict-mcp-config"]
}

private func claudeOperatorGateSettings(endpoint: HookEndpoint, runtime: HookClientRuntime, tokenFile: URL,
                                        statusLine: [String: Any]? = nil) throws -> String {
    let words = [runtime.python.path] + runtime.arguments(mode: "gate", endpoint: endpoint, route: "/operator/gate", tokenFile: tokenFile)
    let command = words.map(AgentCommand.shellWord).joined(separator: " ") + " || exit 1"
    var settings: [String: Any] = [
        "disableAllHooks": false,
        "idleCompaction": false,
        "env": ["BASH_MAX_OUTPUT_LENGTH": "16000"],
        "hooks": [
            "PreToolUse": [[
                "matcher": "Bash",
                "hooks": [[
                    "type": "command",
                    "command": command,
                    "timeout": 240,
                    "onFailure": "block",
                ]],
            ]],
        ],
    ]
    if let statusLine {
        settings["statusLine"] = statusLine
    }
    let data = try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
}

/// Records Claude's trust in the Operator's private folder without changing tool permissions.
/// Resolves `CLAUDE_CONFIG_DIR` via `claudeConfig.resolve()` and fails closed when unavailable.
private func claudeOperatorTrustRunFolder(_ folder: URL, home: URL, claudeConfig: ClaudeConfig) throws {
    let resolvedOverride: String?
    switch claudeConfig.resolve() {
    case .resolved(let override): resolvedOverride = override
    case .unavailable:
        throw HarnessServiceError.resourceUnavailable("Could not resolve Claude’s configuration directory from the login shell.")
    }
    let file = UserConfigFile(home: home, url: ClaudeConfig.globalJSON(home: home, override: resolvedOverride))
    let manager = FileManager.default, lock = file.url.appendingPathExtension("lock")
    // Foundation strips a leading `/private`; Claude keys trust on the physical working directory.
    guard let physical = realpath(folder.path, nil) else { throw POSIXError(.ENOENT) }
    defer { free(physical) }
    let path = String(cString: physical)
    func readState() throws -> [String: JSONValue] {
        switch file.read() {
        case .missing: return [:]
        case .refused(let reason): throw file.refusal(reason)
        case .present(let bytes):
            guard let object = (try? JSONDecoder().decode(JSONValue.self, from: bytes))?.objectValue else {
                throw file.refusal("is not a JSON object")
            }
            return object
        }
    }
    if try readState()["projects"]?[path]?["hasTrustDialogAccepted"] == true { return }
    try manager.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var acquired = false
    for _ in 0..<40 {
        if mkdir(lock.path, 0o700) == 0 { acquired = true; break }
        let code = errno
        guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        Thread.sleep(forTimeInterval: 0.05)
    }
    guard acquired else { throw file.refusal("is busy in another Claude session. Try opening the Operator again") }
    defer { rmdir(lock.path) }

    // Re-read under the lock: another session may have saved since the fast-path read.
    var state = try readState()
    func object(_ value: JSONValue?, named key: String) throws -> [String: JSONValue] {
        guard let value else { return [:] }
        guard let object = value.objectValue else { throw file.refusal("sets \(key) in a form AiTerm cannot merge") }
        return object
    }
    var projects = try object(state["projects"], named: "projects")
    var project = try object(projects[path], named: "the Operator's project")
    guard project["hasTrustDialogAccepted"] != true else { return }
    project["hasTrustDialogAccepted"] = true
    projects[path] = .object(project)
    state["projects"] = .object(projects)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let bytes = try encoder.encode(JSONValue.object(state))
    try file.backUp()
    try PrivateFile.write(bytes, to: file.target)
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
            workerGuardSetup: { folder, scopeFile, executable, workerMcp in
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
                let workerMcpFile = folder.appendingPathComponent("worker-mcp.json")
                if let workerMcp {
                    let config: JSONValue = [
                        "mcpServers": [
                            "aiterm_worker": [
                                "type": "stdio",
                                "command": .string(workerMcp.runtime.python.path),
                                "args": .array(workerMcp.arguments.map(JSONValue.string)),
                            ],
                        ],
                    ]
                    try PrivateFile.write(encoder.encode(config), to: workerMcpFile)
                } else {
                    try? manager.removeItem(at: workerMcpFile)
                }
                return settings
            },
            workerGuardShimArguments: { folder, workerMcp in
                var arguments = ["--plugin-dir", folder.appendingPathComponent("claude-guard").path]
                if workerMcp != nil {
                    // Never pass `--strict-mcp-config`: Operator workers keep the user's own MCP servers intact.
                    arguments += [
                        "--mcp-config", folder.appendingPathComponent("worker-mcp.json").path,
                        "--allowedTools", "mcp__aiterm_worker__worker_report",
                    ]
                }
                return arguments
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
            },
            operatorMinimumVersion: ReleaseVersion(major: 2, minor: 1, patch: 295),
            operatorExpectedClientFiles: [OperatorLaunch.mcpFile, OperatorLaunch.gateFile],
            operatorShellDenials: claudeOperatorShellDenials,
            operatorGateSettings: { endpoint, runtime, tokenFile in
                try claudeOperatorGateSettings(endpoint: endpoint, runtime: runtime, tokenFile: tokenFile)
            },
            operatorLaunchWords: { model, reasoning, folder, resuming, clientFolder in
                claudeOperatorLaunchWords(model: model, reasoning: reasoning, folder: folder,
                                          resuming: resuming, clientFolder: clientFolder)
            },
            prepareOperatorTrust: { folder, home in
                try claudeOperatorTrustRunFolder(folder, home: home, claudeConfig: config)
            },
            prepareOperatorLaunch: { context in
                let mcp = try OperatorLaunch.mcpConfig(endpoint: context.endpoint, runtime: context.runtime, tokenFile: context.credentialFile)
                try PrivateFile.write(Data(mcp.utf8), to: context.clientFolder.appendingPathComponent(OperatorLaunch.mcpFile))

                var environment: [String: String] = [:]
                var pluginDir: String?
                var statusLine: [String: Any]?

                let userData: Data? = switch UserConfigFile(home: context.home, url: config.settingsURL(home: context.home)).read() {
                case .present(let data): data
                case .missing, .refused: nil
                }
                let userObject = userData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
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
                if !skipHooks {
                    let sessions = try SessionBundle.ensureSessionsDirectory(home: context.home)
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
                    pluginDir = plugin.path
                    environment["AITERM_SESSION_BUNDLE"] = "1"
                }
                if let shimPath = context.resources[.claude], HookClientRuntime.currentStatusLine(shimPath) {
                    let prepared = try SessionBundle.prepareStatusLine(
                        userSettingsData: userData,
                        shimPath: shimPath,
                        filename: "claude-statusline-original.cmd",
                        home: context.home,
                        defaultPadding: 0,
                        stackWithDefaultWhenMissing: false
                    )
                    statusLine = prepared.statusLine
                    if let original = prepared.originalFile {
                        environment["AITERM_STATUSLINE_ORIGINAL_FILE"] = original
                    }
                }

                let gate = try claudeOperatorGateSettings(endpoint: context.endpoint, runtime: context.runtime,
                                                          tokenFile: context.credentialFile, statusLine: statusLine)
                try PrivateFile.write(Data(gate.utf8), to: context.clientFolder.appendingPathComponent(OperatorLaunch.gateFile))

                let words = claudeOperatorLaunchWords(model: context.model, reasoning: context.reasoning, folder: context.folder,
                                                      resuming: context.resuming, clientFolder: context.clientFolder, pluginDir: pluginDir)
                let envPrefix = environment.keys.sorted().map { "\($0)=\(AgentCommand.shellWord(environment[$0]!))" }.joined(separator: " ")
                let commandLine = OperatorLaunch.command(words: words, firstMessage: context.resuming == nil)
                let fullLine = envPrefix.isEmpty ? commandLine : "\(envPrefix) \(commandLine)"
                let relativeLaunch = String(context.clientFolder.appendingPathComponent(OperatorLaunch.launchFile).path.dropFirst(context.folder.path.count + 1))
                return OperatorLaunchAdapterResult(command: try OperatorLaunch.typed(fullLine, in: context.folder, fileName: relativeLaunch))
            }
        )
    }
}
