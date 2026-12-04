import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// A tunnel's ssh played by the test: it writes the lines the test gives it and ends when terminated or told to.
final class ScriptedTunnel: TunnelProcess, Sendable {
    let pid: Int32
    let command: TunnelCommand
    /// Whether terminating it leaves it running until the test ends it, as a slow ssh would.
    let lingers: Bool
    private let onLine: @Sendable (String) -> Void
    private struct State { var status: Int32?; var waiters: [CheckedContinuation<Int32, Never>] = []; var terminated = 0 }
    private let state = Mutex(State())

    init(pid: Int32, command: TunnelCommand, lingers: Bool = false, onLine: @escaping @Sendable (String) -> Void) {
        self.pid = pid; self.command = command; self.lingers = lingers; self.onLine = onLine
    }

    func say(_ line: String) { onLine(line) }
    var terminations: Int { state.withLock { $0.terminated } }

    func terminate() {
        state.withLock { $0.terminated += 1 }
        if !lingers { exit(143) }
    }

    func exit(_ status: Int32) {
        let waiters = state.withLock { s -> [CheckedContinuation<Int32, Never>] in
            guard s.status == nil else { return [] }
            s.status = status
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume(returning: status) }
    }

    func ended() async -> Int32 {
        await withCheckedContinuation { continuation in
            let now = state.withLock { s -> Int32? in
                if let status = s.status { return status }
                s.waiters.append(continuation)
                return nil
            }
            if let now { continuation.resume(returning: now) }
        }
    }
}

/// Each tunnel the ports started, in order.
final class TunnelLog: Sendable {
    private let started = Mutex<[ScriptedTunnel]>([])
    private let ended = Mutex<[Int32]>([])
    private let lingering = Mutex(false)
    /// Whether the tunnels started from now on linger after being terminated.
    func linger() { lingering.withLock { $0 = true } }
    var tunnels: [ScriptedTunnel] { started.withLock { $0 } }
    var endedPids: [Int32] { ended.withLock { $0 } }

    func ports(secrets: MemorySecretStore = MemorySecretStore(), record: URL? = nil,
               alive: Set<Int32> = []) -> SSHTunnelPorts {
        SSHTunnelPorts(secrets: secrets, askpass: "/bundle/hooks/ssh-askpass.sh", record: record,
                       start: { [self] command, onLine in
                           started.withLock { list in
                               let tunnel = ScriptedTunnel(pid: Int32(1000 + list.count), command: command, lingers: lingering.withLock { $0 },
                                                            onLine: onLine)
                               list.append(tunnel)
                               return tunnel
                           }
                       },
                       isTunnel: { pid, _ in alive.contains(pid) },
                       end: { [self] pid in ended.withLock { $0.append(pid) } },
                       hosts: { ["search-dev", "search-prd"] })
    }
}

@MainActor @Suite(.serialized) struct SSHTunnelsTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let dev = SSHConnection(id: UUID(), name: "dev", host: "search-dev", auth: .config)
    private let prd = SSHConnection(id: UUID(), name: "prd", host: "search-prd", auth: .password)
    private let project: Project

    init() { project = Project.make(name: "acme", sshConnections: [dev, prd]) }

    private func controller(_ ports: SSHTunnelPorts, prompter: Prompter = ScriptedPrompter()) throws -> AppController {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch(),
                                       prompter: prompter, ssh: ports)
        try controller.workspace.load()
        controller.workspace.mutate { [project] in $0.items = [.project(project)] }
        return controller
    }

    /// Off, then connecting until ssh authenticates, then on; switched off, it is off at once and its ssh is ended.
    @Test func aConnectionGoesOnWhenSshAuthenticatesAndOffWhenSwitched() async throws {
        let log = TunnelLog(), controller = try controller(log.ports()), tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        #expect(tunnels.state(of: dev.id, in: id) == .off)
        tunnels.toggle(dev, in: id)
        #expect(tunnels.state(of: dev.id, in: id) == .connecting)
        await eventually(describing: "ssh started") { log.tunnels.count == 1 }
        let ssh = log.tunnels[0]
        #expect(ssh.command == TunnelCommand(host: "search-dev", auth: .config, password: nil, askpass: "/bundle/hooks/ssh-askpass.sh"))
        ssh.say("Authenticated to bastion.example ([203.0.113.7]:22) using \"publickey\".")
        await eventually(describing: "on") { tunnels.state(of: dev.id, in: id) == .on }
        tunnels.toggle(dev, in: id)
        #expect(tunnels.state(of: dev.id, in: id) == .off)
        #expect(ssh.terminations == 1)
        await Task.yield()
        #expect(tunnels.state(of: dev.id, in: id) == .off)
    }

    /// An end nobody asked for fails with ssh's reason, and switching it again starts a new ssh.
    @Test func anUnaskedEndFailsWithSshsReason() async throws {
        let log = TunnelLog(), controller = try controller(log.ports()), tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(dev, in: id)
        await eventually(describing: "ssh started") { log.tunnels.count == 1 }
        log.tunnels[0].say("Permission denied (publickey).")
        log.tunnels[0].exit(255)
        await eventually(describing: "failed") { tunnels.state(of: dev.id, in: id) == .failed("Permission denied (publickey).") }
        tunnels.toggle(dev, in: id)
        #expect(tunnels.state(of: dev.id, in: id) == .connecting)
        await eventually(describing: "a second ssh") { log.tunnels.count == 2 }
    }

    /// A password connection hands ssh its saved password; without one it fails before starting ssh.
    @Test func aPasswordConnectionNeedsItsSavedPassword() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        let controller = try controller(log.ports(secrets: secrets)), tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(prd, in: id)
        await eventually(describing: "failed") {
            tunnels.state(of: prd.id, in: id) == .failed("No password is saved for prd. Set it in Edit Project.")
        }
        #expect(log.tunnels.isEmpty)
        secrets.set(prd.secretKey, "s3cret")
        tunnels.toggle(prd, in: id)
        await eventually(describing: "ssh started") { log.tunnels.count == 1 }
        #expect(log.tunnels[0].command.environment[TunnelCommand.passwordVariable] == "s3cret")
        #expect(log.tunnels[0].command.environment["SSH_ASKPASS"] == "/bundle/hooks/ssh-askpass.sh")
    }

    /// Switched on again while its ssh is still ending, the new ssh waits for the old one to be gone, through any
    /// number of switches meanwhile.
    @Test func aRestartWaitsForTheOldSshToEnd() async throws {
        let log = TunnelLog(), controller = try controller(log.ports()), tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        log.linger()
        tunnels.toggle(dev, in: id)
        await eventually(describing: "ssh started") { log.tunnels.count == 1 }
        let lingering = log.tunnels[0]
        tunnels.stop([dev.id], in: id)
        tunnels.start(dev, in: id)
        tunnels.stop([dev.id], in: id)
        tunnels.start(dev, in: id)
        #expect(tunnels.state(of: dev.id, in: id) == .connecting)
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.tunnels.count == 1)
        lingering.exit(143)
        await eventually(describing: "the second ssh") { log.tunnels.count == 2 }
        #expect(tunnels.state(of: dev.id, in: id) == .connecting)
    }

    /// Quitting ends every running ssh.
    @Test func shutdownEndsEveryTunnel() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        secrets.set(prd.secretKey, "s3cret")
        let controller = try controller(log.ports(secrets: secrets)), tunnels = controller.tunnels, id = project.id
        defer { try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(dev, in: id)
        tunnels.toggle(prd, in: id)
        await eventually(describing: "both started") { log.tunnels.count == 2 }
        controller.shutdown()
        #expect(log.tunnels.allSatisfy { $0.terminations == 1 })
    }

    /// The running groups are recorded while they run and forgotten once they end; at the next launch a recorded group
    /// still running its ssh is ended, and one whose id another process now has is left alone.
    @Test func theRecordEndsOnlyALeftoverTunnel() async throws {
        let record = dir.appendingPathComponent("ssh-tunnels.json"), log = TunnelLog()
        let controller = try controller(log.ports(record: record)), tunnels = controller.tunnels, id = project.id
        tunnels.toggle(dev, in: id)
        await eventually(describing: "recorded") { (try? Data(contentsOf: record)) != nil }
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [[String: Any]]
        #expect(written?.first?["pid"] as? Int == 1000 && written?.first?["host"] as? String == "search-dev")
        tunnels.stop([dev.id], in: id)
        await eventually(describing: "forgotten") { !FileManager.default.fileExists(atPath: record.path) }
        controller.shutdown()

        try JSONSerialization.data(withJSONObject: [["pid": 4242, "host": "search-dev"], ["pid": 4343, "host": "search-prd"]])
            .write(to: record)
        let next = TunnelLog()
        let relaunched = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")), preferences: .scratch(),
                                       ssh: next.ports(record: record, alive: [4242]))
        defer { relaunched.shutdown(); try? FileManager.default.removeItem(at: dir) }
        await eventually(describing: "the leftover ended") { next.endedPids == [4242] }
        #expect(!FileManager.default.fileExists(atPath: record.path))
    }

    // -- Edit Project ------------------------------------------------------------------------
    private func edit(_ controller: AppController, _ change: (ProjectSheetModel) -> Void) async -> ProjectSheetModel {
        let model = controller.projects.makeProjectSheet(ProjectPreparation(project: controller.state.project(id: project.id)!), editing: true)
        change(model)
        #expect(await model.save(), "Save failed: \(model.error ?? "no reason")")
        return model
    }

    /// Saved connections reach the workspace, and a typed password the Keychain under the connection's key.
    @Test func editProjectSavesConnectionsAndTheirPasswords() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        let controller = try controller(log.ports(secrets: secrets)), id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        controller.workspace.mutate { $0.updateProject(id: id) { $0.sshConnections = [] } }
        _ = await edit(controller) { model in
            model.connections = [ConnectionDraft(dev), ConnectionDraft(host: "search-prd")]
            model.connections[1].name = " prd "; model.connections[1].auth = .password; model.connections[1].password = "s3cret"
        }
        let saved = try #require(controller.state.project(id: id)?.sshConnections)
        #expect(saved.map(\.name) == ["dev", "prd"] && saved[1].host == "search-prd" && saved[1].auth == .password)
        #expect(secrets.get(saved[1].secretKey) == "s3cret" && secrets.values.count == 1)
    }

    /// A running connection whose host, auth or password changes is switched off; one left as it was keeps running.
    @Test func aChangedConnectionIsSwitchedOff() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        secrets.set(prd.secretKey, "old")
        let controller = try controller(log.ports(secrets: secrets)), tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(dev, in: id); tunnels.toggle(prd, in: id)
        await eventually(describing: "both started") { log.tunnels.count == 2 }
        _ = await edit(controller) { model in
            model.connections[0].name = "development"
            model.connections[1].password = "new"
        }
        #expect(tunnels.state(of: dev.id, in: id) == .connecting && tunnels.state(of: prd.id, in: id) == .off)
        #expect(secrets.get(prd.secretKey) == "new")
        _ = await edit(controller) { model in model.connections[0].host = "search-prd" }
        #expect(tunnels.state(of: dev.id, in: id) == .off)
    }

    /// A removed connection stops and its password leaves the Keychain; so does the password of one now signing in by
    /// the SSH config.
    @Test func aRemovedConnectionForgetsItsPassword() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        secrets.set(prd.secretKey, "s3cret")
        let controller = try controller(log.ports(secrets: secrets)), tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(prd, in: id)
        await eventually(describing: "started") { log.tunnels.count == 1 }
        _ = await edit(controller) { model in model.connections[1].auth = .config }
        #expect(tunnels.state(of: prd.id, in: id) == .off)
        await eventually(describing: "forgotten") { secrets.get(prd.secretKey) == nil }
        _ = await edit(controller) { model in model.connections[1].auth = .password; model.connections[1].password = "again" }
        #expect(secrets.get(prd.secretKey) == "again")
        _ = await edit(controller) { model in model.removeConnection(prd.id) }
        #expect(controller.state.project(id: id)?.sshConnections == [dev])
        await eventually(describing: "forgotten again") { secrets.get(prd.secretKey) == nil }
    }

    /// Removing the project stops its connections and forgets their passwords.
    @Test func removingTheProjectStopsItsConnections() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        secrets.set(prd.secretKey, "s3cret")
        let controller = try controller(log.ports(secrets: secrets), prompter: ScriptedPrompter(answering: "Remove"))
        let tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(dev, in: id)
        await eventually(describing: "started") { log.tunnels.count == 1 }
        await controller.projects.confirmRemove(project: project)
        #expect(controller.state.projects.isEmpty)
        #expect(log.tunnels[0].terminations == 1 && tunnels.state(of: dev.id, in: id) == .off)
        await eventually(describing: "forgotten") { secrets.get(prd.secretKey) == nil }
    }

    /// A failure is not left standing once its connection is edited or gone: setting the missing password clears it,
    /// and removing the project leaves it no state.
    @Test func aFailedConnectionIsClearedByAnEdit() async throws {
        let log = TunnelLog()
        let controller = try controller(log.ports(), prompter: ScriptedPrompter(answering: "Remove"))
        let tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(prd, in: id)
        await eventually(describing: "failed") { if case .failed = tunnels.state(of: prd.id, in: id) { true } else { false } }
        _ = await edit(controller) { model in model.connections[1].password = "s3cret" }
        #expect(tunnels.state(of: prd.id, in: id) == .off)

        tunnels.toggle(dev, in: id)
        await eventually(describing: "started") { log.tunnels.count == 1 }
        log.tunnels[0].exit(255)
        await eventually(describing: "dev failed") { if case .failed = tunnels.state(of: dev.id, in: id) { true } else { false } }
        await controller.projects.confirmRemove(project: project)
        #expect(tunnels.states(of: id).isEmpty)
    }

    /// A save that fails puts back the connections and the passwords that were saved, and the sheet says why: a
    /// Quit Without Saving after it finds each saved connection with its own password.
    @Test func aFailedSaveKeepsTheSavedConnectionsAndPasswords() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        secrets.set(prd.secretKey, "old")
        let controller = try controller(log.ports(secrets: secrets)), id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        #expect(controller.workspace.flush())
        try failSaves()
        let model = controller.projects.makeProjectSheet(ProjectPreparation(project: controller.state.project(id: id)!), editing: true)
        model.connections[1].host = "search-dev"; model.connections[1].password = "new"
        #expect(await model.save() == false)
        #expect(model.error != nil)
        #expect(controller.state.project(id: id)?.sshConnections == [dev, prd])
        #expect(secrets.get(prd.secretKey) == "old")
    }

    /// Removing a project forgets its passwords only once the workspace without it is saved.
    @Test func aFailedSaveOfARemovalKeepsItsPasswords() async throws {
        let secrets = MemorySecretStore(), log = TunnelLog()
        secrets.set(prd.secretKey, "s3cret")
        let controller = try controller(log.ports(secrets: secrets), prompter: ScriptedPrompter(answering: "Remove"))
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        #expect(controller.workspace.flush())
        try failSaves()
        await controller.projects.confirmRemove(project: project)
        try await Task.sleep(for: .milliseconds(100))
        #expect(secrets.get(prd.secretKey) == "s3cret")
    }

    /// Every save from now on fails: a folder stands where the save writes its backup.
    private func failSaves() throws {
        let store = StateStore(url: dir.appendingPathComponent("state.json"))
        try FileManager.default.createDirectory(at: store.backupURL, withIntermediateDirectories: true)
    }

    /// A Keychain that refuses the read says so, rather than that no password is saved.
    @Test func aRefusedKeychainReadSaysSo() async throws {
        var ports = TunnelLog().ports()
        ports.secrets = RefusingSecretStore()
        let controller = try controller(ports), tunnels = controller.tunnels, id = project.id
        defer { controller.shutdown(); try? FileManager.default.removeItem(at: dir) }
        tunnels.toggle(prd, in: id)
        await eventually(describing: "failed") {
            tunnels.state(of: prd.id, in: id) == .failed("The Keychain didn’t give AiTerm the password for prd.")
        }
    }
}

/// A Keychain whose every read is refused, as when the person denies AiTerm access.
private struct RefusingSecretStore: SecretStore, Sendable {
    func get(_ key: String) -> String? { nil }
    func read(_ key: String) -> SecretRead { .unavailable }
    func readCurrent(_ key: String) -> SecretRead { .unavailable }
    func set(_ key: String, _ value: String?) -> Bool { false }
}
