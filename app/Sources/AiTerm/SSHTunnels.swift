import Foundation
import Synchronization
import AiTermCore
#if canImport(Darwin)
import Darwin
#endif

/// A tunnel's ssh as `SSHTunnels` drives it: `AgentProcess.Running` in the app, a script in a test.
protocol TunnelProcess: AnyObject, Sendable {
    var pid: Int32 { get }
    func terminate()
    /// Its exit status, once it and its group are gone.
    func ended() async -> Int32
}

extension AgentProcess.Running: TunnelProcess {}

/// What `SSHTunnels` reaches outside the process: the Keychain holding passwords, the bundled askpass helper, the
/// file recording which ssh groups are running, how a tunnel's ssh is started, and the check and the signal that
/// end one a crash left behind.
struct SSHTunnelPorts {
    var secrets: any SecretStore & Sendable
    var askpass: String?
    /// The running groups, so a launch after a crash can end them; nil keeps no record.
    var record: URL?
    var start: @MainActor (TunnelCommand, @escaping @Sendable (String) -> Void) throws -> any TunnelProcess
    /// Whether `pid` still leads the ssh that was started for `host`, and not a process that reused its id.
    var isTunnel: @Sendable (_ pid: Int32, _ host: String) -> Bool
    var end: @Sendable (_ pid: Int32) -> Void
    /// The `Host` aliases `~/.ssh/config` offers, for Edit Project. It reads files: called off the main actor.
    var hosts: @Sendable () -> [String]

    /// The app's own.
    static func live(secrets: any SecretStore & Sendable = Keychain.shared, bundledResourcesURL: URL?,
                     supportDirectory: URL = AiTermPaths.supportDirectory()) -> SSHTunnelPorts {
        SSHTunnelPorts(
            secrets: secrets,
            askpass: bundledResourcesURL?.appendingPathComponent("hooks/ssh-askpass.sh").path,
            record: supportDirectory.appendingPathComponent("ssh-tunnels.json"),
            start: { command, onLine in
                try AgentProcess.start(command.executable, command.arguments, environment: command.environment,
                                       in: FileManager.default.homeDirectoryForCurrentUser.path, onErrorLine: onLine)
            },
            isTunnel: { pid, host in
                guard let out = try? ProcessRunner.run(URL(fileURLWithPath: "/bin/ps"), ["-ww", "-o", "args=", "-p", String(pid)],
                                                       environment: [:], timeout: 5) else { return false }
                let args = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                return args.hasPrefix(TunnelCommand.ssh + " ") && args.contains(" -N ") && args.hasSuffix(" -- " + host)
            },
            end: { pid in killpg(pid, SIGTERM) },
            hosts: { SSHConfigHosts.aliases() })
    }

    /// Nothing outside the process: passwords in memory, no record, and a start that fails. A test or a snapshot
    /// that needs more names it.
    static var inert: SSHTunnelPorts { SSHTunnelPorts(secrets: MemorySecretStore(), askpass: nil, record: nil,
                                      start: { _, _ in throw POSIXError(.ENOENT) },
                                      isTunnel: { _, _ in false }, end: { _ in }, hosts: { [] }) }
}

/// Each project's SSH connections while AiTerm runs: which are off, connecting, on or failed, switching them, and
/// ending them all on quit.
///
/// A connection starts off at every launch. Switched on, it runs `TunnelCommand` as a process group of its own;
/// `TunnelReading` turns its stderr into connecting, then on, and its end into off (asked for) or failed (not,
/// with ssh's reason). Nothing reconnects. The running groups are recorded beside the workspace, so the launch after
/// a crash ends any still running: a tunnel never outlives the AiTerm that started it.
///
/// Each project's states are a cell of their own (`PerRow`), so a change redraws only that project's heading.
@MainActor
final class SSHTunnels {
    private let workspace: WorkspaceStore
    private let ports: SSHTunnelPorts
    private let cells: PerRow<[UUID: TunnelState]>

    /// A connection's ssh while it runs, and after it was asked to stop until it has ended: a new start waits for it,
    /// so its forwards are free again. A run stopped before its ssh started stays, waiting on the ssh before it, so
    /// the start after it waits for that one too.
    ///
    /// Nothing in it may have a size known only at run time, as a `UUID` or a `URL` has: such a class's field offsets
    /// are set when its metadata is first made, and Swift 6.4's optimizer can read one before that, so the first run's
    /// `ended = nil` cleared its type pointer and freeing it crashed (3.7.0). The project id travels beside it.
    @MainActor private final class Run {
        let host: String
        var process: (any TunnelProcess)?
        var stopping = false
        /// Done once this run's ssh, and every one before it, has ended.
        var ended: Task<Void, Never>?
        init(host: String) { self.host = host }
    }
    private var runs: [UUID: Run] = [:]

    init(workspace: WorkspaceStore, ports: SSHTunnelPorts) {
        self.workspace = workspace
        self.ports = ports
        cells = PerRow(default: [:], workspace: workspace)
        endLeftovers()
    }

    // -- reading -----------------------------------------------------------------------------
    /// The project's connections' states, by connection id; a connection missing from it is off. Read in a heading's
    /// body, it is that heading's alone to observe.
    func states(of projectId: UUID) -> [UUID: TunnelState] { cells[projectId] }

    func state(of connectionId: UUID, in projectId: UUID) -> TunnelState { cells[projectId][connectionId] ?? .off }

    /// The aliases a connection's host can be picked from.
    func hosts() async -> [String] {
        let hosts = ports.hosts
        return await BackgroundWork.run(priority: .userInitiated) { hosts() }
    }

    var secrets: any SecretStore & Sendable { ports.secrets }

    // -- switching ---------------------------------------------------------------------------
    /// Off or failed: starts it. Connecting or on: stops it.
    func toggle(_ connection: SSHConnection, in projectId: UUID) {
        if state(of: connection.id, in: projectId).isRunning { stop([connection.id], in: projectId) }
        else { start(connection, in: projectId) }
    }

    func start(_ connection: SSHConnection, in projectId: UUID) {
        guard !state(of: connection.id, in: projectId).isRunning else { return }
        set(.connecting, connection.id, in: projectId)
        let previous = runs[connection.id]?.ended
        let run = Run(host: connection.host)
        run.ended = previous
        runs[connection.id] = run
        Task {
            await previous?.value
            await launch(connection, in: projectId, run: run)
        }
    }

    private func launch(_ connection: SSHConnection, in projectId: UUID, run: Run) async {
        guard runs[connection.id] === run, !run.stopping else { return }
        var password: String?
        if connection.auth == .password {
            let secrets = ports.secrets, key = connection.secretKey
            let read = await BackgroundWork.run { secrets.read(key) }
            guard runs[connection.id] === run, !run.stopping else { return }
            switch read {
            case .value(let value) where !value.isEmpty: password = value
            case .unavailable:
                return finish(connection.id, in: projectId, run: run, as: .failed("The Keychain didn’t give AiTerm the password for \(connection.name)."))
            default:
                return finish(connection.id, in: projectId, run: run, as: .failed("No password is saved for \(connection.name). Set it in Edit Project."))
            }
        }
        let command = TunnelCommand(host: connection.host, auth: connection.auth, password: password, askpass: ports.askpass)
        let reading = ReadingBox()
        let process: any TunnelProcess
        do {
            process = try ports.start(command) { [weak self] line in
                let state = reading.value.withLock { $0.read(line); return $0.state }
                Task { @MainActor in self?.update(connection.id, in: projectId, run: run, to: state) }
            }
        } catch {
            return finish(connection.id, in: projectId, run: run, as: .failed("ssh couldn’t start: \(error.localizedDescription)"))
        }
        run.process = process
        writeRecord()
        run.ended = Task { [weak self] in
            _ = await process.ended()
            guard let self else { return }
            let state = reading.value.withLock { $0.ended(requested: run.stopping) }
            finish(connection.id, in: projectId, run: run, as: state)
        }
    }

    /// Asks each of the project's connections' ssh to end; its state is off at once, a failure's too. A start
    /// meanwhile waits for the end.
    func stop(_ connectionIds: Set<UUID>, in projectId: UUID) {
        for id in connectionIds {
            if let run = runs[id], !run.stopping {
                run.stopping = true
                run.process?.terminate()
            }
            set(.off, id, in: projectId)
        }
    }

    /// Every tunnel ends: AiTerm is quitting.
    func shutdown() {
        for run in runs.values where !run.stopping {
            run.stopping = true
            run.process?.terminate()
        }
    }

    private func update(_ id: UUID, in projectId: UUID, run: Run, to state: TunnelState) {
        guard runs[id] === run, !run.stopping, self.state(of: id, in: projectId) == .connecting, state == .on else { return }
        set(.on, id, in: projectId)
    }

    private func finish(_ id: UUID, in projectId: UUID, run: Run, as state: TunnelState) {
        guard runs[id] === run else { return }
        runs[id] = nil
        writeRecord()
        // A stop already showed off; a failure shows only while its connection is still saved.
        if run.stopping { return }
        set(state, id, in: projectId)
    }

    private func set(_ state: TunnelState, _ id: UUID, in projectId: UUID) {
        var states = cells[projectId]
        states[id] = state == .off ? nil : state
        cells[projectId] = states
    }

    #if DEBUG
    /// A connection's state for a snapshot, with no ssh behind it.
    func seedSnapshotState(_ state: TunnelState, of connectionId: UUID, in projectId: UUID) { set(state, connectionId, in: projectId) }
    #endif

    /// One ssh's reading, written on its drain's thread and read on the main actor.
    private final class ReadingBox: Sendable { let value = Mutex(TunnelReading()) }

    // -- the record of running groups -----------------------------------------------------------
    private struct Recorded: Codable, Equatable { var pid: Int32, host: String }

    private func writeRecord() {
        guard let url = ports.record else { return }
        let running = runs.values.compactMap { run in run.process.map { Recorded(pid: $0.pid, host: run.host) } }
        if running.isEmpty { try? FileManager.default.removeItem(at: url); return }
        guard let data = try? JSONEncoder().encode(running.sorted { $0.pid < $1.pid }) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    /// The groups the record names that still run an ssh AiTerm started are ended, and the record is cleared: no
    /// tunnel of this launch is running yet.
    private func endLeftovers() {
        guard let url = ports.record, let data = try? Data(contentsOf: url) else { return }
        try? FileManager.default.removeItem(at: url)
        guard let recorded = try? JSONDecoder().decode([Recorded].self, from: data), !recorded.isEmpty else { return }
        let isTunnel = ports.isTunnel, end = ports.end
        Task {
            await ThreadWork.run {
                for leftover in recorded where isTunnel(leftover.pid, leftover.host) { end(leftover.pid) }
            }
        }
    }
}
