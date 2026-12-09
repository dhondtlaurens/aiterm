import Foundation
import Synchronization

/// A fixed path inside this account's private helper namespace, never a network address.
public struct HookEndpoint: Equatable, Sendable {
    public let socketPath: String
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        socketPath = AiTermPaths.supportDirectory(home: home).appendingPathComponent("helper/hooks.sock").path
    }
    public init(socketPath: String) { self.socketPath = socketPath }
}

/// Shared by helper startup, Settings and Operator launch; never resolve Python on a hook tick.
public final class HookClientRuntimeProvider: Sendable {
    private let resources: URL?
    private let findPython: @Sendable () -> URL?
    private let cached = Mutex<HookClientRuntime?>(nil)
    public init(resources: URL?, findPython: @escaping @Sendable () -> URL? = { PythonLocator.find() }) {
        self.resources = resources; self.findPython = findPython
    }
    public func resolve() -> HookClientRuntime? {
        cached.withLock { value in
            if let value, value.isUsable { return value }
            guard let resources,
                  HookClientRuntime.hasMarker(resources.appendingPathComponent("daemon/aitermd/hook_client.py"),
                                              "# AiTerm helper client schema: 1") else { return nil }
            value = HookClientRuntime.bundled(resourceURL: resources, python: findPython())
            return value
        }
    }
}

/// Absolute client resources resolved once, outside hook callbacks and off the main actor.
public struct HookClientRuntime: Equatable, Sendable {
    public let python: URL
    public let script: URL
    public var hookCommand: URL { script.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("hooks/aiterm-hook.sh") }

    public init(python: URL, script: URL) { self.python = python; self.script = script }

    private static let interpreters = Mutex<[String: Bool]>([:])

    /// Validate an installed interpreter too, once per executable identity. Probes must not call
    /// an executable named Python healthy merely because it exists, or spawn it on every read.
    private var pythonIsSupported: Bool {
        let target = python.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: target.path) else { return false }
        let identity = [python.path, target.path, String(describing: attributes[.systemFileNumber]),
                        String(describing: attributes[.modificationDate]), String(describing: attributes[.size])].joined(separator: "\0")
        return Self.interpreters.withLock { answers in
            if let answer = answers[identity] { return answer }
            let answer = PythonLocator.resolvedExecutable(python)?.resolvingSymlinksInPath() == target
            answers[identity] = answer
            return answer
        }
    }

    public static func bundled(resourceURL: URL?, python: URL?) -> HookClientRuntime? {
        guard let resourceURL, let candidate = python, !BundleLocation.isTranslocated(resourceURL.path),
              let python = PythonLocator.resolvedExecutable(candidate) else { return nil }
        let value = HookClientRuntime(python: python, script: resourceURL.appendingPathComponent("daemon/aitermd/hook_client.py"))
        return value.isUsable ? value : nil
    }

    public var isUsable: Bool {
        let manager = FileManager.default
        return python.path.hasPrefix("/") && manager.isExecutableFile(atPath: python.path)
            && Self.hasMarker(script, "# AiTerm helper client schema: 1")
            && manager.isExecutableFile(atPath: hookCommand.path)
            && (Self.hasMarker(hookCommand, "# AiTerm hook command schema: 2")
                || Self.hasMarker(hookCommand, "# AiTerm hook command schema: 1"))
            && Self.hasMarker(hookCommand.deletingLastPathComponent().appendingPathComponent("hook-transport.sh"),
                              "# AiTerm hook transport schema: 1")
            && pythonIsSupported
    }

    static func supportsSessionSuppression(at hookCommand: URL) -> Bool {
        hasMarker(hookCommand, "# AiTerm hook command schema: 2")
    }

    static func hasMarker(_ url: URL, _ marker: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 256)).map { String(decoding: $0, as: UTF8.self).contains(marker) } ?? false
    }

    public static func currentStatusLine(_ path: String) -> Bool {
        hasMarker(URL(fileURLWithPath: path), "# AiTerm status-line schema: 2")
            && FileManager.default.isExecutableFile(atPath: path)
            && hasMarker(URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("hook-transport.sh"),
                         "# AiTerm hook transport schema: 1")
    }

    public func arguments(mode: String, endpoint: HookEndpoint, route: String, tokenFile: URL? = nil,
                          tokenFileEnv: String? = nil, extraArguments: [String] = []) -> [String] {
        ["-I", script.path, mode, "--socket", endpoint.socketPath, "--route", route]
            + (route == "/mcp" ? ["--timeout", "2"] : [])
            + (tokenFile.map { ["--token-file", $0.path] } ?? [])
            + (tokenFileEnv.map { ["--token-file-env", $0] } ?? [])
            + extraArguments
    }

    func postCommand(endpoint: HookEndpoint, route: String, timeout: String = "2", session: Bool = false) -> String {
        let words = [hookCommand.path, endpoint.socketPath, route, timeout] + (session ? ["session"] : [])
        return words.map(Self.shellWord).joined(separator: " ")
    }

    /// Always quote: compatibility templates also remain shell-safe when their placeholders are filled.
    static func shellWord(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    func installedCommand(_ command: String, endpoint: HookEndpoint, route: String, timeout: String = "2") -> String? {
        installedHookScript(from: command, endpoint: endpoint, route: route, timeout: timeout) != nil ? command : nil
    }

    /// The runnable `aiterm-hook.sh` path referenced by an installed global hook command for
    /// `endpoint`, `route`, and `timeout`, when that command comes from a usable AiTerm bundle.
    func installedHookScript(from command: String, endpoint: HookEndpoint, route: String, timeout: String = "2") -> URL? {
        let suffix = " " + [endpoint.socketPath, route, timeout].map(Self.shellWord).joined(separator: " ")
        guard command.hasSuffix(suffix) else { return nil }
        let quoted = String(command.dropLast(suffix.count))
        guard quoted.first == "'", quoted.last == "'" else { return nil }
        let path = String(quoted.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
        guard Self.shellWord(path) == quoted else { return nil }
        let root = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        let candidate = HookClientRuntime(python: python, script: root.appendingPathComponent("daemon/aitermd/hook_client.py"))
        return candidate.isUsable && candidate.hookCommand.path == path ? candidate.hookCommand : nil
    }
}
