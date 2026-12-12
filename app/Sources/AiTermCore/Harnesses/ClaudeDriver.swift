import Foundation

/// Claude Code's driver: protected command hooks for its lifecycle events and the status-line shim that carries
/// its usage, merged into `~/.claude/settings.json` beside whatever else is there (Emdash's hooks,
/// the user's own status line).
struct ClaudeDriver: HarnessDriver {

    let home: URL, endpoint: HookEndpoint, shimPath: String
    let runtime: HookClientRuntime
    var claudeConfig = ClaudeConfig()

    private static let unavailable = "Could not resolve Claude’s configuration directory from the login shell."

    private var settings: UserConfigFile? {
        guard let directory = claudeConfig.resolvedDirectory(home: home) else { return nil }
        return UserConfigFile(home: home, url: directory.appendingPathComponent("settings.json"))
    }

    func probe() -> DriverProbe {
        guard let file = settings else { return DriverProbe(state: .resourceUnavailable, explanation: Self.unavailable) }
        return file.read().probe(file) { data in
            let object: [String: Any]
            do throws(ClaudeSettings.Unmergeable) { object = try ClaudeSettings.mergeable(data) } catch { return .refused(file, error.reason) }
            // Runnable compatible resources from another installed bundle remain current.
            let installed = ClaudeSettings.installedStopCommand(in: object)
            if runtime.isUsable, let installed,
               let command = runtime.installedCommand(installed, endpoint: endpoint, route: Harness.claude.hookEndpoint),
               ClaudeSettings.isInstalled(object, hookCommand: command, shimPath: shimPath) {
                return DriverProbe(.current)
            }
            return DriverProbe(ClaudeSettings.isOwned(object, shimPath: shimPath) ? .outdated : .missing)
        }
    }

    func install() throws {
        guard runtime.isUsable else { throw HarnessServiceError.resourceUnavailable("AiTerm’s Python client is unavailable.") }
        guard let file = settings else { throw HarnessServiceError.resourceUnavailable(Self.unavailable) }
        let data = try file.read().requiringReadable(file)
        let result: (Data, originalStatusLine: [String: Any]?)
        do {
            result = try ClaudeSettings.merge(data, hookCommand: runtime.postCommand(endpoint: endpoint, route: Harness.claude.hookEndpoint), shimPath: shimPath)
        } catch let refusal as ClaudeSettings.Unmergeable {
            throw file.refusal(refusal.reason)
        }
        let (merged, original) = result
        // Save the person's original status line before settings point Claude at our shim.
        try StatusLineOriginal.record(before(original: original, data: data), home: home, agent: .claude)
        guard !ClaudeSettings.same(data, merged) else { return }
        try file.backUp()
        try file.write(merged)
    }

    /// The status line the file had: the user's own command when the merge set one aside, ours when
    /// `settings.json` still names our shim, whether or not it can run (the question is what the
    /// file says, not whether that shim works: a moved bundle would otherwise look like the user
    /// removing our status line, and the record of their real one would go), otherwise none.
    private func before(original: [String: Any]?, data: Data?) -> StatusLineOriginal.Before {
        if let command = original?["command"] as? String, !command.isEmpty { return .foreign(command) }
        if original == nil, ClaudeSettings.statusLineIsInstalled(data, shimPath: shimPath, isRunnable: { _ in true }) { return .ours }
        return .missing
    }

    func test(with client: HarnessTestClient) async -> HarnessTestResult { await client.testHTTP(endpoint: Harness.claude.hookEndpoint) }
}
