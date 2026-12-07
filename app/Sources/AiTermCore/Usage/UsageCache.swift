import Foundation

/// The last usage readings the app had, kept so a restart does not empty the footer. Claude's and Antigravity's
/// readings reach AiTerm only through their status lines, which tick on a change of state, so after a relaunch an
/// idle tab would leave their rows saying "No usage data yet" for as long as it stays idle (7 Dec 2026). Codex's
/// come back on their own, from its rollout files, and are kept too.
///
/// A cache, not the saved workspace: no file is no reading, and so is one this build cannot read, logged and replaced
/// by the next save, so it needs no update script. A retrieval failure is about the run that had it and is not kept.
public struct UsageCache: Sendable {
    public var load: @Sendable () -> UsageSnapshot
    public var save: @Sendable (UsageSnapshot) -> Void

    public init(load: @escaping @Sendable () -> UsageSnapshot, save: @escaping @Sendable (UsageSnapshot) -> Void) {
        self.load = load
        self.save = save
    }

    /// Keeps nothing: what a test and a snapshot use, so neither reads nor writes the person's file.
    public static let none = UsageCache(load: { .empty }, save: { _ in })

    /// The readings at `url`, written whole and atomically.
    public static func file(_ url: URL) -> UsageCache {
        UsageCache(
            load: {
                // No file is the first launch, not a failure; any other read or decode failure is logged.
                guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
                return Log.workspace.attempt("reading the last usage readings at \(url.path)") {
                    try JSONDecoder().decode(UsageSnapshot.self, from: Data(contentsOf: url))
                } ?? .empty
            },
            save: { snapshot in
                var kept = snapshot
                kept.claude?.retrievalFailure = nil
                kept.codex?.retrievalFailure = nil
                kept.agy?.retrievalFailure = nil
                Log.workspace.attempt("saving the last usage readings at \(url.path)") {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONEncoder().encode(kept).write(to: url, options: .atomic)
                }
            })
    }
}
