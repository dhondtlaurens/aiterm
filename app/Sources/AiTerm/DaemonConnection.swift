import Foundation
import AiTermCore

/// Owns exactly one socket/retry/event lifetime. Helper process supervision stays
/// separate: a running process is not evidence of a healthy app connection.
@MainActor
final class DaemonConnection {
    private let socketPath: String
    private let authority: DaemonAuthority
    private let isCurrent: @Sendable () -> Bool
    private let claudeConfigDirectory: String?
    private let onClient: @MainActor (DaemonClient?) -> Void
    private let onStatus: @MainActor (ItermConnection) -> Void
    private let onEvent: @MainActor (DaemonEvent) -> Void
    /// Answers the helper's requests for an iTerm2 API cookie (`ItermCookie`); injected by tests.
    private let requestCookie: () async -> ItermCookieAnswer
    /// The pause before retry number `attempt`; a test passes a short one.
    private let backoff: @Sendable (_ attempt: Int) -> TimeInterval
    /// How long a connection must hold after its snapshot for its end to start the backoff over.
    private let steadyAfter: Duration
    /// The pause before iTerm2 is read again after a snapshot whose tabs were not read: the helper's own poll.
    private let rereadAfter: Duration
    private var rereading = false
    private var lifetime: Task<Void, Never>?
    private var client: DaemonClient?
    var helperPID: Int32 { authority.pid }

    init(socketPath: String, authority: DaemonAuthority, isCurrent: @escaping @Sendable () -> Bool = { true },
         claudeConfigDirectory: String? = nil, onClient: @escaping @MainActor (DaemonClient?) -> Void,
         onStatus: @escaping @MainActor (ItermConnection) -> Void, onEvent: @escaping @MainActor (DaemonEvent) -> Void,
         backoff: @escaping @Sendable (_ attempt: Int) -> TimeInterval = { Backoff.delay(attempt: $0) },
         steadyAfter: Duration = .seconds(5), rereadAfter: Duration = .seconds(2),
         requestCookie: @escaping () async -> ItermCookieAnswer = ItermCookie.request) {
        self.socketPath = socketPath
        self.authority = authority
        self.isCurrent = isCurrent
        self.claudeConfigDirectory = claudeConfigDirectory
        self.onClient = onClient
        self.onStatus = onStatus
        self.onEvent = onEvent
        self.requestCookie = requestCookie
        self.backoff = backoff
        self.steadyAfter = steadyAfter
        self.rereadAfter = rereadAfter
    }

    /// The retry loop holds this connection for as long as it runs, so releasing the connection
    /// does not end it: `stop()` does.
    func start() {
        guard lifetime == nil else { return }
        lifetime = Task { await self.run() }
    }

    /// Ends the retry loop and the client it has. Every owner calls it; nothing else will.
    func stop() {
        lifetime?.cancel()
        lifetime = nil
        client?.disconnect()
        client = nil
        onClient(nil)
    }

    /// Reads iTerm2 afresh through the event stream; a failed refresh ends this client so it reconnects.
    func refresh() async {
        guard let client else { return }
        do { _ = try await client.snapshot(claudeConfigDirectory: claudeConfigDirectory) }
        catch { client.disconnect() }
    }

    /// Asks for the snapshot again after a while: iTerm2 is connected and its first read failed, and only a snapshot says
    /// when the tabs have been read.
    private func reread(on connection: DaemonClient) {
        guard !rereading else { return }
        rereading = true
        Task {
            try? await Task.sleep(for: rereadAfter)
            rereading = false
            if client === connection { await refresh() }
        }
    }

    private func run() async {
        var attempt = 0
        let onStatus = self.onStatus
        while !Task.isCancelled {
            let connection = DaemonClient(socketPath: socketPath)
            client = connection
            var attached: ContinuousClock.Instant?
            do {
                let authority = self.authority
                let isCurrent = self.isCurrent
                try await BackgroundWork.run {
                    guard isCurrent() else { throw DaemonError(code: .unauthorized, message: "Helper launch ended") }
                    try connection.connect(expectedPeerPID: authority.pid)
                    guard isCurrent() else {
                        connection.disconnect()
                        throw DaemonError(code: .unauthorized, message: "Helper launch changed while connecting")
                    }
                }
                let _: DaemonClient.Empty = try await connection.request(.connectionAuthenticate,
                    params: ["credential": authority.credential], as: DaemonClient.Empty.self)
                let snapshot = try await connection.snapshot(claudeConfigDirectory: claudeConfigDirectory)
                try Task.checkCancellation()
                guard isCurrent() else { throw DaemonError(code: .unauthorized, message: "Helper launch ended before attachment") }
                onClient(connection)
                onStatus(ItermConnection.forSnapshot(snapshot))
                attached = .now
                // A request can reach this client twice, in a snapshot and as its event; each asks
                // iTerm2 for a single-use cookie, so answer it once.
                var answered = Set<Int>()
                func answer(_ requestId: Int?) {
                    guard let requestId, answered.insert(requestId).inserted else { return }
                    let requestCookie = self.requestCookie
                    Task {
                        let answer = await requestCookie()
                        guard self.client === connection else { return }
                        switch answer {
                        case .notRunning: onStatus(.itermNotRunning)
                        case .granted: onStatus(.waitingForIterm)
                        case .refused: break
                        }
                        _ = try? await connection.provideCookie(requestId: requestId, answer)
                    }
                }
                answer(snapshot.itermCookieRequest)
                var bootstrapped = false
                for await event in connection.events {
                    guard !Task.isCancelled else { break }
                    if case .snapshot(let current) = event {
                        bootstrapped = true
                        onStatus(ItermConnection.forSnapshot(current))
                        answer(current.itermCookieRequest)
                        if current.connected, current.tabsRead == false { reread(on: connection) }
                    }
                    // Earlier buffered events must not overwrite the bootstrap snapshot.
                    guard bootstrapped else { continue }
                    if case .itermCookieRequested(let requestId) = event { answer(requestId); continue }
                    if case .itermDisconnected = event { onStatus(.waitingForIterm) }
                    if case .itermAuthFailed(let reason) = event { onStatus(.refused(reason)) }
                    if case .itermConnected = event {
                        // The iTerm2 that just connected, read afresh. Its reply comes back through
                        // this stream as `.snapshot`, so the events behind this one do not wait for
                        // it. One that fails drops the client, and this loop reconnects.
                        Task { await refresh() }
                    }
                    onEvent(event)
                }
                // A helper that sent what this app cannot read sends it again on the next connection:
                // one this app cannot speak to, as with a snapshot it cannot read, not one gone away.
                if !Task.isCancelled { onStatus(connection.ending == .unreadable ? .helperMismatch : .helperUnreachable) }
            } catch {
                if !Task.isCancelled {
                    // A helper we cannot fully understand — a stale protocol version, or a snapshot
                    // with a shape this app's `Decodable`s reject — is not the same as one that is
                    // merely unreachable; retrying at it forever would never fix either.
                    if let error = error as? DaemonError, error.isMismatch {
                        onStatus(.helperMismatch)
                    } else if error is DecodingError {
                        onStatus(.helperMismatch)
                    } else { onStatus(.helperUnreachable) }
                }
            }
            connection.disconnect()
            if client === connection { client = nil; onClient(nil) }
            guard !Task.isCancelled else { break }
            // A connection that held is a helper that works, and its end starts the backoff over.
            // One that ended moments after its snapshot will end so again: each retry waits longer,
            // rather than reconnecting to it once a second.
            if let attached, ContinuousClock.now - attached >= steadyAfter { attempt = 0 }
            do { try await Task.sleep(for: .seconds(backoff(attempt))) }
            catch { break }
            attempt += 1
        }
    }
}
