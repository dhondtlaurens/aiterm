import Testing
import Foundation
import Synchronization
@testable import AiTermCore
@testable import AiTermTestSupport

/// Reference-type box so the process-exit callback (fired on the supervisor's private queue) can
/// safely append to a shared array the test polls with `eventually`.
///
/// Unchecked because its stored `var` is mutable: every access holds `lock`.
private final class StateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _states: [DaemonSupervisor.State] = []

    /// Lock-protected snapshot; safe to read from the test's task while `append` runs on the
    /// supervisor's private queue.
    var states: [DaemonSupervisor.State] {
        lock.lock(); defer { lock.unlock() }; return _states
    }

    var runningCount: Int { states.count { if case .running = $0 { return true } else { return false } } }

    func append(_ state: DaemonSupervisor.State) {
        lock.lock(); defer { lock.unlock() }
        _states.append(state)
    }
}

/// The attempt numbers a supervisor asked its backoff about, in order, answering each with `delay`.
/// A test passes `delay` to say how long each wait is, and reads `attempts` to see which waits the
/// supervisor chose, rather than timing them.
private final class RecordedBackoff: Sendable {
    private let asked = Mutex<[Int]>([])
    let delay: @Sendable (Int) -> TimeInterval
    init(_ delay: @escaping @Sendable (Int) -> TimeInterval) { self.delay = delay }
    var attempts: [Int] { asked.withLock { $0 } }
    var backoff: @Sendable (Int) -> TimeInterval { { [self] attempt in asked.withLock { $0.append(attempt) }; return delay(attempt) } }
}

/// The bind deadline for a fake daemon that never opens its socket but must stay up for as long as
/// the test looks at it: under the parallel runner a test can outlast the real fifteen seconds.
private let neverAbandoned: TimeInterval = 3600

@Suite(.blocking) final class DaemonSupervisorTests {
    /// Every supervisor built here writes its daemon log into a throwaway directory: the default
    /// (`AiTermPaths.daemonLogURL`) is the real `~/Library/Application Support/AiTerm`, which the
    /// tests must not touch.
    let logDirectory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aiterm-log-\(UUID().uuidString)")
    var logURL: URL { logDirectory.appendingPathComponent("aitermd.log") }
    deinit { try? FileManager.default.removeItem(at: logDirectory) }

    /// Without the flag the helper runs osascript for its cookies, and each one bounced a second
    /// AiTerm icon in the Dock.
    @Test func testTheHelperAsksTheAppForItsCookies() {
        #expect(DaemonSupervisor.arguments(socketPath: "/tmp/s.sock", hookEndpoint: .fixture)
                == ["-m", "aitermd", "run", "--socket", "/tmp/s.sock", "--hook-socket", HookEndpoint.fixture.socketPath, "--cookies-from-app", "--management-from-stdin"])
    }

    @Test func testBackoffSequence() {
        #expect((0..<6).map(Backoff.delay) == [1, 2, 5, 10, 10, 10])
    }

    @Test func testCandidatesKeepOnlyAbsolutePathsFromTheLoginShell() {
        // `command -v python3` prints a bare name when python3 is a shell function or alias --
        // Aikido safe-chain installs exactly such a function -- and that name is worthless to
        // `Process`, which resolves no PATH.
        let paths = PythonLocator.candidates(shellOutput: "shell startup noise\npython3\n/opt/homebrew/bin/python3\n").map(\.path)
        #expect(!paths.contains("python3"))
        #expect(!paths.contains("shell startup noise"))
        #expect(paths.first == "/opt/homebrew/bin/python3")
    }

    @Test func testCandidatesFallBackToWellKnownInterpreterLocations() {
        // A GUI app asks zsh for the PATH; a user on bash, or with a broken rc file, gets
        // nothing back. Homebrew and python.org still put their interpreters in known places.
        let paths = PythonLocator.candidates(shellOutput: nil).map(\.path)
        #expect(paths.contains("/opt/homebrew/bin/python3"))
        #expect(paths.contains("/usr/local/bin/python3"))
        #expect(paths.allSatisfy { $0.hasPrefix("/") })
    }

    @Test func testFindReturnsTheFirstCandidateThatPassesTheInterpreterCheck() {
        var probed: [String] = []
        let runner: (String) -> String? = { _ in "python3\n/missing/python3\n/opt/homebrew/bin/python3.12\n" }
        let found = PythonLocator.find(runner: runner) { url in
            probed.append(url.path); return url.path == "/opt/homebrew/bin/python3.12"
        }
        #expect(found?.path == "/opt/homebrew/bin/python3.12")
        #expect(probed.prefix(2) == ["/missing/python3", "/opt/homebrew/bin/python3.12"])
    }

    @Test func testInterpreterCheckRunsTheFileTheDaemonWillBeLaunchedWith() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aiterm-python-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func script(_ name: String, prints answer: String, executable: Bool) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try "#!/bin/zsh\nprint \(answer)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
            return url
        }
        #expect(PythonLocator.isSupported(try script("modern", prints: "True", executable: true)))
        #expect(!PythonLocator.isSupported(try script("ancient", prints: "False", executable: true)))
        #expect(!PythonLocator.isSupported(try script("unreadable", prints: "True", executable: false)))
        #expect(!PythonLocator.isSupported(dir))
        #expect(!PythonLocator.isSupported(URL(fileURLWithPath: "/nonexistent/python3")))
        // The bug this guards: a relative name reached `Process`, which failed forever with
        // "The file \u{201C}python3\u{201D} doesn\u{2019}t exist."
        #expect(!PythonLocator.isSupported(URL(fileURLWithPath: "python3")))
    }

    @Test func testSupervisorRestartsAfterExit() async {
        // Use /bin/sh as the "python": the module name is ignored, the process exits immediately with 0.
        let box = StateBox()
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/x.sock", arguments: ["-c", "exit 0"], logURL: logURL,
                                   backoff: { _ in 0.01 }) { state in
            box.append(state)
        }
        sup.start()
        await eventually { box.runningCount >= 2 }
        sup.stop()

        #expect(box.runningCount >= 2, "a daemon that exits must be relaunched, got \(box.states)")
        #expect(box.states.contains { if case .failed(let attempt, _) = $0 { return attempt == 1 } else { return false } })
    }

    @Test func eachChildGetsFreshAuthorityOnlyThroughItsPrivatePipe() async throws {
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let socket = "/tmp/at-auth-\(UUID().uuidString.prefix(8)).sock"
        let records = logDirectory.appendingPathComponent("bootstrap.jsonl")
        let release = logDirectory.appendingPathComponent("release")
        let script = """
import hashlib,json,os,socket,sys,time
bootstrap=json.loads(sys.stdin.readline())
path,records,release=sys.argv[1:]
try: os.unlink(path)
except FileNotFoundError: pass
secret=bootstrap['credential']
record={'pid':os.getpid(),'appPID':bootstrap['appPID'],
        'digest':hashlib.sha256(secret.encode()).hexdigest(),
        'exposed':any(secret in value for value in [*sys.argv,*os.environ.values()])}
with open(records,'a') as f: f.write(json.dumps(record)+'\\n')
# Listening last: the test reads the record once the supervisor sees the socket.
s=socket.socket(socket.AF_UNIX);s.bind(path);s.listen()
while not os.path.exists(release): time.sleep(.01)
os.unlink(release)
"""
        let box = StateBox()
        let supervisor = DaemonSupervisor(python: URL(fileURLWithPath: "/usr/bin/python3"),
            daemonDir: logDirectory, socketPath: socket, arguments: ["-c", script, socket, records.path, release.path],
            logURL: logURL, backoff: { _ in 0.01 }, onStateChange: { box.append($0) })
        defer { supervisor.stop(); try? FileManager.default.removeItem(atPath: socket) }
        func listeningPids() -> [Int32] {
            box.states.compactMap { if case .listening(let pid) = $0 { pid } else { nil } }
        }
        supervisor.start()
        await eventually { listeningPids().count == 1 }
        let firstPid = try #require(listeningPids().first)
        let first = try #require(supervisor.authority(for: firstPid))
        try Data().write(to: release)
        await eventually { listeningPids().count >= 2 }
        let secondPid = try #require(listeningPids().last)
        let second = try #require(supervisor.authority(for: secondPid))
        let rotated = first.credential != second.credential
        #expect(rotated)
        let oldIsCurrent = supervisor.isCurrent(first), newIsCurrent = supervisor.isCurrent(second)
        #expect(!oldIsCurrent && newIsCurrent)
        #expect(supervisor.authority(for: first.pid) == nil)
        let lines = try String(contentsOf: records, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        for line in lines {
            let record = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            #expect(record["appPID"] as? Int32 == getpid())
            #expect(record["exposed"] as? Bool == false)
        }
    }

    // C8: `exited(_:)` used to act on any `Process` its `terminationHandler` was ever given, not
    // just the one it currently supervises. A stale child's callback firing after a restart would
    // then treat the process that replaced it as itself having exited.
    @Test func testAStaleChildsExitIsIgnored() async {
        let box = StateBox()
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/stale-\(UUID().uuidString).sock", arguments: ["-c", "sleep 30"], logURL: logURL, bindDeadline: neverAbandoned) { state in
            box.append(state)
        }
        sup.start()
        await eventually { box.states.contains { if case .running = $0 { return true } else { return false } } }

        // A foreign, already-exited `Process` standing in for a stale `terminationHandler` — one
        // whose callback fires after `sup` has already moved on to a different child.
        let stale = Process()
        stale.executableURL = URL(fileURLWithPath: "/bin/sh")
        stale.arguments = ["-c", "exit 1"]
        try? stale.run()
        stale.waitUntilExit()

        sup.exited(stale)
        sup.stop()

        #expect(!box.states.contains { if case .failed = $0 { return true } else { return false } },
                "a stale child's exit must not be treated as the supervised process crashing, got \(box.states)")
    }

    // stop() must not return until the daemon process is actually gone. Enqueuing
    // `terminate()` on the supervisor's queue is not enough: `applicationWillTerminate` returns,
    // the app exits, and the daemon is orphaned holding the socket the next launch needs.
    @Test func testStopTerminatesTheProcessBeforeReturning() async {
        let box = StateBox()
        // A "python" that stays alive, so the process is still running when stop() is called.
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/z.sock", arguments: ["-c", "sleep 30"], logURL: logURL, bindDeadline: neverAbandoned) { state in
            box.append(state)
        }
        sup.start()

        func runningPid() -> Int32? {
            for state in box.states { if case .running(let pid) = state { return pid } }
            return nil
        }
        await eventually { runningPid() != nil }
        guard let pid = runningPid() else { Issue.record("supervisor never reported .running"); return }
        #expect(kill(pid, 0) == 0, "the fake daemon should be running before stop()")

        sup.stop()
        #expect(kill(pid, 0) != 0, "stop() returned while the daemon process was still alive")
    }

    // The daemon runs from inside the signed app bundle (PYTHONPATH), so it must not be
    // allowed to write `__pycache__` there — that breaks `codesign --verify --deep --strict`.
    @Test func testSupervisorDisablesBytecodeWritingInTheDaemonEnvironment() async throws {
        let out = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aiterm-env-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: out) }
        let box = StateBox()
        let config = HarnessConfig(codex: CodexConfig("~/Selected Profile"))
        let profile = try await config.helperProfile(home: URL(fileURLWithPath: "/tmp"))
        // A "python" that dumps the variables we care about and then stays alive. (BSD
        // `printenv` takes a single name, hence the shell expansion.)
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/env.sock",
                                   profile: profile,
                                   arguments: ["-c", "echo \"nobytecode=$PYTHONDONTWRITEBYTECODE pythonpath=$PYTHONPATH sessions=$AITERM_CODEX_SESSIONS\" > '\(out.path)'; sleep 30"],
                                   logURL: logURL, bindDeadline: neverAbandoned) { state in
            box.append(state)
        }
        sup.start()

        func dumped() -> String {
            (try? String(contentsOf: out, encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? ""
        }
        await eventually { dumped().contains("pythonpath=") }
        sup.stop()

        #expect(dumped() == "nobytecode=1 pythonpath=/tmp sessions=/tmp/Selected Profile/sessions",
                "the daemon environment must disable bytecode writing, got \(dumped())")
    }

    // 2026-09-22: every osascript the daemon's `iterm2` library ran to ask for a cookie inherited
    // the app's launch identity, and LaunchServices showed each one in the Dock as AiTerm — 18
    // icons in 17 seconds while iTerm2 kept refusing.
    @Test func testDaemonEnvironmentDropsTheAppsLaunchIdentity() {
        let inherited = [
            "__CFBundleIdentifier": "com.laurensdhondt.aiterm",
            "XPC_SERVICE_NAME": "application.com.laurensdhondt.aiterm.333546733.333546738",
            "XPC_FLAGS": "0x0",
            "__CF_USER_TEXT_ENCODING": "0x1F5:0x0:0x0",
            "HOME": "/Users/someone", "PATH": "/usr/bin:/bin", "PYTHONPATH": "/elsewhere",
        ]
        let env = DaemonSupervisor.daemonEnvironment(inheriting: inherited, daemonDir: URL(fileURLWithPath: "/bundle/daemon"))

        #expect(env["__CFBundleIdentifier"] == nil)
        #expect(env["XPC_SERVICE_NAME"] == nil)
        #expect(env["XPC_FLAGS"] == nil)
        // The user's text encoding is not an identity, and osascript reads its output through it.
        #expect(env["__CF_USER_TEXT_ENCODING"] == "0x1F5:0x0:0x0")
        #expect(env["HOME"] == "/Users/someone" && env["PATH"] == "/usr/bin:/bin")
        #expect(env["PYTHONPATH"] == "/bundle/daemon")
        #expect(env["PYTHONUNBUFFERED"] == "1" && env["PYTHONDONTWRITEBYTECODE"] == "1")
    }

    // A `python` that can never be launched (Process.run() throws every attempt) must still
    // escalate the backoff counter (1, 2, ...) instead of retrying forever at
    // Backoff.delay(attempt: -1) == 1s. And stop() must leave no later .starting/.running/.failed callback once it has
    // reported .stopped, i.e. a pending scheduled restart must not fire after stop().
    @Test func testSupervisorEscalatesBackoffOnLaunchFailureAndStopsCleanly() async {
        let box = StateBox()
        // The first retry is quick; the second is the pending one `stop()` must cancel.
        let waits = RecordedBackoff { $0 == 0 ? 0.01 : 0.1 }
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/nonexistent/python3"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/y.sock", logURL: logURL,
                                   backoff: waits.backoff) { state in
            box.append(state)
        }
        sup.start()

        func failedAttempts() -> [Int] {
            box.states.compactMap { if case .failed(let attempt, _) = $0 { return attempt } else { return nil } }
        }

        await eventually { failedAttempts().count >= 2 }
        #expect(Array(failedAttempts().prefix(2)) == [1, 2])

        sup.stop()
        #expect(box.states.last == .stopped)
        // Each failure asks for the wait one attempt behind it: the first retry is attempt 0's. Read
        // after `stop()`, which waits for the queue: a failure is reported before its wait is asked for.
        #expect(Array(waits.attempts.prefix(2)) == [0, 1])

        // The second failure scheduled a restart 0.1s out. Waiting three times that confirms
        // stop() cancelled it rather than merely racing it; `stop()` is serialised with the
        // restart, so a restart that fired first still leaves `.stopped` last.
        let countAfterStop = box.states.count
        try? await Task.sleep(for: .milliseconds(300))
        #expect(box.states.count == countAfterStop, "no further state changes should arrive after stop()")
    }

    // A stale helper is found by its command line as `ps` prints it: the arguments joined by
    // spaces, so the socket path's own space is part of the text, and only this exact socket
    // counts. Whatever runs the module in front does not matter.
    @Test func testOnlyAHelperOnThisExactSocketIsStale() {
        let socket = "/Users/someone/Library/Application Support/AiTerm/aitermd.sock"
        let listing = """
          101 /opt/homebrew/bin/python3 -m aitermd run --socket \(socket) --hook-port 47821 --cookies-from-app
          202 /usr/bin/python3 -m aitermd run --socket /tmp/other.sock --hook-port 47821 --cookies-from-app
          303 /usr/bin/python3 -m aitermd run --socket \(socket).old --hook-port 47821 --cookies-from-app
          404 /usr/bin/python3 -m http.server 8000
        """
        #expect(DaemonSupervisor.helperPids(holding: socket, in: listing) == [101])
        #expect(DaemonSupervisor.helperPids(holding: socket, in: "7 python3 -m aitermd run --socket \(socket)\n") == [7],
                "a command line that ends with the path matches too")
    }

    // An app that crashed or was force-quit leaves its helper holding the socket, and the next
    // launch's child refuses to start (exit `alreadyRunningExitStatus`). The app talks only to a
    // helper it started: the stale one is ended and the child started again, with no failure.
    @Test func testAStaleHelperHoldingTheSocketIsEndedAndTheChildStartedAgain() async throws {
        let socketPath = NSTemporaryDirectory() + "stale helper \(UUID().uuidString.prefix(8)).sock"
        let standIn = Process()
        standIn.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        standIn.arguments = ["-c", "import time; time.sleep(120)", "aitermd", "run", "--socket", socketPath]
        standIn.standardOutput = FileHandle.nullDevice; standIn.standardError = FileHandle.nullDevice
        try standIn.run()
        defer { if standIn.isRunning { kill(standIn.processIdentifier, SIGKILL) } }

        let box = StateBox()
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: socketPath,
                                   arguments: ["-c", "exit \(DaemonSupervisor.alreadyRunningExitStatus)"], logURL: logURL,
                                   backoff: { _ in 3600 }) { state in
            box.append(state)
        }
        sup.start()
        func secondStart() -> Int? { box.states.indices.filter { box.states[$0] == .starting }.dropFirst().first }
        await eventually { secondStart() != nil }
        sup.stop()

        let states = box.states
        let restart = try #require(states.indices.filter { states[$0] == .starting }.dropFirst().first, "never started again, got \(states)")
        #expect(!states[..<restart].contains { if case .failed = $0 { true } else { false } },
                "ending a stale helper is not a failed launch, got \(states)")
        await eventually(describing: "the stale helper to be ended") { !standIn.isRunning }
        #expect(!standIn.isRunning)
    }

    // A stale helper that still serves the socket accepts the supervisor's readiness probe while the
    // new child is still importing, before that child exits as already running. Reporting
    // `.listening` then connected the app to the stale helper, maybe another build. Only the child's
    // own listener counts, so the app is told to connect once, to the child that replaced it.
    @Test func testAStaleHelperServingTheSocketIsNeverReportedAsTheChildListening() async throws {
        let socketPath = NSTemporaryDirectory() + "orphan \(UUID().uuidString.prefix(8)).sock"
        defer { try? FileManager.default.removeItem(atPath: socketPath) }
        let orphan = Process()
        orphan.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        orphan.arguments = ["-c", "import socket,sys\ns=socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[-1]);s.listen()\nheld=[]\nwhile True: held.append(s.accept()[0])",
                            "aitermd", "run", "--socket", socketPath]
        orphan.standardOutput = FileHandle.nullDevice; orphan.standardError = FileHandle.nullDevice
        try orphan.run()
        defer { if orphan.isRunning { kill(orphan.processIdentifier, SIGKILL) } }
        await eventually(describing: "the stale helper to listen") { SocketProbe.listenerPid(path: socketPath) == orphan.processIdentifier }

        // The child does what the daemon does: a moment of importing, then exit 3 if the socket
        // accepts, otherwise it clears the leftover file, binds and listens.
        let script = """
        import os,socket,sys,time
        time.sleep(0.3)
        try:
            socket.socket(socket.AF_UNIX).connect(sys.argv[1]); sys.exit(\(DaemonSupervisor.alreadyRunningExitStatus))
        except OSError: pass
        try: os.unlink(sys.argv[1])
        except OSError: pass
        s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen()
        time.sleep(30)
        """
        let box = StateBox()
        let listenersWhenReported = Mutex<[Int32?]>([])
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/usr/bin/python3"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: socketPath,
                                   arguments: ["-c", script, socketPath], logURL: logURL, backoff: { _ in 3600 }) { state in
            if case .listening = state { listenersWhenReported.withLock { $0.append(SocketProbe.listenerPid(path: socketPath)) } }
            box.append(state)
        }
        sup.start()
        func running() -> [Int32] { box.states.compactMap { if case .running(let pid) = $0 { pid } else { nil } } }
        func listening() -> [Int32] { box.states.compactMap { if case .listening(let pid) = $0 { pid } else { nil } } }
        await eventually(describing: "the replacing child to be reported listening") { running().count >= 2 && !listening().isEmpty }
        sup.stop()

        #expect(running().count == 2, "got \(box.states)")
        #expect(listening() == Array(running().dropFirst()), "only the child that replaced the stale helper listens, got \(box.states)")
        #expect(listenersWhenReported.withLock { $0 } == listening().map(Optional.some),
                "each `.listening` must name the socket's actual listener (stale helper \(orphan.processIdentifier))")
        await eventually(describing: "the stale helper to be ended") { !orphan.isRunning }
        #expect(!orphan.isRunning)
    }

    // A socket held with no helper of this socket to end (or none that could be signalled) is a
    // failed launch, retried through the backoff, so the loop cannot spin.
    @Test func testAHeldSocketWithNoStaleHelperIsAFailedLaunchRetriedThroughTheBackoff() async {
        let box = StateBox()
        let waits = RecordedBackoff { _ in 0.01 }
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/held-\(UUID().uuidString.prefix(8)).sock",
                                   arguments: ["-c", "exit \(DaemonSupervisor.alreadyRunningExitStatus)"], logURL: logURL, backoff: waits.backoff) { state in
            box.append(state)
        }
        sup.start()
        func failures() -> [(attempt: Int, message: String)] {
            box.states.compactMap { state -> (attempt: Int, message: String)? in
                if case .failed(let attempt, let message) = state { return (attempt, message) }
                return nil
            }
        }
        await eventually { failures().count >= 2 }
        sup.stop()

        #expect(failures().prefix(2).map(\.attempt) == [1, 2], "got \(box.states)")
        #expect(failures().first?.message.contains("held by another process") == true, "got \(box.states)")
        #expect(Array(waits.attempts.prefix(2)) == [0, 1])
    }

    // The app connects when the supervisor says the daemon is there. A daemon binds its
    // socket only after Python has imported `iterm2` and started asyncio, so reporting it on spawn
    // sent the first connect into a missing socket: a "Reconnecting to AiTerm's helper…" banner on
    // every cold launch, and the first snapshot a full backoff step late.
    @Test func testTheDaemonIsReportedListeningOnlyOnceItsSocketAcceptsConnections() async {
        let box = StateBox()
        let socketPath = "/tmp/ready-\(UUID().uuidString.prefix(8)).sock"
        let listening = Mutex<[Bool]>([])
        let script = "import socket,sys,time\ntime.sleep(0.3)\ns=socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[1]);s.listen()\ntime.sleep(30)"
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/usr/bin/python3"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: socketPath,
                                   arguments: ["-c", script, socketPath], logURL: logURL) { state in
            if case .listening = state { listening.withLock { $0.append(SocketProbe.isLive(path: socketPath)) } }
            box.append(state)
        }
        defer { try? FileManager.default.removeItem(atPath: socketPath) }
        sup.start()
        await eventually { !listening.withLock { $0.isEmpty } }
        sup.stop()

        #expect(listening.withLock { $0 } == [true], "the app must be told to connect only to a socket that accepts, got \(box.states)")
        let order = box.states.compactMap { state -> String? in
            switch state { case .running: "running"; case .listening: "listening"; default: nil }
        }
        #expect(order == ["running", "listening"])
    }

    // A child that never opens its socket — stuck in an import — is a failed launch, not one that
    // is still starting: it is ended and restarted through the same backoff as one that exits, so
    // the banner says what it says for a helper that keeps stopping rather than "Starting…" forever.
    @Test func testADaemonThatNeverListensIsAFailedLaunchAndIsRestarted() async {
        let box = StateBox()
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/mute-\(UUID().uuidString.prefix(8)).sock",
                                   arguments: ["-c", "sleep 30"], logURL: logURL, bindDeadline: 0.2, backoff: { _ in 0.01 }) { state in
            box.append(state)
        }
        sup.start()
        func firstPid() -> Int32? { box.states.lazy.compactMap { if case .running(let pid) = $0 { pid } else { nil } }.first }
        await eventually { box.runningCount >= 2 }
        sup.stop()

        #expect(box.states.contains { if case .failed(1, let message) = $0 { message.contains("socket") } else { false } },
                "a child that never listens must be a failed launch, got \(box.states)")
        #expect(!box.states.contains { if case .listening = $0 { true } else { false } })
        // Ended, then reaped by `Process` a moment later: until then `kill` still finds its zombie.
        if let pid = firstPid() { await eventually(describing: "the child that never listened to be ended") { kill(pid, 0) != 0 } }
    }

    // So it does for a child given up on: `stop()` returns only once it is gone, though it
    // is no longer the supervised process and is waiting out its own grace before SIGKILL.
    @Test func testStopEndsAChildGivenUpOnThatIgnoresSIGTERM() async {
        let box = StateBox()
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/deaf-\(UUID().uuidString.prefix(8)).sock",
                                   arguments: ["-c", "trap '' TERM; while :; do sleep 0.05; done"], logURL: logURL, bindDeadline: 0.1, backoff: { _ in 30 }) { state in
            box.append(state)
        }
        sup.start()
        await eventually { box.states.contains { if case .failed = $0 { true } else { false } } }
        let pid = box.states.lazy.compactMap { if case .running(let pid) = $0 { pid } else { nil } }.first
        sup.stop()

        guard let pid else { Issue.record("supervisor never reported .running"); return }
        #expect(kill(pid, 0) != 0, "stop() returned while the child it gave up on was still alive")
    }

    // Final review item A: a daemon that keeps exiting is only diagnosable if its stdout and stderr
    // land somewhere the banner can point at, so the child's output must reach the log file.
    @Test func testDaemonOutputIsWrittenToTheLogFile() async {
        let box = StateBox()
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/log.sock",
                                   arguments: ["-c", "echo hello-from-daemon"], logURL: logURL) { state in
            box.append(state)
        }
        sup.start()

        func logText() -> String { (try? String(contentsOf: logURL, encoding: .utf8)) ?? "" }
        await eventually { logText().contains("hello-from-daemon") }
        sup.stop()

        #expect(logText().contains("hello-from-daemon"), "the daemon's output must reach \(logURL.path), got “\(logText())”")
    }

    /// The log lives in the support folder, which the helper refuses when group or others may write
    /// it: whoever creates the folder first, the supervisor creates it for this user only.
    @Test func theLogFolderIsCreatedForThisUserOnly() async throws {
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/mode.sock",
                                   arguments: ["-c", "echo started"], logURL: logURL) { _ in }
        sup.start()
        await eventually { FileManager.default.fileExists(atPath: self.logURL.path) }
        sup.stop()

        let mode = try FileManager.default.attributesOfItem(atPath: logDirectory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    // A daemon that still has the old file open (a stale helper about to be ended, or one
    // still exiting) must keep writing into the file the banner points at, so the log is emptied
    // in place rather than replaced.
    //
    // An orphan that opened the file for append (as `openLog` does) lands its lines right after the
    // child's. One built before that did not, and writes at the offset it had: the emptied file
    // grows a gap of NULs before its line, which a reader of the log sees as junk but which does
    // not hide it, so only a writer that appends is held to a clean file.
    @Test(arguments: [true, false])
    func testRestartEmptiesTheLogInPlaceSoAnOpenWriterStillReachesIt(orphanAppends: Bool) async throws {
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        try Data("stale-line-from-the-run-before\n".utf8).write(to: logURL)
        let before = try FileManager.default.attributesOfItem(atPath: logURL.path)[.systemFileNumber] as? Int
        let orphan: FileHandle
        if orphanAppends {
            let fd = open(logURL.path, O_WRONLY | O_APPEND)
            try #require(fd >= 0)
            orphan = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        } else {
            orphan = try FileHandle(forWritingTo: logURL)
            _ = try orphan.seekToEnd()
        }
        defer { try? orphan.close() }

        let box = StateBox()
        // `exec`, so no shell is left waiting on the sleep: `stop()`'s SIGTERM reaches the whole
        // process group, and a shell that outlived its sleep wrote "Terminated" into the log.
        let sup = DaemonSupervisor(python: URL(fileURLWithPath: "/bin/sh"), daemonDir: URL(fileURLWithPath: "/tmp"), socketPath: "/tmp/inode.sock",
                                   arguments: ["-c", "echo new-daemon; exec sleep 30"], logURL: logURL, bindDeadline: neverAbandoned) { state in
            box.append(state)
        }
        sup.start()
        func logText() -> String { (try? String(contentsOf: logURL, encoding: .utf8)) ?? "" }
        await eventually { logText().contains("new-daemon") }
        try orphan.write(contentsOf: Data("orphan-line\n".utf8))
        await eventually { logText().contains("orphan-line") }
        sup.stop()

        let after = try FileManager.default.attributesOfItem(atPath: logURL.path)[.systemFileNumber] as? Int
        #expect(after == before, "truncating must not swap the file under a running writer")
        #expect(!logText().contains("stale-line"))
        if orphanAppends {
            #expect(logText() == "new-daemon\norphan-line\n", "got “\(logText())”")
        } else {
            #expect(logText().replacing("\0", with: "") == "new-daemon\norphan-line\n", "got “\(logText())”")
        }
    }
}
