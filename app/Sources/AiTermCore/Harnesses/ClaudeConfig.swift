import Foundation
import Synchronization

/// Claude's user-level paths. The live value comes from the login shell, never Finder's
/// environment. Defaults and test homes do not start a shell.
public struct ClaudeConfig: Sendable {
    /// Result of resolving `CLAUDE_CONFIG_DIR` for a profile-sensitive check.
    enum Resolution: Equatable, Sendable {
        /// Login shell (or explicit test override) answered: `nil` means default `~/.claude` / `~/.claude.json`.
        case resolved(String?)
        /// The login shell failed or timed out, so `CLAUDE_CONFIG_DIR` is unknown.
        case unavailable
    }

    private let resolveBlock: @Sendable () -> Resolution

    public init(_ value: String? = nil) {
        let normalized = value.nonEmpty
        self.resolveBlock = { .resolved(normalized) }
    }

    private init(resolve: @escaping @Sendable () -> Resolution) {
        self.resolveBlock = resolve
    }

    /// Resolved lazily off the main actor by the first reader, then fixed for this app launch once a
    /// login shell has answered.
    public static let loginShell = loginShell(LoginShellLocator.shared)

    /// `locator`'s answer, asked by the first reader and kept once a shell has given one. A shell that
    /// failed or ran out of time returns `.unavailable` and is not cached so the next reader asks again.
    static func loginShell(_ locator: LoginShellLocator) -> ClaudeConfig {
        let kept = Kept()
        return ClaudeConfig(resolve: {
            if let value = kept.value.withLock({ $0 }) { return .resolved(value) }
            guard let answers = locator.current() else { return .unavailable }
            let value = answers.claudeConfigDirectory.nonEmpty
            kept.value.withLock { $0 = .some(value) }
            return .resolved(value)
        })
    }

    private final class Kept: Sendable { let value = Mutex<String??>(nil) }

    func resolve() -> Resolution { resolveBlock() }

    private var override: String? {
        switch resolveBlock() {
        case .resolved(let value): return value.nonEmpty
        case .unavailable: return nil
        }
    }

    public func directory(home: URL) -> URL {
        Self.directory(home: home, override: override)
    }

    static func directory(home: URL, override: String?) -> URL {
        guard let path = override.nonEmpty else { return home.appendingPathComponent(".claude") }
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: home).standardizedFileURL
    }

    func settingsURL(home: URL) -> URL { directory(home: home).appendingPathComponent("settings.json") }

    /// Claude moves its global state inside an explicitly configured directory, even if that
    /// directory is ~/.claude. Without an override the historical ~/.claude.json remains in use.
    public func globalJSON(home: URL) -> URL {
        Self.globalJSON(home: home, override: override)
    }

    static func globalJSON(home: URL, override: String?) -> URL {
        (override.nonEmpty == nil ? home : directory(home: home, override: override)).appendingPathComponent(".claude.json")
    }
}
