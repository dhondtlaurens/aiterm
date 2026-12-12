import Foundation
import Synchronization

/// A profile override is fixed for this launch once the login shell answers.
/// A missing override is a valid answer. A failed shell must be retried.
final class HarnessDirectory: Sendable {
    enum Resolution: Equatable, Sendable {
        case resolved(String?)
        case unavailable
    }

    private let cached = Mutex<Resolution?>(nil)
    private let read: @Sendable () -> Resolution

    init(_ value: String?) {
        read = { .resolved(value.nonEmpty) }
    }

    init(_ locator: LoginShellLocator, value: @escaping @Sendable (LoginShellLocator.Answers) -> String?) {
        read = {
            guard let answers = locator.current() else { return .unavailable }
            return .resolved(value(answers).nonEmpty)
        }
    }

    func resolve() -> Resolution {
        if let answer = cached.withLock({ $0 }) { return answer }
        let answer = read()
        guard case .resolved = answer else { return .unavailable }
        return cached.withLock { kept in
            if let kept { return kept }
            kept = answer
            return answer
        }
    }

    var path: String? {
        guard case .resolved(let path) = resolve() else { return nil }
        return path
    }

    static func directory(home: URL, override: String?, fallback: String) -> URL {
        guard let path = override.nonEmpty else { return home.appendingPathComponent(fallback) }
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: home).standardizedFileURL
    }
}
