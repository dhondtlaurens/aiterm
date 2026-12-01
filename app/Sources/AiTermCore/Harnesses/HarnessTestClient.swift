import Foundation

public struct HarnessTestTransport: Sendable {
    public var post: @Sendable (_ endpoint: HookEndpoint, _ route: String, _ body: Data,
                                _ runtime: HookClientRuntime?) async throws -> Data

    public init(post: @escaping @Sendable (HookEndpoint, String, Data, HookClientRuntime?) async throws -> Data) {
        self.post = post
    }

    public static let live = HarnessTestTransport { endpoint, route, body, runtime in
        guard let runtime else { throw URLError(.cannotConnectToHost) }
        return try await BackgroundWork.run {
            guard runtime.isUsable else { throw URLError(.cannotConnectToHost) }
            let result = try ProcessRunner.run(runtime.hookCommand, [endpoint.socketPath, route, "2"],
                                               in: FileManager.default.temporaryDirectory, input: body, timeout: 3)
            guard result.status == 0, !result.timedOut else { throw URLError(.badServerResponse) }
            return Data(result.stdout.utf8)
        }
    }
}

/// The daemon and delivery checks a Test adds to a card.
public struct HarnessTestResult: Equatable, Sendable {
    public var checks: [HarnessCheck]

    public init(checks: [HarnessCheck]) { self.checks = checks }
}

public struct HarnessTestClient: Sendable {
    private let runner: HarnessCommandRunner
    private let transport: HarnessTestTransport
    private let endpoint: HookEndpoint
    private let runtime: HookClientRuntime?

    public init(runner: HarnessCommandRunner = .live,
                transport: HarnessTestTransport = .live,
                endpoint: HookEndpoint = HookEndpoint(), runtime: HookClientRuntime? = nil) {
        self.runner = runner
        self.transport = transport
        self.endpoint = endpoint; self.runtime = runtime
    }

    /// Posts a test event to `endpoint`, the daemon's path for a driver's events, as an HTTP
    /// driver's hook would.
    public func testHTTP(endpoint: String) async -> HarnessTestResult {
        let daemon = await daemonCheck(route: endpoint)
        guard daemon.passed else { return HarnessTestResult(checks: [daemon, skippedDeliveryCheck()]) }
        let passed = await roundTrip(route: endpoint, requestKey: "_aiterm_test_id", responseKey: "testId")
        return HarnessTestResult(checks: [daemon, deliveryCheck(passed: passed,
            explanation: passed ? nil : "AiTerm did not receive the test event.")])
    }

    public func testPi(extensionPath: String) async -> HarnessTestResult {
        let daemon = await daemonCheck(route: Harness.pi.hookEndpoint)
        guard daemon.passed else { return HarnessTestResult(checks: [daemon, skippedDeliveryCheck()]) }
        // Both launch processes, which the cooperative pool must not wait on.
        let runner = self.runner
        guard let executable = await BackgroundWork.run({ runner.locate(Harness.pi.executable) }) else {
            return HarnessTestResult(checks: [daemon, deliveryCheck(passed: false, explanation: "PI CLI is unavailable.")])
        }
        let id = UUID().uuidString
        let processResult: ProcessOutput
        do {
            processResult = try await BackgroundWork.run {
                try runner.run(executable, [
                    "--offline", "--mode", "rpc", "--no-session", "--no-extensions",
                    "--extension", extensionPath,
                ], ["PI_OFFLINE": "1", "AITERM_INTEGRATION_TEST": id], 5)
            }
        } catch {
            return HarnessTestResult(checks: [daemon, deliveryCheck(passed: false,
                                                  explanation: "PI couldn’t start the driver.")])
        }
        if processResult.timedOut {
            return HarnessTestResult(checks: [daemon, deliveryCheck(passed: false,
                                                       explanation: "PI did not load the driver in time.")])
        }
        let marker = "AITERM_INTEGRATION_TEST_OK=\(id)"
        let confirmed = processResult.stderr.split(whereSeparator: \Character.isNewline).contains { $0 == marker }
        guard processResult.status == 0, confirmed else {
            return HarnessTestResult(checks: [daemon, deliveryCheck(passed: false,
                                                       explanation: "PI did not confirm the driver.")])
        }
        return HarnessTestResult(checks: [daemon, deliveryCheck(passed: true, explanation: nil)])
    }

    private func daemonCheck(route: String) async -> HarnessCheck {
        let passed = await roundTrip(route: route, requestKey: "_aiterm_daemon_test_id", responseKey: "daemonTestId")
        return HarnessCheck(.daemon, passed: passed, explanation: passed ? nil : "AiTerm’s helper is unavailable.")
    }

    private func roundTrip(route: String, requestKey: String, responseKey: String) async -> Bool {
        let id = UUID().uuidString
        do {
            let body = try JSONSerialization.data(withJSONObject: [requestKey: id])
            let data = try await transport.post(endpoint, route, body, runtime)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return object?["ok"] as? Bool == true && object?[responseKey] as? String == id
        } catch { return false }
    }

    private func deliveryCheck(passed: Bool, explanation: String?) -> HarnessCheck {
        HarnessCheck(.delivery, passed: passed, explanation: explanation)
    }

    private func skippedDeliveryCheck() -> HarnessCheck {
        deliveryCheck(passed: false, explanation: "Status delivery was not tested because AiTerm’s helper is unavailable.")
    }
}
