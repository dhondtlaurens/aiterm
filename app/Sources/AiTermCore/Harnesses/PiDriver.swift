import Foundation

/// PI's driver: an extension AiTerm owns outright in `~/.pi/agent/extensions/`, beside any other
/// tool's. It is AiTerm's when its first line carries the schema marker.
struct PiDriver: HarnessDriver {
    static let path = ".pi/agent/extensions/aiterm-status.ts"
    static let schemaVersion = 10
    /// The first schema whose global copy yields under `AITERM_SESSION_BUNDLE`, whatever schema came after it.
    private static let yieldingSchema = 9
    private static let markerPrefix = "// AiTerm PI extension schema: "
    /// Replaced with the per-user socket path encoded as one JSON string literal.
    static let socketPlaceholder = "__AITERM_HOOK_SOCKET__"
    /// Replaced with `false` for global installs and `true` for per-session `-e` bundles.
    static let sessionBundlePlaceholder = "__AITERM_SESSION_BUNDLE__"

    let home: URL
    let endpoint: HookEndpoint
    /// The bundled extension, with `socketPlaceholder` and `sessionBundlePlaceholder` where their values go.
    let source: String

    static func render(source: String, endpoint: HookEndpoint, sessionBundle: Bool) -> String {
        source
            .replacingOccurrences(of: socketPlaceholder,
                                  with: String(decoding: try! JSONEncoder().encode(endpoint.socketPath), as: UTF8.self))
            .replacingOccurrences(of: sessionBundlePlaceholder, with: sessionBundle ? "true" : "false")
    }

    /// True when `text` is an un-repaired legacy AiTerm Pi extension (schema < 9, which does not
    /// check `AITERM_SESSION_BUNDLE`) already targeting `endpoint`: launching without `-e` preserves
    /// single-queue ordering until Repair upgrades the global copy.
    static func isLegacyOwned(_ text: String, targeting endpoint: HookEndpoint) -> Bool {
        guard let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init),
              firstLine.hasPrefix(markerPrefix),
              let version = Int(firstLine.dropFirst(markerPrefix.count)),
              version < yieldingSchema else { return false }
        let encodedEndpoint = String(decoding: try! JSONEncoder().encode(endpoint.socketPath), as: UTF8.self)
        return text.contains(encodedEndpoint)
    }

    /// What Install writes, and a current file matches exactly.
    private var installed: String { Self.render(source: source, endpoint: endpoint, sessionBundle: false) }

    var file: UserConfigFile { UserConfigFile(home: home, Self.path) }

    /// A file that is there: foreign without the marker, outdated at another schema, and invalid
    /// when its marker is broken or, given the bundled `expected` source, its body differs.
    static func state(of text: String, expected: String?) -> HarnessIntegrationState {
        guard let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init),
              firstLine.hasPrefix(markerPrefix) else { return .foreign }
        guard let version = Int(firstLine.dropFirst(markerPrefix.count)) else { return .invalidOwned }
        guard version == schemaVersion else { return .outdated }
        if let expected, text != expected { return .invalidOwned }
        return .current
    }

    func probe() -> DriverProbe {
        let file = self.file
        return file.readText().probe(file) { text in
            var state = Self.state(of: text, expected: installed)
            // Another installed endpoint is outdated, rather than a corrupted owned source.
            if state == .invalidOwned, isInstalled(forSomeEndpoint: text) { state = .outdated }
            return state == .foreign ? .foreign(file) : DriverProbe(state)
        }
    }

    /// Whether this is the owned source with a different JSON-encoded endpoint.
    private func isInstalled(forSomeEndpoint text: String) -> Bool {
        let base = source.replacingOccurrences(of: Self.sessionBundlePlaceholder, with: "false")
        let pattern = #"\A"# + base.components(separatedBy: Self.socketPlaceholder)
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: #""(?:[^"\\]|\\.)*""#) + #"\z"#
        // Every part of `source` is escaped, so the pattern always compiles.
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return false }
        return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func install() throws {
        guard source.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
                == Self.markerPrefix + String(Self.schemaVersion) else {
            throw HarnessDriverError.invalidSource
        }
        let file = self.file
        switch file.readText() {
        case .refused(let reason): throw file.refusal(reason)
        case .present(let text) where Self.state(of: text, expected: nil) == .foreign:
            throw HarnessDriverError.foreign(path: file.displayPath)
        case .missing, .present: break
        }
        try file.write(Data(installed.utf8))
    }

    func test(with client: HarnessTestClient) async -> HarnessTestResult {
        await client.testPi(extensionPath: file.url.path)
    }
}
