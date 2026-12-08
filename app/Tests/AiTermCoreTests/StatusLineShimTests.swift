import Foundation
import Testing
@testable import AiTermCore
@testable import AiTermTestSupport

/// Positive HTTP/Unix delivery, quiet failures, ordering and custom output are exercised by the
/// real bundled clients in daemon/tests/test_statusline_shim.py and test_agy_statusline_shim.py.
@Suite struct StatusLineShimTests {
    static let hooks = HookClientRuntime.fixture.hookCommand.deletingLastPathComponent()

    @Test func bundledClientsUseTheSamePerUserPathAsTheApp() throws {
        let home = URL(fileURLWithPath: "/h")
        let support = AiTermPaths.supportDirectory(home: home).path.replacingOccurrences(of: "/h/", with: "")
        for name in ["claude-statusline-shim.sh", "agy-statusline-shim.sh"] {
            let text = try String(contentsOf: Self.hooks.appendingPathComponent(name), encoding: .utf8)
            #expect(text.contains("$HOME/\(support)"))
            #expect(text.contains("$SUPPORT/helper/hooks.sock"))
            #expect(HookEndpoint(home: home).socketPath == "/h/" + support + "/helper/hooks.sock")
        }
        let source = try String(contentsOf: Self.hooks.appendingPathComponent("pi-aiterm-status.ts"), encoding: .utf8)
        #expect(source.components(separatedBy: PiDriver.socketPlaceholder).count == 2)
        #expect(source.components(separatedBy: PiDriver.sessionBundlePlaceholder).count == 2)
        #expect(source.hasPrefix("// AiTerm PI extension schema: \(PiDriver.schemaVersion)\n"))
    }

    @Test(.blocking) func anUnavailableHelperStillRunsTheOriginalWithoutPython() throws {
        let home = try ScratchFolder.make("shim-")
        defer { try? FileManager.default.removeItem(at: home) }
        let support = AiTermPaths.supportDirectory(home: home)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("printf 'mine:'; cat".utf8).write(to: AiTermPaths.statusLineOriginalURL(home: home, agent: .claude))
        let result = try ProcessRunner.run(Self.hooks.appendingPathComponent("claude-statusline-shim.sh"), [],
                                          environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
                                          input: Data("synthetic prompt".utf8), timeout: 5)
        #expect(result.status == 0 && result.stdout == "mine:synthetic prompt" && result.stderr.isEmpty)
    }
}
