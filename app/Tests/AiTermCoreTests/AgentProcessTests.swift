import Testing
import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#endif
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite(.blocking) struct AgentProcessTests {
    /// A script that starts a grandchild sleeping forever, writes its pid, then sleeps itself.
    private func forkingScript() throws -> (script: String, pidFile: String) {
        let dir = try GitFixture.folder("agentprocess-")
        let pidFile = dir + "/grandchild.pid"
        let script = dir + "/agent.sh"
        // Replace the shell so it cannot print a foreground job's termination
        // to the stderr stream under test. The background child stays in the group.
        try "#!/bin/sh\n/bin/sleep 600 &\necho $! > '\(pidFile)'\necho started\nexec /bin/sleep 600\n"
            .write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        return (script, pidFile)
    }

    /// Running: neither gone nor dying. A killed process is not gone at once, and on a loaded host
    /// it can take seconds: it is first "working on exiting" (P_WEXIT), then a zombie until its
    /// parent (launchd, for an orphan) reaps it. `kill(pid, 0)` succeeds throughout, but such a
    /// process runs nothing more.
    private func alive(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        return Int32(info.kp_proc.p_stat) != SZOMB && info.kp_proc.p_flag & P_WEXIT == 0
    }

    private func pid(in file: String) -> pid_t? {
        (try? String(contentsOfFile: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    @Test func runsInTheGivenDirectoryAndReturnsOutput() async throws {
        let dir = try GitFixture.folder("agentprocess-cwd-")
        let out = try await AgentProcess.run("/bin/pwd", [], environment: [:], in: dir, timeout: .seconds(10))
        #expect(out.status == 0)
        // `pwd` says where it really is: /private/var/…, where the fixture's folder says /var/….
        let real = realpath(dir, nil).map { String(cString: $0) }
        #expect(out.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == real)
    }

    @Test func aTimeoutKillsTheWholeGroup() async throws {
        let (script, pidFile) = try forkingScript()
        let out = try await AgentProcess.run("/bin/sh", [script], environment: [:], in: "/", timeout: .milliseconds(800))
        #expect(out.timedOut)
        let grandchild = try #require(pid(in: pidFile))
        #expect(!alive(grandchild), "the grandchild went with the group")
    }

    @Test func cancellingKillsTheWholeGroupBeforeReturning() async throws {
        let (script, pidFile) = try forkingScript()
        let task = Task { try await AgentProcess.run("/bin/sh", [script], environment: [:], in: "/", timeout: .seconds(60)) }
        await eventually(describing: "the script's grandchild pid") { pid(in: pidFile) != nil }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let grandchild = try #require(pid(in: pidFile))
        #expect(!alive(grandchild))
    }

    /// A long-lived child's stderr lines arrive as written, its environment is the one given, and terminating it ends
    /// its whole group before `ended` returns.
    @Test func aStartedChildStreamsStderrAndEndsWithItsGroup() async throws {
        let (script, pidFile) = try forkingScript()
        let lines = Mutex<[String]>([])
        let running = try AgentProcess.start("/bin/sh", ["-c", "echo \"one $GREETING\" >&2; echo two >&2; exec /bin/sh '\(script)'"],
                                             environment: ["GREETING": "hi"], in: "/") { line in lines.withLock { $0.append(line) } }
        await eventually(describing: "the script's grandchild pid") { pid(in: pidFile) != nil }
        await eventually(describing: "both stderr lines") { lines.withLock { $0 } == ["one hi", "two"] }
        running.terminate()
        let status = await running.ended()
        #expect(status != 0)
        #expect(lines.withLock { $0 } == ["one hi", "two"])
        let grandchild = try #require(pid(in: pidFile))
        #expect(!alive(grandchild), "the grandchild went with the group")
    }

    @Test func theTerminalsIdentityIsNotPassedOn() async throws {
        setenv("ITERM_SESSION_ID", "w0t0p0:SPIKE", 1)
        defer { unsetenv("ITERM_SESSION_ID") }
        let out = try await AgentProcess.run("/usr/bin/env", [], environment: [:], in: "/", timeout: .seconds(10))
        #expect(!out.stdout.contains("ITERM_SESSION_ID"))
    }

    @Test func outputPastTheLimitIsCut() async throws {
        let out = try await AgentProcess.run("/bin/sh", ["-c", "head -c 3000000 /dev/zero | tr '\\0' x"],
                                             environment: [:], in: "/", timeout: .seconds(20), outputLimit: 1_000_000)
        #expect(out.stdout.utf8.count == 1_000_000)
        #expect(out.stdoutTruncated)
    }

    @Test func aJobLeftInTheBackgroundDoesNotOutliveANormalExit() async throws {
        let dir = try GitFixture.folder("agentprocess-bg-")
        let pidFile = dir + "/grandchild.pid", script = dir + "/agent.sh"
        try "/bin/sleep 600 &\necho $! > '\(pidFile)'\nexit 0\n".write(toFile: script, atomically: true, encoding: .utf8)
        let out = try await AgentProcess.run("/bin/sh", [script], environment: [:], in: "/", timeout: .seconds(60))
        #expect(out.status == 0 && !out.timedOut)
        let grandchild = try #require(pid(in: pidFile))
        #expect(!alive(grandchild), "the background job went with the run")
    }

    @Test func aGroupThatIgnoresTermIsKilledAfterTheGrace() async throws {
        let dir = try GitFixture.folder("agentprocess-term-")
        let pidFile = dir + "/grandchild.pid", script = dir + "/agent.sh"
        try "trap '' TERM\n/bin/sleep 600 &\necho $! > '\(pidFile)'\nwhile :; do /bin/sleep 1; done\n"
            .write(toFile: script, atomically: true, encoding: .utf8)
        let task = Task { try await AgentProcess.run("/bin/sh", [script], environment: [:], in: "/", timeout: .seconds(60)) }
        await eventually(describing: "the script's grandchild pid") { pid(in: pidFile) != nil }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let grandchild = try #require(pid(in: pidFile))
        #expect(!alive(grandchild), "SIGKILL reached what ignored SIGTERM")
    }

    @Test func aChildThatExitsAtOnceIsNotHeldByItsTimeout() async throws {
        let start = ContinuousClock.now
        let out = try await AgentProcess.run("/usr/bin/true", [], environment: [:], in: "/", timeout: .seconds(600))
        #expect(out.status == 0 && !out.timedOut)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func aTaskCancelledBeforeItStartsLeavesNothingRunning() async throws {
        let task = Task {
            while !Task.isCancelled { try await Task.sleep(for: .milliseconds(1)) }
            return try await AgentProcess.run("/bin/sleep", ["600"], environment: [:], in: "/", timeout: .seconds(600))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

/// Not `.blocking`: that trait gives every task a thread of its own, which would hide a run that
/// parks one.
@Suite struct AgentProcessPoolTests {
    /// Runs jobs one at a time on a single thread: a stand-in for a cooperative pool of width one,
    /// which nothing else in the test run shares. A job that blocks holds all of it.
    private final class OneThread: TaskExecutor {
        private let queue = DispatchQueue(label: "AgentProcessPoolTests.OneThread")
        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job), executor = asUnownedTaskExecutor()
            queue.async { job.runSynchronously(on: executor) }
        }
    }

    @Test func manyLongRunsHoldNoPoolThread() async throws {
        // Every child must start before any may exit. This proves overlap without confusing a
        // busy machine's elapsed time with a parked executor thread.
        let executor = OneThread()
        let folder = try ScratchFolder.make("agent-process-overlap-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let release = folder.appendingPathComponent("release")
        let script = #"""
        : > "$1/started-$2"
        while [ ! -e "$1/release" ]; do /bin/sleep 0.02; done
        """#
        let running = Task {
            try await withTaskExecutorPreference(executor) {
                try await withThrowingTaskGroup(of: ProcessOutput.self) { group in
                    for index in 0..<8 {
                        group.addTask {
                            try await AgentProcess.run("/bin/sh", ["-c", script, "overlap", folder.path, String(index)],
                                                       environment: [:], in: folder.path, timeout: .seconds(60))
                        }
                    }
                    for try await output in group { #expect(output.status == 0) }
                }
            }
        }
        // Release even on failure, so an intentionally blocking regression can finish and report.
        defer { try? Data().write(to: release); running.cancel() }
        await eventually(describing: "all eight children to start before any is released") {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("started-") }.count == 8
        }
        try Data().write(to: release)
        try await running.value
    }
}
