import Foundation

public enum AgentCommand {
    /// The longest command typed inline, in bytes. It is typed into a tab whose shell may not have
    /// started its line editor yet, and until it does the terminal is in canonical mode, where macOS
    /// holds at most 1024 bytes of input (`MAX_CANON`) and drops the rest without a word: the closing
    /// quote goes, and zsh waits at `quote>`. The margin covers the daemon's leading space and newline.
    static let inlineLimit = 1000

    public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    /// `s` as one word of a zsh command line: as it is when it holds nothing zsh would expand or
    /// split, quoted otherwise. A model id such as `claude-fable-5-1[1m]` is a glob to zsh, and one
    /// that matches no file fails the whole line with "no matches found". `=` is safe anywhere but
    /// first, where zsh's EQUALS option expands `=name` to that command's path.
    static func shellWord(_ s: String) -> String {
        s.range(of: "^[A-Za-z0-9_@%+:,./-][A-Za-z0-9_@%+=:,./-]*$", options: .regularExpression) != nil ? s : shellQuote(s)
    }

    /// Applies an optional `SessionBundle` to an unquoted CLI command (`words`, starting with the
    /// executable) and returns shell-quoted words ready to join with spaces.
    ///
    /// - When `sessionBundle.wrapperScript` is set, sources `. '<wrapper>' <args...>` in the tab's
    ///   shell so long flag lists stay well under `inlineLimit` (`MAX_CANON`) while still expanding
    ///   interactive aliases and shell functions for the CLI.
    /// - Otherwise prepends inline shell environment assignments (`KEY=VALUE ...`, sorted by key,
    ///   with only the value shell-quoted) and inserts `sessionBundle.arguments` right after the
    ///   executable. Using shell assignments instead of `env` preserves shell aliases (such as
    ///   `alias claude=~/.claude/local/claude`) and functions while scoping variables to the launch.
    /// - When `sessionBundle.replacesSettingsFlag` is true, strips any bare `--settings <value>`
    ///   pair from the base invocation so a single merged `--settings` file wins cleanly.
    static func apply(sessionBundle: SessionBundle?, to words: [String]) -> [String] {
        guard let bundle = sessionBundle, !bundle.isEmpty, let executable = words.first else {
            return words.map(shellWord)
        }
        var tail = Array(words.dropFirst())
        if bundle.replacesSettingsFlag {
            tail = strippingFlag("--settings", from: tail)
        }
        if let wrapper = bundle.wrapperScript {
            return [".", shellQuote(wrapper)] + tail.map(shellWord)
        }
        let envPrefix: [String] = bundle.environment.keys.sorted().map { key in
            "\(key)=\(shellWord(bundle.environment[key]!))"
        }
        return envPrefix + ([executable] + bundle.arguments + tail).map(shellWord)
    }

    private static func strippingFlag(_ flag: String, from arguments: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index] == flag, index + 1 < arguments.count {
                index += 2
                continue
            }
            result.append(arguments[index])
            index += 1
        }
        return result
    }

    /// The invocation without its prompt argument. Model and reasoning words are shell-quoted
    /// because they come from catalogues the app does not write.
    static func invocation(agent: AgentKind, model: String, reasoning: String?, worker: Bool = false, readOnly: Bool = false, publishing: Bool = false, resuming: String? = nil, sessionBundle: SessionBundle? = nil) -> [String] {
        let words = worker ? workerWords(agent: agent, model: model, reasoning: reasoning, readOnly: readOnly, publishing: publishing)
            : agent.harness.launchWords(model: model, reasoning: reasoning)
        let raw: [String]
        if let resuming {
            raw = [agent.harness.executable] + agent.harness.resumeArguments(resuming) + words.dropFirst()
        } else {
            raw = words
        }
        return apply(sessionBundle: sessionBundle, to: raw)
    }

    /// The agents an operator may give a task: those with full support (`SupportTier`).
    public static var workerAgents: [AgentKind] { AgentKind.fullSupport }

    /// A worker's launch words, unquoted, when the Operator drives its task: delegated to each
    /// harness adapter (`Harness.workerWords`). Neither review launch removes subagents or read-only
    /// shell commands.
    public static func workerWords(agent: AgentKind, model: String, reasoning: String?, readOnly: Bool = false, publishing: Bool = false) -> [String] {
        agent.harness.workerWords(model: model, reasoning: reasoning, readOnly: readOnly, publishing: publishing)
    }

    /// The Operator's worker reopened in its worktree: its conversation resumed with the same launch
    /// flags it started with (`workerWords`), never the blanket bypass a sheet's
    /// Codex task resumes with. The CLI, its resume arguments, then the worker's options.
    public static func resumeWorker(agent: AgentKind, conversation: String, model: String, reasoning: String?, publishing: Bool = false, sessionBundle: SessionBundle? = nil) -> String {
        let words = workerWords(agent: agent, model: model, reasoning: reasoning, publishing: publishing)
        let raw = [agent.harness.executable] + agent.harness.resumeArguments(conversation) + words.dropFirst()
        return apply(sessionBundle: sessionBundle, to: raw).joined(separator: " ")
    }

    /// The command that resumes conversation `id` of `agent` in a reopened window: the CLI, its resume
    /// arguments (`Harness.resumeArguments`), then — for the agent a task was launched with — that
    /// launch's model and reasoning; an empty model is none. Every word goes through `shellWord`: the
    /// id comes from the agent's own hooks.
    public static func resume(agent: AgentKind, conversation id: String, model: String?, reasoning: String?, sessionBundle: SessionBundle? = nil) -> String {
        let model = model.nonEmpty
        let raw = agent.harness.resumeWords(conversation: id, model: model, reasoning: reasoning)
        return apply(sessionBundle: sessionBundle, to: raw).joined(separator: " ")
    }

    /// `worker`: the task is a signal's, so its worker launches with `workerWords`; false for a
    /// task you make yourself. `promptFile` names the file under `.aiterm/` a prompt that does not go inline is
    /// written to: an extra worker tab's own (`TabOpener`), so two agents started in one worktree never read
    /// each other's. It is typed into the command as it is, so it is a plain file name.
    public static func build(agent: AgentKind, model: String, reasoning: String?, prompt: String?, worktreePath: String,
                             git: any GitRunning, worker: Bool = false, readOnly: Bool = false, promptFile: String = "first-prompt.md", publishing: Bool = false, resuming: String? = nil, sessionBundle: SessionBundle? = nil) throws -> String {
        var parts = invocation(agent: agent, model: model, reasoning: reasoning, worker: worker, readOnly: readOnly, publishing: publishing, resuming: resuming, sessionBundle: sessionBundle)
        if let prompt = prompt.map(normalized), !prompt.isEmpty {
            parts += agent.harness.promptFlag.map(shellWord)
            if readsFromFile(prompt, after: parts) {
                let dir = worktreePath + "/.aiterm"
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try prompt.write(toFile: dir + "/" + promptFile, atomically: true, encoding: .utf8)
                excludeAitermDirectory(worktreePath: worktreePath, git: git)
                parts.append("\"$(command cat .aiterm/\(promptFile))\"")
            } else {
                parts.append(shellQuote(prompt))
            }
        }
        return parts.joined(separator: " ")
    }

    /// A pasted Windows line ending is a newline, not the CR that would accept the line early.
    private static func normalized(_ prompt: String) -> String { prompt.replacingOccurrences(of: "\r\n", with: "\n") }

    /// Whether the command reads `prompt` from `.aiterm/first-prompt.md` instead of carrying it.
    /// An inline prompt is typed into the terminal, where quoting does not stop a control character
    /// acting as a keystroke: TAB completes, CR accepts the line, ESC, ^C, ^D, ^U, ^W, ^R and DEL
    /// edit it. Only a newline is safe — inside the quotes, zsh just continues the line. The length
    /// is the whole typed command's, `invocation` and quoting included, against `inlineLimit`.
    private static func readsFromFile(_ prompt: String, after invocation: [String]) -> Bool {
        (invocation + [shellQuote(prompt)]).joined(separator: " ").utf8.count > inlineLimit
            || prompt.unicodeScalars.contains { $0 != "\n" && ($0.value < 0x20 || $0.value == 0x7F) }
    }

    /// Best-effort addition of `.aiterm/` to the worktree's repository exclude file.
    /// A worktree's own `info/exclude` lives in the *common* dir, so we resolve the actual file
    /// via `git rev-parse --git-path info/exclude` run in the worktree, rather than assuming
    /// `<worktreePath>/.git/info/exclude` (which is a file, not a directory, in a worktree
    /// checkout). This must never fail command building, so every step here is best-effort:
    /// a plain (non-repo) temp directory, like the one `testLongPromptGoesToFile` uses, is fine.
    /// The resolution and the append are ``ExcludeFile``'s, shared with a new worktree's.
    private static func excludeAitermDirectory(worktreePath: String, git: any GitRunning) {
        guard let excludeURL = ExcludeFile.url(forWorktreeOrRepo: worktreePath, git: git) else { return }
        Log.git.attempt("Adding .aiterm/ to \(excludeURL.path)") { try ExcludeFile.append(".aiterm/", to: excludeURL) }
    }

    public static func composePrompt(userText: String?, ticket: JiraTicket?, appendTicket: Bool,
                                     request: MergeRequest? = nil, appendRequest: Bool = false) -> String? {
        let prompt = SignalWork(prompt: userText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                ticketDescription: appendTicket, requestDescription: appendRequest)
            .workerPrompt(ticket: ticket?.description, request: request?.description)
        return prompt.isEmpty ? nil : prompt
    }
}
