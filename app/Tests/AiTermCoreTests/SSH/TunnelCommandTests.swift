import Testing
import Foundation
@testable import AiTermCore

@Suite struct TunnelCommandTests {
    /// Every tunnel: no remote command, no terminal, a forward that cannot listen ends it, a dead server is noticed,
    /// authentication is logged, and the person's sharing or backgrounding cannot take it out of AiTerm's hands.
    static let common = ["-N", "-T", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                         "-o", "LogLevel=VERBOSE", "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ControlPersist=no",
                         "-o", "ForkAfterAuthentication=no"]

    /// Config auth never prompts: a key that needs a passphrase, a password or an unknown host fails instead.
    @Test func configAuthRunsInBatchMode() {
        let command = TunnelCommand(host: "search-dev", auth: .config, password: nil, askpass: nil)
        #expect(command.executable == "/usr/bin/ssh")
        #expect(command.arguments == Self.common + ["-o", "BatchMode=yes", "--", "search-dev"])
        #expect(command.environment == [:])
    }

    /// Password auth signs in by password only, whatever the config prefers, and hands the password to the askpass
    /// helper through the environment, once, never on the command line.
    @Test func passwordAuthAnswersThroughTheAskpassHelper() {
        let command = TunnelCommand(host: "search-prd", auth: .password, password: "s3cret", askpass: "/App/hooks/ssh-askpass.sh")
        #expect(command.arguments == Self.common + ["-o", "BatchMode=no", "-o", "NumberOfPasswordPrompts=1",
                                                    "-o", "PreferredAuthentications=password,keyboard-interactive",
                                                    "-o", "PasswordAuthentication=yes", "-o", "KbdInteractiveAuthentication=yes",
                                                    "--", "search-prd"])
        #expect(command.environment == ["SSH_ASKPASS": "/App/hooks/ssh-askpass.sh", "SSH_ASKPASS_REQUIRE": "force",
                                        TunnelCommand.passwordVariable: "s3cret"])
        #expect(!command.arguments.contains { $0.contains("s3cret") })
    }

}

@Suite struct TunnelReadingTests {
    /// Connecting until ssh logs its authentication to the host, then on.
    @Test func authenticationTurnsItOn() {
        var reading = TunnelReading()
        #expect(reading.state == .connecting)
        reading.read("debug1: Reading configuration data /Users/me/.ssh/config")
        reading.read("Warning: Permanently added 'bastion.example' (ED25519) to the list of known hosts.")
        #expect(reading.state == .connecting)
        reading.read("Authenticated to bastion.example ([203.0.113.7]:22) using \"publickey\".")
        #expect(reading.state == .on)
    }

    /// An exit nobody asked for fails with ssh's last line that says something, whatever it logged after.
    @Test func anUnaskedExitFailsWithSshsReason() {
        var reading = TunnelReading()
        reading.read("bind [127.0.0.1]:9201: Address already in use")
        reading.read("channel_setup_fwd_listener_tcpip: cannot listen to port: 9201")
        reading.read("Could not request local forwarding.")
        reading.read("Transferred: sent 2412, received 2756 bytes, in 0.1 seconds")
        reading.read("Bytes per second: sent 24120.0, received 27560.0")
        #expect(reading.ended(requested: false) == .failed("Could not request local forwarding."))
        var silent = TunnelReading()
        #expect(silent.ended(requested: false) == .failed("ssh ended without saying why."))
        silent.read("Authenticated to h ([203.0.113.7]:22) using \"publickey\".")
        silent.read("Timeout, server h not responding.")
        #expect(silent.ended(requested: false) == .failed("Timeout, server h not responding."))
    }

    /// An exit the person asked for is off, whatever ssh said.
    @Test func aRequestedExitIsOff() {
        var reading = TunnelReading()
        reading.read("Killed by signal 15.")
        #expect(reading.ended(requested: true) == .off)
    }
}
