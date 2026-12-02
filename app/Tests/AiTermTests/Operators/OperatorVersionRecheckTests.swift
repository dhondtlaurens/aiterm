import Foundation
import Synchronization
import Testing
@testable import AiTerm
@testable import AiTermCore
@testable import AiTermTestSupport

/// The Operator's launch check reads Claude Code's version through `AgentVersions`, whose cache is
/// keyed on the executable's file stamp. A version manager's shim keeps that stamp across an upgrade,
/// so a cached version below the requirement is read again, past the cache, before it refuses.
@Suite @MainActor struct OperatorVersionRecheckTests {
    @Test(arguments: [true, false])
    func aStaleCachedVersionIsReadAgainBeforeTheOperatorIsRefused(upgraded: Bool) async throws {
        var world = SignalWorld(); let signal = world.signal(); _ = world.workingTask(signal: signal)
        let h = try SignalHarness(world); defer { h.cleanUp() }
        let folder = try ScratchFolder.make("aiterm-operator-shim-")
        defer { try? FileManager.default.removeItem(at: folder) }
        // The shim: the same file before and after the upgrade it dispatches to.
        let shim = folder.appendingPathComponent("claude")
        try Data("version manager shim".utf8).write(to: shim)
        let reported = Mutex("2.1.290")
        let reader = AgentVersions(executables: { ["claude": shim.path] }, shell: { _ in
            "claude\t\(reported.withLock { $0 }) (Claude Code)\n"
        })
        let daemon = RecordingDaemon(); let ports = OperatorPorts.scratch(versionReader: reader)
        defer { try? FileManager.default.removeItem(at: ports.home) }
        let cachedRead = ports.installedVersions
        let controller = SignalOperatorController(workspace: h.workspace, live: LiveSessions(workspace: h.workspace),
            work: WorkInFlight(), ports: ports, daemon: { daemon }, frame: { Frame(x: 0, y: 0, w: 400, h: 400) }, automatic: false)
        controller.tabsKnown = true; controller.sourceRegistrations = { _ in [] }
        controller.start(); await ports.work.settled(); defer { controller.stop() }
        #expect(daemon.requests("window.createTask").isEmpty, "2.1.290 is below the requirement")

        if upgraded { reported.withLock { $0 = "2.1.301" } }
        #expect(await BackgroundWork.run { cachedRead([.claude])[.claude] } == "2.1.290",
                "ordinary reads still answer from the cache the shim's stamp keeps")
        await controller.reconcile(); await ports.work.settled()
        #expect(daemon.requests("window.createTask").count == (upgraded ? 1 : 0))
        #expect(daemon.requests("operator.register").count == (upgraded ? 1 : 0))
        #expect(controller.chat.versionCompatible == upgraded)
        if upgraded {
            #expect(!controller.log.issues.current.contains { $0.source == .session })
            #expect(await BackgroundWork.run { cachedRead([.claude])[.claude] } == "2.1.301", "the fresh read is cached")
        } else {
            let issue = try #require(controller.log.issues.current.first { $0.source == .session })
            #expect(issue.text.contains("2.1.295"), "a genuinely old Claude Code is still refused")
        }
    }
}
