import Foundation

/// Claude's user-level paths. The live value comes from the login shell, never Finder's
/// environment. Defaults and test homes do not start a shell.
public struct ClaudeConfig: Sendable {
    private let profile: HarnessDirectory

    public init(_ value: String? = nil) { profile = HarnessDirectory(value) }
    private init(profile: HarnessDirectory) { self.profile = profile }

    public static let loginShell = loginShell(LoginShellLocator.shared)

    static func loginShell(_ locator: LoginShellLocator) -> ClaudeConfig {
        ClaudeConfig(profile: HarnessDirectory(locator) { $0.claudeConfigDirectory })
    }

    func resolve() -> HarnessDirectory.Resolution { profile.resolve() }

    public func directory(home: URL) -> URL {
        Self.directory(home: home, override: profile.path)
    }

    static func directory(home: URL, override: String?) -> URL {
        HarnessDirectory.directory(home: home, override: override, fallback: ".claude")
    }

    func resolvedDirectory(home: URL) -> URL? {
        guard case .resolved(let path) = resolve() else { return nil }
        return Self.directory(home: home, override: path)
    }

    func settingsURL(home: URL) -> URL { directory(home: home).appendingPathComponent("settings.json") }

    /// Claude moves its global state inside an explicitly configured directory, even if that
    /// directory is ~/.claude. Without an override the historical ~/.claude.json remains in use.
    public func globalJSON(home: URL) -> URL {
        Self.globalJSON(home: home, override: profile.path)
    }

    static func globalJSON(home: URL, override: String?) -> URL {
        (override.nonEmpty == nil ? home : directory(home: home, override: override)).appendingPathComponent(".claude.json")
    }
}
