import Foundation

/// Per-harness runtime configuration carried neutrally through the app and Core.
public struct HarnessConfig: Sendable {
    public var claude: ClaudeConfig
    public var codex: CodexConfig

    public init(claude: ClaudeConfig = ClaudeConfig(), codex: CodexConfig = CodexConfig()) {
        self.claude = claude
        self.codex = codex
    }

    /// A failed login-shell lookup says nothing about whether a transcript
    /// exists. The next verification must retry instead of invalidating it.
    public func transcriptProfileAvailable(for agent: AgentKind) -> Bool {
        switch agent {
        case .claude: claude.resolve() != .unavailable
        case .codex: codex.resolve() != .unavailable
        case .agy, .pi: true
        }
    }

    /// One profile for the lifetime of a supervisor and all its children.
    public struct HelperProfile: Sendable {
        public let claudeDirectory: String
        let environment: [String: String]
    }

    /// The daemon cannot change rollout roots after launch. Retry unanswered
    /// lookups before starting it instead of treating a timeout as a default.
    public func helperProfile(home: URL) async throws -> HelperProfile {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let profile = await BackgroundWork.run { () -> HelperProfile? in
                guard let directory = claude.resolvedDirectory(home: home),
                      let sessions = codex.sessions(home: home) else { return nil }
                return HelperProfile(claudeDirectory: directory.path, environment: ["AITERM_CODEX_SESSIONS": sessions.path])
            }
            if let profile { return profile }
            try await Task.sleep(for: .seconds(Backoff.delay(attempt: attempt)))
            attempt += 1
        }
    }

    public static let loginShell = HarnessConfig(claude: .loginShell, codex: .loginShell)
}
