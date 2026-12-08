import Foundation

/// Per-harness runtime configuration carried neutrally through the app and Core. Today only Claude
/// Code honors an environment-driven configuration directory (`CLAUDE_CONFIG_DIR`).
public struct HarnessConfig: Sendable {
    public var claude: ClaudeConfig

    public init(claude: ClaudeConfig = ClaudeConfig()) {
        self.claude = claude
    }

    public static let loginShell = HarnessConfig(claude: .loginShell)
}
