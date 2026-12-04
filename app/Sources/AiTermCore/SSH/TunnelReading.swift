import Foundation

/// Where a connection stands: off, connecting, on, or failed with ssh's reason.
public enum TunnelState: Equatable, Sendable {
    case off, connecting, on
    case failed(String)

    /// Whether ssh is running for it.
    public var isRunning: Bool { self == .connecting || self == .on }
}

/// What a running ssh's stderr says about its tunnel. It is connecting until ssh logs its
/// authentication (`LogLevel=VERBOSE`'s `Authenticated to …`), then on. When ssh ends, an end the
/// person asked for is off, any other failed, with the last line ssh wrote that is not its own
/// bookkeeping.
public struct TunnelReading: Equatable, Sendable {
    public private(set) var state: TunnelState = .connecting
    private var reason: String?

    public init() {}

    public mutating func read(_ line: String) {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("Authenticated to ") { if state == .connecting { state = .on }; return }
        guard !line.isEmpty, !Self.bookkeeping.contains(where: { line.hasPrefix($0) }) else { return }
        reason = line
    }

    public func ended(requested: Bool) -> TunnelState {
        requested ? .off : .failed(reason ?? "ssh ended without saying why.")
    }

    /// Lines ssh writes along the way that say nothing about why it ended.
    static let bookkeeping = ["debug", "Warning: Permanently added", "Transferred: ", "Bytes per second: ", "Connection to port ",
                              "Authenticated using", "Killed by signal"]
}
