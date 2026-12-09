import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Ignore user configuration so MCP servers cannot run outside the sandbox; auth still comes from `CODEX_HOME`.
private let codexQuiet = ["--ignore-user-config", "--disable", "hooks"]
/// An answer file larger than this is not an answer.
private let answerLimit = 1_000_000

extension Harness {
    static let codex: Harness = codex()

    static func codex(config: CodexConfig = CodexConfig()) -> Harness {
        Harness(
        agent: .codex, executable: "codex", displayName: "Codex",
        shortName: "Codex", reportsOwnUsage: true, participatesInWeeklySwitch: true,
        usagePageURL: URL(string: "https://chatgpt.com/settings/usage"),
        hasStatusLineFeed: false,
        statusLineOriginalFilename: "statusline-original-codex.cmd",
        statusLineInstalled: nil,
        configDirectory: nil,
        isUncorroborated: nil,
        makeUsageResetsReader: { LiveCodexResetsReader() },
        installCommand: "curl -fsSL https://chatgpt.com/codex/install.sh | sh",
        fallbackEfforts: ["minimal", "low", "medium", "high", "xhigh"], defaultEffort: "medium",
        noModelsExplanation: "No models are available.",
        // Codex runs a skill as a `$` mention and keeps `/` for its commands, `/prompts:<name>`
        // among them.
        skillSigil: "$",
        nativeSkills: nil,
        transcriptFile: { conversation, home in
            let fileManager = FileManager.default
            guard let walk = fileManager.enumerator(at: home.appendingPathComponent(".codex/sessions"), includingPropertiesForKeys: nil)
            else { return nil }
            for case let url as URL in walk
            where url.lastPathComponent.hasPrefix("rollout-") && url.lastPathComponent.hasSuffix("-\(conversation).jsonl") {
                return url
            }
            return nil
        },
        parseTranscriptReply: { record in
            // Codex's `agent_message` event, or an assistant message's output text.
            let payload = record["payload"]
            if record["type"]?.stringValue == "event_msg", payload?["type"]?.stringValue == "agent_message" {
                return payload?["message"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard record["type"]?.stringValue == "response_item", payload?["type"]?.stringValue == "message",
                  payload?["role"]?.stringValue == "assistant", let content = payload?["content"]?.arrayValue else { return nil }
            let texts = content.compactMap { $0["type"]?.stringValue == "output_text" ? $0["text"]?.stringValue : nil }
            return texts.isEmpty ? nil : texts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        },
        hookEndpoint: "/hook/codex",
        bundledResource: nil,
        promptFlag: [],
        launchArguments: { model, reasoning in
            ["--dangerously-bypass-approvals-and-sandbox"] + Harness.codex.modelArguments(model: model, reasoning: reasoning)
        },
        modelArguments: { model, reasoning in
            ["-m", model] + (reasoning.map { ["-c", "model_reasoning_effort=\($0)"] } ?? [])
        },
        readOnlyLaunchArguments: { model, reasoning in
            ["--sandbox", "read-only", "--ask-for-approval", "never"] + Harness.codex.modelArguments(model: model, reasoning: reasoning)
        },
        workerArguments: { model, reasoning, readOnly, _ in
            let words = readOnly
                ? ["--sandbox", "read-only", "--ask-for-approval", "never"] + Harness.codex.modelArguments(model: model, reasoning: reasoning)
                : ["--dangerously-bypass-approvals-and-sandbox"] + Harness.codex.modelArguments(model: model, reasoning: reasoning)
            // Codex 0.171 gates registration of both request_user_input tools on this setting in every mode.
            return words + ["-c", "tools.experimental_request_user_input.enabled=false"]
        },
        workerGuardSetup: nil,
        // Codex exec_command defaults to a login shell, which resets PATH and loses the guard.
        // A per-launch setting preserves the shims without changing personal CLI settings.
        workerGuardShimArguments: { _, workerMcp in
            var arguments = ["-c", "allow_login_shell=false"]
            if let workerMcp {
                arguments += CodexHookConfig.workerMcpFlag(endpoint: workerMcp.endpoint, runtime: workerMcp.runtime)
            }
            return arguments
        },
        readOnlyHeadless: { prompt, folder, _, answerFile, model, reasoning in
            ["exec", "--sandbox", "read-only", "--skip-git-repo-check", "--json", "-C", folder, "-o", answerFile]
                + codexQuiet + (model.isEmpty ? [] : Harness.codex.modelArguments(model: model, reasoning: reasoning)) + [prompt]
        },
        readsAnswerFromFile: true,
        headlessAnswer: { _, answerFile in
            guard let answerFile, case .bytes(let data) = RegularFile.read(answerFile, limit: answerLimit) else { return nil }
            return String(decoding: data, as: UTF8.self)
        },
        resumeArguments: { ["resume", $0] }, // a subcommand: its options follow the id
        models: .files(sources: { ModelFiles.codexSources(home: $0) }, read: { ModelFiles.codexModels(home: $0) }),
        skillRoots: { home, project in
            // Codex follows the Agent Skills standard, `.agents/skills` in the home and the repo.
            // Its own home still holds the built-ins (`skills/.system`), what its skill installer
            // adds and its (deprecated) custom prompts, which it runs as `/prompts:<name>`; none of
            // those has a project-level twin.
            let user = home.appendingPathComponent(".codex")
            var roots = [SkillRoot(.skills(), user.appendingPathComponent("skills"), .user),
                         SkillRoot(.skills(), home.appendingPathComponent(".agents/skills"), .user),
                         SkillRoot(.commands(namespace: "prompts"), user.appendingPathComponent("prompts"), .user),
                         SkillRoot(.plugins(), user, .user)]
            if let project {
                roots.append(SkillRoot(.skills(), project.appendingPathComponent(".agents/skills"), .project))
            }
            return roots
        },
        makeDriver: { home, endpoint, runtime, _ in CodexDriver(home: home, endpoint: endpoint, runtime: runtime, codexConfig: config) },
        prepareSessionBundle: { context in
            // When the global Codex driver is already current, skip injecting redundant `-c` hooks:
            // zero surprise trust prompt, zero first-session double-firing, and no app-server spawn.
            if CodexDriver(home: context.home, endpoint: context.endpoint, runtime: context.runtime, codexConfig: config).probe().state == .current {
                return nil
            }
            let sessions = try SessionBundle.ensureSessionsDirectory(home: context.home)
            let flags = CodexHookConfig.sessionFlags(endpoint: context.endpoint, runtime: context.runtime)
            let wrapper = sessions.appendingPathComponent("codex-launch.sh")
            try SessionBundle.writeIfChanged(
                Data(CodexHookConfig.launchWrapperScript(flags: flags).utf8),
                to: wrapper,
                permissions: 0o700
            )
            return SessionBundle(
                arguments: flags,
                environment: ["AITERM_SESSION_BUNDLE": "1"],
                wrapperScript: wrapper.path
            )
        },
        sessionBundleUnreadyReason: { home, endpoint, runtime, locate in
            let resolvedOverride: String?
            switch config.resolve() {
            case .resolved(let override):
                resolvedOverride = override
            case .unavailable:
                return "Could not check session hook trust. Launch a Codex task once and choose “Trust all and continue”."
            }
            let resolvedConfig = CodexConfig(resolvedOverride)
            if CodexDriver(home: home, endpoint: endpoint, runtime: runtime, codexConfig: resolvedConfig).probe().state == .current {
                return nil
            }
            guard let executablePath = locate(Harness.codex.executable),
                  LoginShell.isExecutableFile(executablePath) else { return nil }
            let flags = CodexHookConfig.sessionFlags(endpoint: endpoint, runtime: runtime)
            var environment = ProcessRunner.inheritedEnvironment.merging(
                ProcessRunner.environment(runningCLI: executablePath),
                uniquingKeysWith: { _, override in override }
            )
            environment["HOME"] = home.path
            if let override = resolvedOverride {
                environment["CODEX_HOME"] = CodexConfig.directory(home: home, override: override).path
            } else {
                environment.removeValue(forKey: "CODEX_HOME")
            }
            switch CodexAppServer.sessionHooksTrusted(
                executable: URL(fileURLWithPath: executablePath),
                extraArguments: flags,
                home: home,
                environment: environment
            ) {
            case .trusted:
                return nil
            case .untrusted:
                return "Session hooks need review. Launch a Codex task once and choose “Trust all and continue”."
            case .checkFailed:
                return "Could not check session hook trust. Launch a Codex task once and choose “Trust all and continue”."
            }
        },
        operatorMinimumVersion: ReleaseVersion(major: 0, minor: 174, patch: 0),
        operatorExpectedClientFiles: [OperatorLaunch.launchFile],
        operatorLaunchWords: { model, reasoning, _, resuming, _ in
            let head = resuming.map { ["codex", "resume", $0] + Harness.codex.modelArguments(model: model, reasoning: reasoning) }
                ?? (["codex"] + Harness.codex.modelArguments(model: model, reasoning: reasoning))
            return head + [
                "-c", "features.hooks=true",
                "-c", #"approval_policy="never""#,
                "-c", #"sandbox_mode="danger-full-access""#,
                "-c", #"shell_environment_policy.exclude=["AITERM_OPERATOR_TOKEN_FILE"]"#,
            ]
        },
        prepareOperatorTrust: { _, _ in
            // Codex trusts the Operator folder per session via `-c projects={...}`, without mutating
            // `~/.codex/config.toml`, but still resolves `CODEX_HOME` fail-closed from the login shell
            // so Operator launch and driver detection never silently fall back to `~/.codex`.
            if case .unavailable = config.resolve() {
                throw HarnessServiceError.resourceUnavailable("Could not resolve Codex’s configuration directory from the login shell.")
            }
        },
        prepareOperatorLaunch: { context in
            let resolvedOverride: String?
            switch config.resolve() {
            case .resolved(let override): resolvedOverride = override
            case .unavailable:
                throw HarnessServiceError.resourceUnavailable("Could not resolve Codex’s configuration directory from the login shell.")
            }
            let resolvedConfig = CodexConfig(resolvedOverride)
            let isGlobalCurrent = CodexDriver(home: context.home, endpoint: context.endpoint, runtime: context.runtime,
                                              codexConfig: resolvedConfig).probe().state == .current
            let physicalFolder: String = {
                guard let resolved = realpath(context.folder.path, nil) else { return context.folder.standardizedFileURL.path }
                defer { free(resolved) }
                return String(cString: resolved)
            }()
            let head = context.resuming.map {
                ["codex", "resume", $0] + Harness.codex.modelArguments(model: context.model, reasoning: context.reasoning)
            } ?? (["codex"] + Harness.codex.modelArguments(model: context.model, reasoning: context.reasoning))
            let brief = context.resuming == nil ? OperatorLaunch.configuredBrief(instructions: context.instructions) : nil
            let flags = CodexHookConfig.operatorFlags(
                endpoint: context.endpoint,
                runtime: context.runtime,
                credentialFile: context.credentialFile,
                physicalFolder: physicalFolder,
                brief: brief,
                includeSessionTelemetry: !isGlobalCurrent
            )
            let script = CodexHookConfig.operatorLaunchScript(
                words: head + flags,
                credentialFile: context.credentialFile,
                firstMessage: context.resuming == nil,
                includeSessionBundleEnv: !isGlobalCurrent
            )
            let launchFile = context.clientFolder.appendingPathComponent(OperatorLaunch.launchFile)
            try PrivateFile.write(Data(script.utf8), to: launchFile)
            let relativeLaunch = String(launchFile.path.dropFirst(context.folder.path.count + 1))
            return OperatorLaunchAdapterResult(command: ". " + AgentCommand.shellWord(relativeLaunch))
        },
        operatorUnreadyReason: { home, endpoint, runtime, locate in
            let resolvedOverride: String?
            switch config.resolve() {
            case .resolved(let override): resolvedOverride = override
            case .unavailable:
                return "Could not check Operator hook trust. Open the Operator once and choose “Trust all and continue”."
            }
            let resolvedConfig = CodexConfig(resolvedOverride)
            let isGlobalCurrent = CodexDriver(home: home, endpoint: endpoint, runtime: runtime,
                                              codexConfig: resolvedConfig).probe().state == .current
            guard let executablePath = locate(Harness.codex.executable),
                  LoginShell.isExecutableFile(executablePath) else { return nil }
            let preToolUse = ["-c", "features.hooks=true"] + CodexHookConfig.operatorPreToolUseFlag(endpoint: endpoint, runtime: runtime)
            let extraArguments = isGlobalCurrent
                ? preToolUse
                : CodexHookConfig.sessionFlags(endpoint: endpoint, runtime: runtime) + preToolUse
            let expectedEvents: Set<String> = isGlobalCurrent
                ? ["preToolUse"]
                : CodexAppServer.expectedSessionHookEvents.union(["preToolUse"])
            var environment = ProcessRunner.inheritedEnvironment.merging(
                ProcessRunner.environment(runningCLI: executablePath),
                uniquingKeysWith: { _, override in override }
            )
            environment["HOME"] = home.path
            if let override = resolvedOverride {
                environment["CODEX_HOME"] = CodexConfig.directory(home: home, override: override).path
            } else {
                environment.removeValue(forKey: "CODEX_HOME")
            }
            switch CodexAppServer.sessionHooksTrusted(
                executable: URL(fileURLWithPath: executablePath),
                extraArguments: extraArguments,
                home: home,
                environment: environment,
                expectedEvents: expectedEvents
            ) {
            case .trusted:
                return nil
            case .untrusted:
                return "Operator hook needs review. Open the Operator once and choose “Trust all and continue”."
            case .checkFailed:
                return "Could not check Operator hook trust. Open the Operator once and choose “Trust all and continue”."
            }
        }
        )
    }
}
