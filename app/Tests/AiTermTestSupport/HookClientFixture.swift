import Foundation
import AiTermCore

public extension HookClientRuntime {
    /// Bundle resources from this checkout; discovery never reads the person's login shell.
    static let fixture: HookClientRuntime = {
        // scripts/test.sh runs Swift tests in app/. These cross-target resources have explicit
        // hooks/* and hook_client.py routes to every consuming test target in test-routes.tsv.
        let package = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let root = package.lastPathComponent == "app" ? package.deletingLastPathComponent() : package
        guard let path = ProcessInfo.processInfo.environment["AITERM_TEST_PYTHON"], path.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: path) else {
            preconditionFailure("Run Swift tests through scripts/test.sh with Python 3.11 or newer.")
        }
        return HookClientRuntime(python: URL(fileURLWithPath: path),
                                 script: root.appendingPathComponent("daemon/aitermd/hook_client.py"))
    }()
}

public extension HookEndpoint {
    static var fixture: HookEndpoint { HookEndpoint(socketPath: "/tmp/synthetic/helper/hooks.sock") }
}
