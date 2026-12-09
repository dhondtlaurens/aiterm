import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// The real Oracle on the real Antigravity CLI, through `OracleRunner` and the app's own invocation. The check needs
/// a worktree's git files read: the main checkout's branch is a random name the prompt never gives, found only in the
/// worktree's `.git` file and the main repository's `.git/HEAD`. Antigravity's print mode cannot ask before it reads
/// there, so without the Oracle's read allow it denies the read, cancels the run and answers nothing. It reads
/// freely under the temporary folder, so the repository is made in the checkout's ignored `build/` folder instead.
///
/// Opt-in with `AITERM_LIVE_ORACLE=1`: it runs agy, signed in, and spends quota. Blocking: it runs git.
@Suite(.serialized, .blocking, .enabled(if: ProcessInfo.processInfo.environment["AITERM_LIVE_ORACLE"] == "1"))
struct OracleLiveTests {
    final class Stdout: Sendable { let text = Mutex("") }

    /// The checkout's `build/` folder, which git ignores: under the home folder, where agy asks before a git read.
    private static let build = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("build")

    @Test func anAntigravityOracleReadsAWorktreesGitFilesAndAnswers() async throws {
        let root = Self.build.appendingPathComponent("oracle-live-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo"), operatorFolder = root.appendingPathComponent("operator")
        let worktree = repo.appendingPathComponent(".worktrees/feature")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: operatorFolder, withIntermediateDirectories: true)
        let branch = "probe-" + UUID().uuidString.prefix(8).lowercased()
        let git = GitRunner.hermetic()
        try git.run(["init", "-q", "-b", branch], in: repo.path)
        try Data("probe\n".utf8).write(to: repo.appendingPathComponent("README.md"))
        try git.run(["add", "README.md"], in: repo.path)
        try git.run(["commit", "-q", "-m", "init"], in: repo.path)
        try git.run(["worktree", "add", "-q", "-b", "feature", worktree.path], in: repo.path)

        let stdout = Stdout()
        let runner = OracleRunner(locate: HeadlessRun.live.locate, run: { executable, arguments, environment, directory, timeout in
            let output = try await HeadlessRun.live.run(executable, arguments, environment, directory, timeout)
            stdout.text.withLock { $0 = output.stdout }
            return output
        })
        let prompt = try OracleLaunch.Question.workerAnswer(
            question: "Which branch is the main checkout of the repository at \(repo.path) on? I work in its worktree at \(worktree.path).",
            workerMessage: "Before I rebase, I need the branch the main checkout is on.",
            proposal: "The main checkout is on the branch main.",
            brief: "Work in the worktree at \(worktree.path). Read the repository's git files to check; you cannot run commands."
        ).prompt(discussion: [])
        let setting = OracleSetting(isOn: true, agent: .agy, model: "gemini-4-neon", reasoning: "high")

        let verdict = await runner.ask(setting, prompt: prompt, folder: operatorFolder, projects: [repo.path])
        let raw = stdout.text.withLock { $0 }
        print("agy stdout: \(raw)")
        print("verdict: \(verdict)")
        #expect(!raw.contains("denied_actions"), "agy denied an action, which cancels its run")
        guard case .critique(let answer) = verdict else {
            Issue.record("The Oracle gave no answer: \(verdict)")
            return
        }
        #expect(answer.contains(branch), "the answer must name the branch only the git files hold")
    }
}
