import Foundation

/// The ssh a switched-on connection runs: `-N`, no window, as the leader of a process group of AiTerm's.
///
/// The command line's `-o` options win over `~/.ssh/config`, so the person's connection sharing
/// (`ControlMaster`, `ControlPath`, `ControlPersist`) and backgrounding (`ForkAfterAuthentication`) can
/// neither attach the tunnel to a master AiTerm did not start nor move ssh out of the group AiTerm ends.
/// Config auth runs in batch mode and so never prompts. Password auth signs in by password only, whatever
/// the config prefers, and answers the password prompt through the bundled askpass helper, which reads the
/// password from ssh's environment, never its command line.
public struct TunnelCommand: Equatable, Sendable {
    public static let ssh = "/usr/bin/ssh"
    /// Where the askpass helper finds the password.
    public static let passwordVariable = "AITERM_SSH_PASSWORD"

    public var executable = TunnelCommand.ssh
    public var arguments: [String]
    /// Added to the inherited environment.
    public var environment: [String: String]

    public init(host: String, auth: SSHConnection.Auth, password: String?, askpass: String?) {
        var arguments = ["-N", "-T"]
        for option in ["ExitOnForwardFailure=yes", "ServerAliveInterval=15", "ServerAliveCountMax=3", "LogLevel=VERBOSE",
                       "ControlMaster=no", "ControlPath=none", "ControlPersist=no", "ForkAfterAuthentication=no"] {
            arguments += ["-o", option]
        }
        switch auth {
        case .config:
            arguments += ["-o", "BatchMode=yes"]
            environment = [:]
        case .password:
            arguments += ["-o", "BatchMode=no", "-o", "NumberOfPasswordPrompts=1",
                          "-o", "PreferredAuthentications=password,keyboard-interactive",
                          "-o", "PasswordAuthentication=yes", "-o", "KbdInteractiveAuthentication=yes"]
            environment = ["SSH_ASKPASS": askpass ?? "", "SSH_ASKPASS_REQUIRE": "force", Self.passwordVariable: password ?? ""]
        }
        self.arguments = arguments + ["--", host]
    }
}
