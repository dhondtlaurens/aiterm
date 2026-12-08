import Foundation

/// Ignore user configuration so MCP servers cannot run outside the sandbox; auth still comes from `CODEX_HOME`.
private let codexQuiet = ["--ignore-user-config", "--disable", "hooks"]
/// An answer file larger than this is not an answer.
private let answerLimit = 1_000_000

extension Harness {
    static let codex: Harness = Harness(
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
        workerGuardShimArguments: { _ in ["-c", "allow_login_shell=false"] },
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
        makeDriver: { home, endpoint, runtime, _ in CodexDriver(home: home, endpoint: endpoint, runtime: runtime) }
    )
}
