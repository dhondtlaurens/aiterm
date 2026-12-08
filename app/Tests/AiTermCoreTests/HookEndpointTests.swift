import Foundation
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite(.blocking) struct HookEndpointTests {
    @Test func aVersionManagerShimIsResolvedBeforeTheClientChangesFolders() throws {
        let home = try ScratchFolder.make("python-shim-")
        defer { try? FileManager.default.removeItem(at: home) }
        let shim = home.appendingPathComponent("python3")
        let script = "#!/bin/sh\nif [ -f .python-version ]; then exit 87; fi\nexec "
            + AgentCommand.shellWord(HookClientRuntime.fixture.python.path) + " \"$@\"\n"
        try Data(script.utf8).write(to: shim)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shim.path)
        let resources = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provider = HookClientRuntimeProvider(resources: resources, findPython: { shim })
        let runtime = try #require(provider.resolve())
        let project = home.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("synthetic-uninstalled-version".utf8).write(to: project.appendingPathComponent(".python-version"))
        let args = runtime.arguments(mode: "mcp", endpoint: .fixture, route: "/mcp")
        #expect(try ProcessRunner.run(shim, args, in: project, timeout: 5).status == 87)
        #expect(runtime.python != shim)
        #expect(try ProcessRunner.run(runtime.python, args, in: project, timeout: 5).status == 0)
    }

    @Test func aUsersEndpointIsStableAndPrivate() {
        let home = URL(fileURLWithPath: "/Users/synthetic")
        #expect(HookEndpoint(home: home).socketPath == "/Users/synthetic/Library/Application Support/AiTerm/helper/hooks.sock")
        #expect(HookEndpoint(home: home) != HookEndpoint(home: URL(fileURLWithPath: "/Users/another")))
    }

    @Test func credentialsNeverBecomeClientArguments() throws {
        let runtime = HookClientRuntime(python: URL(fileURLWithPath: "/runtime/python"), script: URL(fileURLWithPath: "/bundle/daemon/aitermd/hook_client.py"))
        let words = runtime.arguments(mode: "mcp", endpoint: HookEndpoint(socketPath: "/private/hooks.sock"), route: "/operator",
                                      tokenFile: URL(fileURLWithPath: "/private/generation/token"))
        #expect(words.contains("-I"))
        #expect(words.contains("/private/generation/token"))
        #expect(!words.contains("Bearer"))
        #expect(!words.contains(where: { $0.contains("127.0.0.1") }))
    }

    @Test func runtimeDiscoveryIsSharedAndMissingResourcesNeverLaunchPython() throws {
        let calls = Mutex(0)
        let resources = HookClientRuntime.fixture.script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let provider = HookClientRuntimeProvider(resources: resources, findPython: {
            calls.withLock { $0 += 1 }
            return HookClientRuntime.fixture.python
        })
        let first = try #require(provider.resolve())
        #expect(first.script == HookClientRuntime.fixture.script)
        #expect(first.isUsable)
        #expect(provider.resolve() == first)
        #expect(calls.withLock { $0 } == 1)
        let absent = HookClientRuntimeProvider(resources: URL(fileURLWithPath: "/missing/resources"), findPython: {
            calls.withLock { $0 += 1 }
            return nil
        })
        #expect(absent.resolve() == nil)
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func aCompatibleBundleAtAnotherPathDoesNotCauseRepairLoops() throws {
        let folder = try ScratchFolder.make("client-bundle-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = FileManager.default
        let hooks = folder.appendingPathComponent("hooks")
        let daemon = folder.appendingPathComponent("daemon/aitermd")
        try manager.createDirectory(at: hooks, withIntermediateDirectories: true)
        try manager.createDirectory(at: daemon, withIntermediateDirectories: true)
        for name in ["aiterm-hook.sh", "hook-transport.sh", "claude-statusline-shim.sh", "agy-statusline-shim.sh"] {
            try manager.copyItem(at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent().appendingPathComponent(name),
                                 to: hooks.appendingPathComponent(name))
        }
        let script = daemon.appendingPathComponent("hook_client.py")
        try manager.copyItem(at: HookClientRuntime.fixture.script, to: script)
        let previous = HookClientRuntime(python: HookClientRuntime.fixture.python, script: script)
        let home = try ScratchFolder.make("client-home-")
        defer { try? manager.removeItem(at: home) }
        try CodexDriver(home: home, endpoint: .fixture, runtime: previous).install()
        #expect(CodexDriver(home: home, endpoint: .fixture, runtime: .fixture).state == .current)
        let shim = hooks.appendingPathComponent("claude-statusline-shim.sh").path
        try ClaudeDriver(home: home, endpoint: .fixture, shimPath: shim, runtime: previous).install()
        #expect(ClaudeDriver(home: home, endpoint: .fixture, shimPath: HookClientRuntime.fixture.hookCommand
            .deletingLastPathComponent().appendingPathComponent("claude-statusline-shim.sh").path, runtime: .fixture).state == .current)
        let agyShim = hooks.appendingPathComponent("agy-statusline-shim.sh").path
        try AgyDriver(home: home, endpoint: .fixture, shimPath: agyShim, runtime: previous).install()
        #expect(AgyDriver(home: home, endpoint: .fixture, shimPath: HookClientRuntime.fixture.hookCommand
            .deletingLastPathComponent().appendingPathComponent("agy-statusline-shim.sh").path, runtime: .fixture).state == .current)
    }

    @Test func hookCommandSchemaOneAndTwoAreAcceptedAndSuppressionIsDistinguished() throws {
        let folder = try ScratchFolder.make("hook-schema-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let hooks = folder.appendingPathComponent("hooks")
        let daemon = folder.appendingPathComponent("daemon/aitermd")
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: daemon, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: HookClientRuntime.fixture.hookCommand.deletingLastPathComponent().appendingPathComponent("hook-transport.sh"),
            to: hooks.appendingPathComponent("hook-transport.sh")
        )
        let script = daemon.appendingPathComponent("hook_client.py")
        try FileManager.default.copyItem(at: HookClientRuntime.fixture.script, to: script)
        let legacyHook = hooks.appendingPathComponent("aiterm-hook.sh")
        try Data("#!/bin/zsh -f\n# AiTerm hook command schema: 1.\n".utf8).write(to: legacyHook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacyHook.path)

        let legacyRuntime = HookClientRuntime(python: HookClientRuntime.fixture.python, script: script)
        #expect(legacyRuntime.isUsable)
        #expect(!HookClientRuntime.supportsSessionSuppression(at: legacyHook))
        #expect(HookClientRuntime.supportsSessionSuppression(at: HookClientRuntime.fixture.hookCommand))
        #expect(HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude", session: true).hasSuffix(" 'session'"))
        #expect(!HookClientRuntime.fixture.postCommand(endpoint: .fixture, route: "/hook/claude").hasSuffix(" 'session'"))
    }
}
