import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#endif

/// Per-session CLI adapter flags, environment variables, and optional stable launch wrapper
/// prepared under `AiTermPaths.sessionsDirectory(home:)` so AiTerm-launched tasks need no global
/// CLI configuration edits.
public struct SessionBundle: Equatable, Sendable {
    /// Extra CLI flags inserted right after the executable when launching inline (or inside
    /// `WorkerGuardLaunch`'s `launch-<agent>.sh`).
    public var arguments: [String]
    /// Environment variables exported for the launched harness (e.g. `AITERM_SESSION_BUNDLE=1`
    /// and optional `AITERM_STATUSLINE_ORIGINAL_FILE`).
    public var environment: [String: String]
    /// Optional stable `0700` shell helper script (e.g. `sessions/codex-launch.sh`) sourced as
    /// `. '<wrapper>' <args...>` when the raw flags exceed `AgentCommand.inlineLimit`.
    public var wrapperScript: String?
    /// When `true`, `arguments` already carry a merged `--settings` override (such as Antigravity's
    /// combined review-denials + `statusLine` settings), so any bare `--settings <value>` pair in
    /// the base invocation is stripped instead of passing two last-wins `--settings` flags.
    public var replacesSettingsFlag: Bool

    public init(arguments: [String] = [],
                environment: [String: String] = [:],
                wrapperScript: String? = nil,
                replacesSettingsFlag: Bool = false) {
        self.arguments = arguments
        self.environment = environment
        self.wrapperScript = wrapperScript
        self.replacesSettingsFlag = replacesSettingsFlag
    }

    public var isEmpty: Bool { arguments.isEmpty && environment.isEmpty && wrapperScript == nil }
}

/// Inputs a harness adapter uses to materialize its per-session bundle under `sessions/`.
public struct SessionBundleContext: Sendable {
    public let home: URL
    public let endpoint: HookEndpoint
    public let runtime: HookClientRuntime
    public let resources: HarnessResources
    public let config: HarnessConfig
    public let readOnly: Bool

    public init(home: URL,
                endpoint: HookEndpoint,
                runtime: HookClientRuntime,
                resources: HarnessResources,
                config: HarnessConfig = HarnessConfig(),
                readOnly: Bool = false) {
        self.home = home
        self.endpoint = endpoint
        self.runtime = runtime
        self.resources = resources
        self.config = config
        self.readOnly = readOnly
    }
}

/// Neutral per-session bundle provider plumbed into interactive launch paths (`TaskWorkflow`,
/// `TaskLauncher`, `WorkerGuardLaunch`, `SignalWorkerIO`). Defaults to `.none` in pure Core unit
/// tests so existing bare-command assertions stay untouched; `AppController` wires `.live(...)`.
public struct SessionBundleProvider: Sendable {
    private let prepareBlock: @Sendable (_ agent: AgentKind, _ readOnly: Bool) -> SessionBundle?
    private let unreadyReasonBlock: @Sendable (_ agent: AgentKind) -> String?

    public init(prepare: @escaping @Sendable (_ agent: AgentKind, _ readOnly: Bool) -> SessionBundle?,
                unreadyReason: @escaping @Sendable (_ agent: AgentKind) -> String? = { _ in nil }) {
        self.prepareBlock = prepare
        self.unreadyReasonBlock = unreadyReason
    }

    public static let none = SessionBundleProvider(prepare: { _, _ in nil }, unreadyReason: { _ in nil })

    /// Prepares the per-session bundle for `agent`. Blocking I/O: call off `@MainActor`.
    public func prepare(for agent: AgentKind, readOnly: Bool = false) -> SessionBundle? {
        prepareBlock(agent, readOnly)
    }

    /// Why `agent`'s per-session bundle cannot run unattended right now, or `nil` when ready.
    /// Blocking (may query the CLI): call off `@MainActor`.
    public func unreadyReason(for agent: AgentKind) -> String? {
        unreadyReasonBlock(agent)
    }

    public static func live(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        endpoint: HookEndpoint? = nil,
        runtime: @escaping @Sendable () -> HookClientRuntime?,
        resources: HarnessResources,
        config: HarnessConfig = HarnessConfig(),
        locate: @escaping @Sendable (String) -> String? = { LoginShellLocator.shared.locate($0) }
    ) -> SessionBundleProvider {
        live(home: home, endpoint: endpoint, runtime: runtime, loadResources: { resources }, config: config, locate: locate)
    }

    /// Loads `HarnessResources` lazily off `@MainActor` on first bundle preparation or readiness
    /// check, keeping `AppController.init` free of synchronous bundle I/O.
    public static func live(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        endpoint: HookEndpoint? = nil,
        runtime: @escaping @Sendable () -> HookClientRuntime?,
        resourceURL: URL? = Bundle.main.resourceURL,
        config: HarnessConfig = HarnessConfig(),
        locate: @escaping @Sendable (String) -> String? = { LoginShellLocator.shared.locate($0) }
    ) -> SessionBundleProvider {
        let cached = Mutex<HarnessResources?>(nil)
        return live(
            home: home,
            endpoint: endpoint,
            runtime: runtime,
            loadResources: {
                cached.withLock { value in
                    if let value { return value }
                    let loaded = HarnessResources.bundled(resourceURL: resourceURL)
                    value = loaded
                    return loaded
                }
            },
            config: config,
            locate: locate
        )
    }

    private static func live(
        home: URL,
        endpoint: HookEndpoint?,
        runtime: @escaping @Sendable () -> HookClientRuntime?,
        loadResources: @escaping @Sendable () -> HarnessResources,
        config: HarnessConfig,
        locate: @escaping @Sendable (String) -> String?
    ) -> SessionBundleProvider {
        let resolvedEndpoint = endpoint ?? HookEndpoint(home: home)
        return SessionBundleProvider(
            prepare: { agent, readOnly in
                let resources = loadResources()
                guard resources.installationAllowed, let rt = runtime(), rt.isUsable else { return nil }
                let context = SessionBundleContext(
                    home: home,
                    endpoint: resolvedEndpoint,
                    runtime: rt,
                    resources: resources,
                    config: config,
                    readOnly: readOnly
                )
                do {
                    return try agent.harness(config: config).prepareSessionBundle(context)
                } catch {
                    Log.harness.error("Preparing session bundle for \(agent.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            },
            unreadyReason: { agent in
                let resources = loadResources()
                guard resources.installationAllowed, let rt = runtime(), rt.isUsable else { return nil }
                return agent.harness(config: config).sessionBundleUnreadyReason(
                    home: home,
                    endpoint: resolvedEndpoint,
                    runtime: rt,
                    locate: locate
                )
            }
        )
    }
}

// MARK: - Shared harness bundle helpers

extension SessionBundle {
    /// Result of inspecting the user's existing `statusLine` read-only and preparing the session
    /// shim override (`sessions/<agent>-statusline-original.cmd`).
    struct PreparedStatusLine {
        /// The `statusLine` object to write into the session `--settings` file.
        let statusLine: [String: Any]
        /// Value for `AITERM_STATUSLINE_ORIGINAL_FILE`, or `nil` when the user's settings already
        /// point to AiTerm's shim (so the shim falls back to `$SUPPORT/statusline-original*.cmd`
        /// and never recurses onto itself).
        let originalFile: String?
    }

    /// Ensures `supportDirectory(home:)` exists (without group/other write bits when owned by us)
    /// and `sessionsDirectory(home:)` exists with `0700` permissions.
    @discardableResult
    static func ensureSessionsDirectory(home: URL) throws -> URL {
        let manager = FileManager.default
        let support = AiTermPaths.supportDirectory(home: home)
        try manager.createDirectory(at: support, withIntermediateDirectories: true)
        var info = stat()
        if lstat(support.path, &info) == 0,
           (info.st_mode & S_IFMT) == S_IFDIR,
           info.st_uid == geteuid(),
           (info.st_mode & 0o022) != 0 {
            try? manager.setAttributes([.posixPermissions: Int(info.st_mode & 0o777 & ~0o022)], ofItemAtPath: support.path)
        }
        let sessions = AiTermPaths.sessionsDirectory(home: home)
        try ensurePrivateDirectory(sessions)
        return sessions
    }

    /// Creates `url` (and parents) and ensures `url` is `0700`.
    static func ensurePrivateDirectory(_ url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Writes `data` atomically only when the destination is missing, has different bytes, or has
    /// different permissions (avoids unnecessary churn across concurrent launches).
    static func writeIfChanged(_ data: Data, to url: URL, permissions: Int = 0o600) throws {
        var info = stat()
        if lstat(url.path, &info) == 0,
           (info.st_mode & S_IFMT) == S_IFREG,
           Int(info.st_mode & 0o777) == permissions,
           let existing = try? Data(contentsOf: url),
           existing == data {
            return
        }
        try PrivateFile.write(data, to: url, permissions: permissions)
    }

    /// Shared read-only `statusLine` composition helper for Claude and Antigravity:
    /// - Foreign enabled `statusLine.command`: written to `sessions/<filename>` and pointed to by
    ///   `AITERM_STATUSLINE_ORIGINAL_FILE`; non-command keys (`padding`, `stack_with_default`, …)
    ///   are preserved.
    /// - Missing, empty, disabled, or unreadable `statusLine`: empty file written to
    ///   `sessions/<filename>` and pointed to by `AITERM_STATUSLINE_ORIGINAL_FILE` so the shim
    ///   never falls back to a stale global `$SUPPORT/statusline-original*.cmd`.
    /// - Already points to AiTerm's shim: `AITERM_STATUSLINE_ORIGINAL_FILE` left `nil` so the shim
    ///   falls back to `$SUPPORT/statusline-original*.cmd` and never recurses onto itself.
    static func prepareStatusLine(
        userSettingsData: Data?,
        shimPath: String,
        filename: String,
        home: URL,
        defaultPadding: Int? = nil,
        stackWithDefaultWhenMissing: Bool = false
    ) throws -> PreparedStatusLine {
        let sessions = try ensureSessionsDirectory(home: home)
        let originalURL = sessions.appendingPathComponent(filename)

        let settings = userSettingsData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let current = settings?["statusLine"] as? [String: Any]
        let command = (current?["command"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let enabled = current?["enabled"] as? Bool != false

        var line = current ?? [:]
        line["type"] = "command"
        line["command"] = shimPath
        if let defaultPadding, line["padding"] == nil {
            line["padding"] = defaultPadding
        }
        if stackWithDefaultWhenMissing {
            line["enabled"] = nil
        }

        if let command, ClaudeSettings.isOurShim(command, shimPath: shimPath) {
            return PreparedStatusLine(statusLine: line, originalFile: nil)
        }
        if let command, enabled {
            try writeIfChanged(Data(command.utf8), to: originalURL)
            return PreparedStatusLine(statusLine: line, originalFile: originalURL.path)
        }
        if stackWithDefaultWhenMissing, line["stack_with_default"] == nil {
            line["stack_with_default"] = true
        }
        try writeIfChanged(Data(), to: originalURL)
        return PreparedStatusLine(statusLine: line, originalFile: originalURL.path)
    }

    /// True when a harness's global hooks are complete and runnable for `endpoint` (independent of
    /// `statusLine`), and the installed `aiterm-hook.sh` comes from an older bundle (schema 1) that
    /// does not yet check `AITERM_SESSION_BUNDLE`: skipping redundant session hooks avoids
    /// double-firing every event while the global hooks already deliver to the same `endpoint`.
    static func globalHookLacksSessionSuppression(
        installedCommand: String?,
        hooksAreComplete: Bool,
        endpoint: HookEndpoint,
        route: String,
        timeout: String = "2",
        runtime: HookClientRuntime
    ) -> Bool {
        guard hooksAreComplete,
              let installedCommand,
              let script = runtime.installedHookScript(from: installedCommand, endpoint: endpoint, route: route, timeout: timeout) else {
            return false
        }
        return !HookClientRuntime.supportsSessionSuppression(at: script)
    }
}
