import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

/// The bundled askpass helper, run as ssh runs it: the prompt as its one argument, the password in its environment.
/// It answers a password prompt and refuses every other one with no output. Blocking: it runs the helper.
@Suite(.blocking) struct SSHAskpassTests {
    private static let helper = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("hooks/ssh-askpass.sh")

    private func ask(_ prompt: String, password: String? = "s3 cr\\et$") throws -> ProcessOutput {
        var environment = ["PATH": "/usr/bin:/bin"]
        environment[TunnelCommand.passwordVariable] = password
        return try ProcessRunner.run(Self.helper, [prompt], environment: environment, timeout: 5)
    }

    @Test(arguments: ["sam@bastion.example's password: ", "Password:", "Enter PASSWORD:\n"])
    func aPasswordPromptGetsThePassword(prompt: String) throws {
        let out = try ask(prompt)
        #expect(out.status == 0 && out.stdout == "s3 cr\\et$\n")
    }

    @Test(arguments: [
        "The authenticity of host 'bastion.example (203.0.113.7)' can't be established.\nED25519 key fingerprint is SHA256:abc.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? ",
        "Verification code: ",
        "Enter passphrase for key '/Users/sam/.ssh/id_ed25519': ",
    ])
    func anyOtherPromptIsRefusedWithNoOutput(prompt: String) throws {
        let out = try ask(prompt)
        #expect(out.status != 0 && out.stdout.isEmpty)
    }

    @Test func noPasswordInItsEnvironmentAnswersNothing() throws {
        let out = try ask("sam@bastion.example's password: ", password: nil)
        #expect(out.status != 0 && out.stdout.isEmpty)
    }
}
