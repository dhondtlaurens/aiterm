import Foundation
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

/// Real ssh, through `SSHTunnels` and the app's own ports, against an unprivileged `/usr/sbin/sshd -D` on a free
/// loopback port with a throwaway host key and client key. The test's start port puts a scratch `-F` configuration in
/// front of the app's own command, and that configuration names a scratch known-hosts file; the person's own `~/.ssh` is never read.
///
/// Opt-in with `AITERM_LIVE_SSH=1`: it starts sshd and ssh on this Mac. Blocking: it runs ssh-keygen and nc.
@MainActor @Suite(.serialized, .blocking, .enabled(if: ProcessInfo.processInfo.environment["AITERM_LIVE_SSH"] == "1"))
struct SSHLiveTests {
    private static let helper = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("hooks/ssh-askpass.sh")

    /// The sshd, and the scratch folder its keys and ssh's configuration are in. Short, under /tmp: a control
    /// socket's path has to fit in a `sockaddr_un`.
    private final class Server {
        let dir: URL, port: Int, forward: Int
        private let sshd = Process()
        var config: String { dir.appendingPathComponent("ssh_config").path }

        init() throws {
            dir = URL(fileURLWithPath: "/tmp/ats-" + UUID().uuidString.prefix(8).lowercased())
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            port = try Self.freePort(); forward = try Self.freePort()
            for key in ["host_key", "client"] {
                let out = try ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
                                                ["-q", "-t", "ed25519", "-N", "", "-f", path(key)], timeout: 10)
                guard out.status == 0 else { throw ActionUnavailable("ssh-keygen: \(out.stderr)") }
            }
            try write("authorized_keys", String(contentsOfFile: path("client.pub"), encoding: .utf8))
            try write("sshd_config", """
                Port \(port)
                ListenAddress 127.0.0.1
                HostKey \(path("host_key"))
                PidFile \(path("sshd.pid"))
                AuthorizedKeysFile \(path("authorized_keys"))
                StrictModes no
                UsePAM no
                PasswordAuthentication no
                KbdInteractiveAuthentication no
                AllowTcpForwarding yes

                """)
            let hostKey = try String(contentsOfFile: path("host_key.pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
            try write("known_hosts", "[127.0.0.1]:\(port) \(hostKey)\n")
            try write("empty_known_hosts", "")
            // live-known asks for connection sharing and backgrounding, which the tunnel's own options must override.
            try write("ssh_config", """
                Host live-known live-unknown
                  HostName 127.0.0.1
                  Port \(port)
                  User \(NSUserName())
                  IdentityFile \(path("client"))
                  IdentitiesOnly yes
                  GlobalKnownHostsFile /dev/null
                Host live-known
                  UserKnownHostsFile \(path("known_hosts"))
                  StrictHostKeyChecking yes
                  LocalForward 127.0.0.1:\(forward) 127.0.0.1:\(port)
                  ControlMaster auto
                  ControlPath \(dir.path)/cm-%C
                  ControlPersist yes
                  ForkAfterAuthentication yes
                Host live-unknown
                  UserKnownHostsFile \(path("empty_known_hosts"))
                  StrictHostKeyChecking ask

                """)
            sshd.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
            sshd.arguments = ["-D", "-e", "-f", path("sshd_config")]
            sshd.standardError = FileHandle(forWritingAtPath: "/dev/null")
            try sshd.run()
            let deadline = Date().addingTimeInterval(5)
            while !listens(port) {
                guard Date() < deadline else { throw ActionUnavailable("sshd did not listen on \(port)") }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }

        func stop() {
            sshd.terminate(); sshd.waitUntilExit()
            try? FileManager.default.removeItem(at: dir)
        }

        func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
        private func write(_ name: String, _ text: String) throws { try text.write(toFile: path(name), atomically: true, encoding: .utf8) }

        func listens(_ port: Int) -> Bool {
            (try? ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/nc"), ["-z", "127.0.0.1", String(port)], timeout: 2))?.status == 0
        }

        /// The ssh processes still running this scratch configuration.
        var sshLeft: Bool {
            (try? ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/pgrep"), ["-f", "ssh .*-F \(config)"], timeout: 2))?.status == 0
        }

        private static func freePort() throws -> Int {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: 0,
                                      sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bound = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
            }
            guard bound else { throw ActionUnavailable("no free port") }
            return Int(UInt16(bigEndian: address.sin_port))
        }
    }

    /// The app's own ports, ssh pointed at the scratch configuration and the repository's helper.
    private func controller(_ server: Server, secrets: MemorySecretStore, project: Project) throws -> AppController {
        let live = SSHTunnelPorts.live(secrets: secrets, bundledResourcesURL: nil, supportDirectory: server.dir)
        var ports = live
        ports.askpass = Self.helper.path
        ports.record = nil
        let config = server.config
        ports.start = { command, onLine in
            var command = command
            command.arguments = ["-F", config] + command.arguments
            return try live.start(command, onLine)
        }
        let controller = AppController(store: StateStore(url: server.dir.appendingPathComponent("state.json")), preferences: .scratch(), ssh: ports)
        try controller.workspace.load()
        controller.workspace.mutate { $0.items = [.project(project)] }
        return controller
    }

    /// On once ssh authenticates, its forward listening; off closes the forward and leaves no ssh, though the
    /// configuration asks for a persisting master and a forked ssh.
    @Test func aConfigConnectionForwardsUntilSwitchedOff() async throws {
        let server = try Server()
        defer { server.stop() }
        let connection = SSHConnection(id: UUID(), name: "dev", host: "live-known", auth: .config)
        let project = Project.make(name: "acme", sshConnections: [connection])
        let controller = try controller(server, secrets: MemorySecretStore(), project: project), tunnels = controller.tunnels
        defer { controller.shutdown() }
        tunnels.toggle(connection, in: project.id)
        await eventually(describing: "on", timeout: 10) { tunnels.state(of: connection.id, in: project.id) == .on }
        #expect(server.listens(server.forward))
        tunnels.toggle(connection, in: project.id)
        await eventually(describing: "the forward closed and no ssh left", timeout: 10) { !server.listens(server.forward) && !server.sshLeft }
        #expect(tunnels.state(of: connection.id, in: project.id) == .off)
    }

    /// An unknown host key fails the connection, whichever way it signs in, within seconds and without a prompt.
    @Test(arguments: [SSHConnection.Auth.config, .password])
    func anUnknownHostKeyFails(auth: SSHConnection.Auth) async throws {
        let server = try Server()
        defer { server.stop() }
        let secrets = MemorySecretStore()
        let connection = SSHConnection(id: UUID(), name: "prd", host: "live-unknown", auth: auth)
        secrets.set(connection.secretKey, "unused")
        let project = Project.make(name: "acme", sshConnections: [connection])
        let controller = try controller(server, secrets: secrets, project: project), tunnels = controller.tunnels
        defer { controller.shutdown() }
        tunnels.toggle(connection, in: project.id)
        await eventually(describing: "failed", timeout: 10) { tunnels.state(of: connection.id, in: project.id) != .connecting }
        #expect(tunnels.state(of: connection.id, in: project.id) == .failed("Host key verification failed."))
        #expect(!server.sshLeft)
    }
}
