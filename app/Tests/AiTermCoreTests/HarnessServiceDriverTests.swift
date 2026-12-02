@testable import AiTermTestSupport
import Foundation
import Synchronization
import Testing
@testable import AiTermCore

/// What the Settings card sees of each driver's files, through `HarnessService`: the same rules
/// for every harness — a link to nothing is unreadable (so Install is not offered), and a refusal
/// reaches the card as its own sentence, not "The operation couldn’t be completed."
@Suite(.blocking) struct HarnessServiceDriverTests {
    let shim = "/Applications/AiTerm.app/Contents/Resources/hooks/claude-statusline-shim.sh"

    func service(home: URL) -> HarnessService {
        HarnessService(home: home, endpoint: .fixture, clientRuntime: .fixture,
                       runner: HarnessCommandRunner(locate: { _ in "/bin/sh" },
                                                    run: { _, _, _, _ in ProcessOutput(status: 0, stdout: "", stderr: "", timedOut: false) }),
                       resources: HarnessResources([.claude: shim], installationAllowed: true, unavailableReason: nil))
    }

    @Test(arguments: [(AgentKind.claude, ".claude/settings.json"), (AgentKind.codex, ".codex/config.toml")])
    func aDanglingSettingsLinkIsUnreadableAndNotOffered(agent: AgentKind, path: String) async throws {
        let home = try ScratchFolder.make("aiterm-svc-drv-"); defer { try? FileManager.default.removeItem(at: home) }
        let link = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        let missing = home.appendingPathComponent("dotfiles/gone")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: missing)

        let snapshot = await service(home: home).probe(agent)
        #expect(snapshot.integrationState == .unreadable)
        #expect(!snapshot.canInstall)
        #expect(snapshot.summary == "~/\(path) links to \(missing.path), which does not exist.")
        await #expect(throws: HarnessServiceError.self) { _ = try await service(home: home).install(agent) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == missing.path)
    }

    /// Repair after the Python AiTerm found was removed: the service resolves the client runtime again rather than
    /// keeping the drivers and test client it built from the first interpreter until AiTerm restarts.
    @Test func installAndTestUseAnotherInterpreterOnceTheFirstIsGone() async throws {
        let home = try ScratchFolder.make("aiterm-svc-drv-"); defer { try? FileManager.default.removeItem(at: home) }
        let bin = try ScratchFolder.make("aiterm-svc-py-"); defer { try? FileManager.default.removeItem(at: bin) }
        // A stand-in interpreter: it answers the one question AiTerm asks of a Python, which executable ran and
        // whether it is new enough, naming itself.
        func interpreter(_ name: String) throws -> URL {
            let url = bin.appendingPathComponent(name)
            try "#!/bin/sh\nprintf '{\"executable\": \"%s\", \"supported\": true}\\n' \"$0\"\n"
                .write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        let first = try interpreter("python-first"), second = try interpreter("python-second")
        let resources = HookClientRuntime.fixture.script
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provider = HookClientRuntimeProvider(resources: resources, findPython: {
            [first, second].first { FileManager.default.isExecutableFile(atPath: $0.path) }
        })
        let posted = Mutex<[URL?]>([])
        let transport = HarnessTestTransport { _, _, _, runtime in
            posted.withLock { $0.append(runtime?.python) }
            throw URLError(.cannotConnectToHost)
        }
        let service = HarnessService(
            home: home, endpoint: .fixture, resolveClientRuntime: { provider.resolve() },
            runner: HarnessCommandRunner(locate: { _ in "/bin/sh" },
                                         run: { _, _, _, _ in ProcessOutput(status: 0, stdout: "", stderr: "", timedOut: false) }),
            resources: HarnessResources([.claude: shim], installationAllowed: true, unavailableReason: nil),
            testTransport: transport)

        #expect(await service.probe(.claude).integrationState == .missing, "the first interpreter was found")
        #expect(provider.resolve()?.python == first)
        try FileManager.default.removeItem(at: first)

        let installed = try await service.install(.claude)
        // Claude's hooks run the bundled shell command, which names no interpreter: what proves the new one is that
        // the install, which a driver holding the removed interpreter refuses, succeeds, and the test client's post.
        #expect(installed.integrationState == .current)
        _ = await service.test(installed)
        #expect(!posted.withLock { $0 }.isEmpty)
        #expect(posted.withLock { $0 }.allSatisfy { $0 == second }, "the test client holds the new interpreter too")
    }

    /// The card shows `localizedDescription`, so a refusal must carry its own sentence.
    @Test func aRefusedMergeExplainsItself() throws {
        let home = try ScratchFolder.make("aiterm-svc-drv-"); defer { try? FileManager.default.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: home.appendingPathComponent("gone.json"))
        let error = #expect(throws: (any Error).self) {
            try ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: .fixture).install()
        }
        #expect(error?.localizedDescription.hasPrefix("Refusing to") == true)
        #expect(error?.localizedDescription.contains("gone.json") == true)
    }
}
