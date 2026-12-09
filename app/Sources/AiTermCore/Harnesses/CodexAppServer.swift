import Foundation
import CryptoKit
import Synchronization
#if canImport(Darwin)
import Darwin
#endif

/// One short conversation with `codex app-server` over its standard input and output (JSON-RPC, one object a line):
/// `initialize`, `initialized`, then `account/rateLimits/read`, whose reply holds the account's usage-limit resets.
/// Codex answers with its own sign-in, so AiTerm handles no token (research, 1 Dec 2026).
///
/// The requests go into the pipe before the server starts, so no write can meet one that has gone. Standard input
/// then stays open until the reply is in: the server answers `initialize` and exits once its input ends,
/// before it has read the account. So, unlike `ProcessRunner`, this keeps the pipe open, reads replies as they come,
/// and ends the server itself — at the reply, or at the deadline, with SIGTERM and then SIGKILL. Blocking: call it off
/// the main actor.
public enum CodexAppServer {
    /// The three lines the rate-limits conversation sends, in order.
    static let requests = [
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"aiterm","version":"1"}}}"#,
        #"{"jsonrpc":"2.0","method":"initialized"}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":null}"#,
    ]
    /// The three lines the `hooks/list` conversation sends, in order.
    static let hooksListRequests = [
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"aiterm","version":"1"}}}"#,
        #"{"jsonrpc":"2.0","method":"initialized"}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"hooks/list","params":{}}"#,
    ]
    /// The six `sessionFlags` hook events AiTerm injects for Codex (`HooksListResponse.HookEventName`).
    public static let expectedSessionHookEvents: Set<String> = [
        "sessionStart", "userPromptSubmit", "subagentStart", "subagentStop", "stop", "permissionRequest",
    ]
    /// The most standard output a conversation keeps before it gives up on a reply.
    static let limit = 1 << 20

    /// Outcome of checking live trust of Codex's `-c` session hooks via `hooks/list`.
    public enum SessionHooksTrust: Equatable, Sendable {
        /// All six `sessionFlags` hooks are present, enabled, and `trustStatus == "trusted"`.
        case trusted
        /// At least one `sessionFlags` hook is untrusted, modified (stale hash), or disabled.
        case untrusted
        /// `hooks/list` failed, timed out, or returned an unexpected shape (fail closed).
        case checkFailed
    }

    private struct TrustCacheKey: Hashable, Sendable {
        let executableStamp: String
        let flagsDigest: String
        let configStamp: String
        let expectedEvents: String
    }

    private static let trustCache = Mutex<[TrustCacheKey: SessionHooksTrust]>([:])

    static func clearSessionHooksTrustCache() {
        trustCache.withLock { $0.removeAll() }
    }

    /// The `result` object of `account/rateLimits/read`, as JSON; nil when the server could not start, answered with
    /// an error, ended first, or said nothing by `timeout`.
    public static func readRateLimits(executable: URL, arguments: [String] = ["app-server"], environment: [String: String],
                                      timeout: TimeInterval = 10) -> Data? {
        converse(requests: requests, executable: executable, arguments: arguments, environment: environment, timeout: timeout)
    }

    /// The `result` object of `hooks/list`, as JSON, with `extraArguments` (the `-c` session overrides)
    /// passed before `app-server`; nil when the server could not start, answered with an error, ended
    /// first, or said nothing by `timeout`.
    public static func readHooksList(executable: URL, extraArguments: [String], environment: [String: String],
                                     timeout: TimeInterval = 5) -> Data? {
        converse(requests: hooksListRequests, executable: executable, arguments: extraArguments + ["app-server"],
                 environment: environment, timeout: timeout)
    }

    /// Parses a `hooks/list` `result` object (`HooksListResponse`) to decide whether all expected
    /// `sessionFlags` hooks are present, enabled, and `trusted`. Fails closed on unexpected shapes.
    public static func parseSessionHooksTrust(_ result: Data,
                                              expectedEvents: Set<String> = expectedSessionHookEvents) -> SessionHooksTrust {
        struct Response: Decodable {
            struct Entry: Decodable {
                struct Hook: Decodable {
                    let eventName: String
                    let source: String
                    let trustStatus: String
                    let enabled: Bool
                }
                let hooks: [Hook]
            }
            let data: [Entry]
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: result),
              !decoded.data.isEmpty else { return .checkFailed }
        let sessionHooks = decoded.data.flatMap(\.hooks).filter { $0.source == "sessionFlags" }
        guard !sessionHooks.isEmpty else { return .checkFailed }
        let seen = Set(sessionHooks.map(\.eventName))
        guard expectedEvents.isSubset(of: seen) else { return .checkFailed }
        return sessionHooks.allSatisfy { $0.trustStatus == "trusted" && $0.enabled } ? .trusted : .untrusted
    }

    /// Cached live trust check for Codex's `-c` session hooks, keyed on `(codexBinaryStamp,
    /// flagsDigest, config.toml Stamp, expectedEvents)`. Only deterministic `.trusted`/`.untrusted`
    /// outcomes are cached so a transient `.checkFailed` timeout retries on the next check.
    public static func sessionHooksTrusted(
        executable: URL,
        extraArguments: [String],
        home: URL,
        environment: [String: String],
        timeout: TimeInterval = 5,
        expectedEvents: Set<String> = expectedSessionHookEvents,
        read: ((_ executable: URL, _ extraArguments: [String], _ environment: [String: String], _ timeout: TimeInterval) -> Data?)? = nil
    ) -> SessionHooksTrust {
        let configURL = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0).appendingPathComponent("config.toml") }
            ?? home.appendingPathComponent(CodexDriver.configPath)
        let digest = SHA256.hash(data: Data(extraArguments.joined(separator: "\0").utf8))
            .map { String(format: "%02x", $0) }.joined()
        let key = TrustCacheKey(
            executableStamp: fileStamp(executable.path) + "|" + fileStamp(executable.resolvingSymlinksInPath().path),
            flagsDigest: digest,
            configStamp: fileStamp(configURL.path),
            expectedEvents: expectedEvents.sorted().joined(separator: ",")
        )
        if let cached = trustCache.withLock({ $0[key] }) { return cached }
        let reader = read ?? { Self.readHooksList(executable: $0, extraArguments: $1, environment: $2, timeout: $3) }
        guard let data = reader(executable, extraArguments, environment, timeout) else { return .checkFailed }
        let trust = parseSessionHooksTrust(data, expectedEvents: expectedEvents)
        if trust != .checkFailed {
            trustCache.withLock { $0[key] = trust }
        }
        return trust
    }

    private static func fileStamp(_ path: String) -> String {
        var info = stat()
        guard stat(path, &info) == 0 else { return "missing" }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }

    private static func converse(requests: [String], executable: URL, arguments: [String], environment: [String: String],
                                 timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        // Written before launch, while this process holds both ends: the requests are a few hundred bytes and fit the
        // empty pipe at once, and no write can meet a server that has already exited — which would raise SIGPIPE and
        // end AiTerm. The write end stays open: the server leaves once its input ends, before it has read the account.
        do {
            try input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
            try process.run()
        } catch { return nil }

        let answered = DispatchSemaphore(value: 0)
        let reply = Mutex<Data?>(nil)
        let reading = output.fileHandleForReading
        // A thread, not a queue: see `ProcessRunner`.
        let thread = Thread {
            defer { try? reading.close(); answered.signal() }
            var buffer = Data(), chunk = [UInt8](repeating: 0, count: 64 * 1024)
            // `read(2)`, not `FileHandle.read(upToCount:)`, which waits for the whole count or EOF: a line has to be
            // read as soon as it arrives, while the server is still up.
            while buffer.count < limit {
                let n = chunk.withUnsafeMutableBytes { read(reading.fileDescriptor, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { break }
                buffer.append(contentsOf: chunk[..<n])
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    switch answer(in: Data(line)) {
                    case .result(let result): reply.withLock { $0 = result }; return
                    case .error: return
                    case nil: continue
                    }
                }
            }
        }
        thread.stackSize = 512 * 1024
        thread.start()

        _ = answered.wait(timeout: .now() + max(0, timeout))
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        if exited.wait(timeout: .now() + 0.5) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            exited.wait()
        }
        process.waitUntilExit()
        return reply.withLock { $0 }
    }

    /// The server's answer to request 2.
    enum Answer: Equatable {
        /// Its `result` object, as JSON.
        case result(Data)
        /// An error reply, or a result that is not an object.
        case error
    }

    /// What one line of the server's output says about request 2; nil for any other line — a notification, another
    /// request's reply, or not JSON.
    static func answer(in line: Data) -> Answer? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let id = object["id"] as? NSNumber, CFGetTypeID(id) != CFBooleanGetTypeID(), id.intValue == 2 else { return nil }
        guard let result = object["result"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: result) else { return .error }
        return .result(data)
    }
}

/// Codex's resets, read through `codex app-server` wherever the login shell finds `codex`; nothing when it is not
/// installed, signed out, or signed in with an API key (no reset credits).
public struct LiveCodexResetsReader: UsageResetsReader {
    private let locate: @Sendable () -> String?

    public init(locate: @escaping @Sendable () -> String? = { LoginShellLocator.shared.locate(AgentKind.codex.harness.executable) }) {
        self.locate = locate
    }

    public func read(now: Int) -> UsageResets? {
        guard let path = locate() else { return nil }
        let environment = ProcessRunner.inheritedEnvironment.merging(ProcessRunner.environment(runningCLI: path),
                                                                     uniquingKeysWith: { _, override in override })
        guard let result = CodexAppServer.readRateLimits(executable: URL(fileURLWithPath: path), environment: environment) else { return nil }
        return UsageResets.codex(rateLimitsRead: result, readAt: now)
    }
}

public extension UsageResets {
    /// The `rateLimitResetCredits` summary of a `codex app-server` `account/rateLimits/read` result, the JSON
    /// object it answered with; nil when it holds none or not in the shape Codex 0.172 documents
    /// (`codex app-server generate-json-schema`, `GetAccountRateLimitsResponse`). Only `available` credits
    /// count; a credit listed twice counts once.
    static func codex(rateLimitsRead result: Data, readAt: Int) -> UsageResets? {
        guard let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
              let summary = object["rateLimitResetCredits"] as? [String: Any],
              let count = integer(summary["availableCount"]), count >= 0 else { return nil }
        guard let credits = summary["credits"] as? [Any] else {
            return UsageResets(available: count, items: [], detailsKnown: false, readAt: readAt)
        }
        var seen = Set<String>()
        let items = credits.compactMap { entry -> UsageReset? in
            guard let credit = entry as? [String: Any], let id = credit["id"] as? String, !id.isEmpty,
                  credit["status"] as? String == "available", seen.insert(id).inserted else { return nil }
            let title = (credit["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return UsageReset(id: id, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? Self.untitled,
                              expiresAt: integer(credit["expiresAt"]))
        }
        .sorted { ($0.expiresAt ?? .max) < ($1.expiresAt ?? .max) }
        return UsageResets(available: max(count, items.count), items: items, detailsKnown: true, readAt: readAt)
    }

    /// A whole number from JSON: `NSNumber` holds both ints and booleans, so a boolean is refused by name.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) < 1e15 else { return nil }
        return number.intValue
    }
}
