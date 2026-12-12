import Foundation

/// Codex's driver: command hooks for its lifecycle events and an MCP server for `Stop`, merged into
/// `~/.codex/config.toml` between marker comments, every other byte of the file kept.
struct CodexDriver: HarnessDriver {
    static let configPath = ".codex/config.toml"

    let home: URL, endpoint: HookEndpoint
    let runtime: HookClientRuntime
    var codexConfig = CodexConfig()

    private static let unavailable = "Could not resolve Codex’s configuration directory from the login shell."

    private var config: UserConfigFile? {
        guard let directory = codexConfig.resolvedDirectory(home: home) else { return nil }
        return UserConfigFile(home: home, url: directory.appendingPathComponent("config.toml"))
    }

    func probe() -> DriverProbe {
        guard let file = config else { return DriverProbe(state: .resourceUnavailable, explanation: Self.unavailable) }
        return file.readText().probe(file) { text in
            let parsed = TOMLStatements.parsed(text)
            if let reason = Self.unmergeable(text, parsed) { return .refused(file, reason) }
            if runtime.isUsable, CodexHookConfig.merge(text, endpoint: endpoint, runtime: CodexHookConfig.installedRuntime(in: text) ?? runtime, tables: parsed.tables) == text { return DriverProbe(.current) }
            return DriverProbe(CodexHookConfig.hasAiTermEntries(parsed.tables) ? .outdated : .missing)
        }
    }

    func install() throws {
        guard runtime.isUsable else { throw HarnessServiceError.resourceUnavailable("AiTerm’s Python client is unavailable.") }
        guard let file = config else { throw HarnessServiceError.resourceUnavailable(Self.unavailable) }
        let text = try file.readText().requiringReadable(file)
        if let text, let reason = Self.unmergeable(text, TOMLStatements.parsed(text)) { throw file.refusal(reason) }
        let merged = CodexHookConfig.merge(text, endpoint: endpoint, runtime: runtime)
        guard merged != text else { return }
        try file.backUp()
        try file.write(Data(merged.utf8))
    }

    func test(with client: HarnessTestClient) async -> HarnessTestResult { await client.testHTTP(endpoint: Harness.codex.hookEndpoint) }

    /// Why AiTerm's `[[hooks.<event>]]` tables cannot be appended to `text`, when they cannot.
    /// `parsed` is `text` parsed, which the caller has to hand anyway.
    private static func unmergeable(_ text: String, _ parsed: (tables: [TOMLStatements.Table], balanced: Bool)) -> String? {
        guard parsed.balanced else { return "cannot be parsed" }
        return CodexHookConfig.conflict(in: text, tables: parsed.tables).map { "sets \($0) in a form AiTerm cannot merge" }
    }
}
