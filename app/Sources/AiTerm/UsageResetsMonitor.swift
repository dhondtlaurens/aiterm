import Foundation
import AiTermCore

/// The usage-limit resets Codex holds for the account, read for the footer (proposal 1A, 1 Dec 2026): at launch,
/// every 15 minutes, and when its card opens. An owner of the composition root, started at launch and stopped at
/// quit with the rest.
///
/// A read that fails keeps the last good one: an hour offline must not hide resets that are still there. It goes
/// only once its own expiries pass — the footer's projection drops each listed reset at its expiry — or once no read
/// has succeeded for `keep`. A read that succeeds replaces it, an empty one included.
@MainActor
@Observable
final class UsageResetsMonitor {
    /// Codex's resets as last read; nil before the first good read and once the last is too old.
    private(set) var codex: UsageResets?

    /// What the footer's vendor rows take: Codex's resets by vendor, while there are any to say.
    var byVendor: [AgentKind: UsageResets] { codex.map { [.codex: $0] } ?? [:] }

    @ObservationIgnored private let reader: any UsageResetsReader
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let keep: TimeInterval
    @ObservationIgnored private let coalesce: TimeInterval
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private var polling: PollLoop?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var lastAttempt: Date?

    init(reader: any UsageResetsReader, interval: Duration = .seconds(15 * 60), keep: TimeInterval = 2 * 60 * 60,
         coalesce: TimeInterval = 30, clock: @escaping @MainActor () -> Date = { Date() }) {
        self.reader = reader
        self.interval = interval
        self.keep = keep
        self.coalesce = coalesce
        self.clock = clock
    }

    /// Reads until `stop()`. Once started, a second call does nothing.
    func start() {
        guard polling == nil else { return }
        // Weak: the loop must not keep the monitor alive, and it ends when the monitor goes.
        polling = PollLoop(interval: interval) { [weak self] in
            guard let self else { return nil }
            await self.read()
            return self.interval
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    /// A read now, unless one is under way or began within `coalesce`: what opening the card asks for, so the list
    /// it shows is fresh without a click storm starting a server each time. Says whether it started one.
    @discardableResult
    func refresh() -> Bool {
        if reading { return false }
        if let lastAttempt, clock().timeIntervalSince(lastAttempt) < coalesce { return false }
        claim()
        Task { await self.perform() }
        return true
    }

    /// One read, off the main actor; a second while one runs does nothing.
    func read() async {
        guard !reading else { return }
        claim()
        await perform()
    }

    /// Marks a read as under way, at once, so a second asked for before it starts finds it.
    private func claim() {
        reading = true
        lastAttempt = clock()
    }

    private func perform() async {
        defer { reading = false }
        let reader = self.reader, now = Int(clock().timeIntervalSince1970)
        let found = await ThreadWork.run { reader.read(now: now) }
        if let found {
            if found != codex { codex = found }
        } else if let codex, clock().timeIntervalSince1970 - TimeInterval(codex.readAt) >= keep {
            self.codex = nil
        }
    }

    #if DEBUG
    /// The snapshot renderer's resets, which no read replaces: it never starts the monitor.
    func seedSnapshot(_ resets: UsageResets?) { codex = resets }
    #endif
}
