import AiTermTestSupport
import Testing
import Foundation
@testable import AiTermCore

/// The version each agent CLI installed here reports, read from its `--version` in the login shell once,
/// and again when its executable changes or a launch explicitly retries an unavailable result.
@Suite struct AgentVersionsTests {
    @Test func eachVersionLineReadsAsItsNumber() {
        let output = "banner from .zshrc\nclaude\t2.1.301 (Claude Code)\ncodex\tcodex-cli 0.160.0\npi\t\n"
        #expect(AgentVersions.versions(in: output) == [.claude: "2.1.301", .codex: "0.160.0"])
    }

    @Test func theShellIsAskedOnceUntilAnExecutableChanges() throws {
        let folder = try ScratchFolder.make("aiterm-versions-")
        let codex = folder.appendingPathComponent("codex")
        try Data("v1".utf8).write(to: codex)
        let asked = Counter()
        let versions = AgentVersions(executables: { ["codex": codex.path] }, shell: { query in
            asked.add()
            #expect(query.contains(AgentCommand.shellQuote(codex.path) + " --version"))
            return "codex\tcodex-cli 0.\(asked.count).0\n"
        })
        #expect(versions.current([.codex]) == [.codex: "0.1.0"])
        #expect(versions.current([.codex]) == [.codex: "0.1.0"] && asked.count == 1)
        try Data("version two".utf8).write(to: codex)
        #expect(versions.current([.codex]) == [.codex: "0.2.0"], "an update rewrote it")
        #expect(AgentVersions(executables: { nil }, shell: { _ in "codex\t0.1.0" }).current([.codex]).isEmpty, "no login shell")
        let failing = Counter()
        let broken = AgentVersions(executables: { ["codex": codex.path] }, shell: { _ in failing.add(); return nil })
        #expect(broken.current([.codex]).isEmpty && broken.current([.codex]).isEmpty && failing.count == 1, "a failed shell isn't asked again")
    }

    @Test func aLaunchCanRetryAnUnavailableVersionWithoutChangingNormalCaching() throws {
        let folder = try ScratchFolder.make("aiterm-versions-")
        let claude = folder.appendingPathComponent("claude")
        try Data("unchanged".utf8).write(to: claude)
        let asked = Counter()
        let versions = AgentVersions(executables: { ["claude": claude.path] }, shell: { _ in
            asked.add()
            return asked.count == 1 ? nil : "claude\t2.1.295 (Claude Code)\n"
        })
        #expect(versions.current([.claude]).isEmpty)
        #expect(versions.current([.claude]).isEmpty && asked.count == 1)
        #expect(versions.current([.claude], retryUnavailable: true) == [.claude: "2.1.295"])
        #expect(versions.current([.claude], retryUnavailable: true) == [.claude: "2.1.295"] && asked.count == 2)
        #expect(versions.current([.claude]) == [.claude: "2.1.295"] && asked.count == 2)
    }

    /// A version manager's shim keeps its path and its stamp across an upgrade, so only a read that
    /// bypasses the cache sees the new version; it then becomes what ordinary reads answer.
    @Test func aRefreshReadsPastTheCacheAndKeepsWhatItRead() throws {
        let folder = try ScratchFolder.make("aiterm-versions-refresh-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let shim = folder.appendingPathComponent("claude")
        try Data("unchanged shim".utf8).write(to: shim)
        let asked = Counter()
        let versions = AgentVersions(executables: { ["claude": shim.path] }, shell: { _ in
            asked.add()
            return asked.count == 1 ? "claude\t2.1.290 (Claude Code)\n" : "claude\t2.1.301 (Claude Code)\n"
        })
        #expect(versions.current([.claude]) == [.claude: "2.1.290"])
        #expect(versions.current([.claude], retryUnavailable: true) == [.claude: "2.1.290"] && asked.count == 1,
                "the upgrade left the shim's stamp as it was")
        #expect(versions.current([.claude], refresh: true) == [.claude: "2.1.301"] && asked.count == 2)
        #expect(versions.current([.claude]) == [.claude: "2.1.301"] && asked.count == 2)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    @Test func anExplicitRetryRecoversAFailedReadWithoutAnExecutableChange() throws {
        let folder = try ScratchFolder.make("aiterm-versions-retry-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("claude")
        try Data("same binary".utf8).write(to: executable)
        let calls = Counter()
        let versions = AgentVersions(executables: { ["claude": executable.path] }, shell: { _ in
            calls.add()
            return calls.count == 1 ? nil : "claude\t2.1.301 (Claude Code)\n"
        })
        #expect(versions.current([.claude]).isEmpty)
        #expect(versions.current([.claude]).isEmpty && calls.count == 1)
        #expect(versions.current([.claude], retryUnavailable: true) == [.claude: "2.1.301"])
        #expect(versions.current([.claude]) == [.claude: "2.1.301"] && calls.count == 2)
    }
}
