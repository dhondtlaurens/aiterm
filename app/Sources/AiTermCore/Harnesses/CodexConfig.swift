import Foundation

/// Codex's user-level paths (`CODEX_HOME`). The live value comes from the login shell, never
/// Finder's environment. Defaults and test homes do not start a shell.
public struct CodexConfig: Sendable {
    private let profile: HarnessDirectory

    public init(_ value: String? = nil) { profile = HarnessDirectory(value) }
    private init(profile: HarnessDirectory) { self.profile = profile }

    public static let loginShell = loginShell(LoginShellLocator.shared)

    static func loginShell(_ locator: LoginShellLocator) -> CodexConfig {
        CodexConfig(profile: HarnessDirectory(locator) { $0.environment["CODEX_HOME"] })
    }

    func resolve() -> HarnessDirectory.Resolution { profile.resolve() }

    public func directory(home: URL) -> URL {
        Self.directory(home: home, override: profile.path)
    }

    static func directory(home: URL, override: String?) -> URL {
        HarnessDirectory.directory(home: home, override: override, fallback: ".codex")
    }

    /// Only a successful login-shell lookup can select a profile, including the default.
    func resolvedDirectory(home: URL) -> URL? {
        guard case .resolved(let path) = resolve() else { return nil }
        return Self.directory(home: home, override: path)
    }

    func modelCache(home: URL) -> URL? {
        resolvedDirectory(home: home)?.appendingPathComponent("models_cache.json")
    }

    func sessions(home: URL) -> URL? {
        resolvedDirectory(home: home)?.appendingPathComponent("sessions")
    }
}
