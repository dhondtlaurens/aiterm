import Foundation

/// Per-harness runtime configuration carried neutrally through the app and Core.
public struct HarnessConfig: Sendable {
    public var claude: ClaudeConfig
    public var codex: CodexConfig

    public init(claude: ClaudeConfig = ClaudeConfig(), codex: CodexConfig = CodexConfig()) {
        self.claude = claude
        self.codex = codex
    }

    public static let loginShell = HarnessConfig(claude: .loginShell, codex: .loginShell)
}
