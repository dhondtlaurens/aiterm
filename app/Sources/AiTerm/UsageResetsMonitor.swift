import Foundation
import AiTermCore

/// The usage-limit resets each reporting harness holds for the account, read for the footer (proposal 1A, 1 Dec 2026):
/// at launch, every 15 minutes, and when its card opens. An owner of the composition root, started at launch and stopped
/// at quit with the rest.
///
/// A read that fails keeps the last good one: an hour offline must not hide resets that are still there. It goes
/// only once its own expiries pass — the footer's projection drops each listed reset at its expiry — or once no read
/// has succeeded for `keep`. A read that succeeds replaces it, an empty one included.
@MainActor
@Observable
final class UsageResetsMonitor {
    /// What the footer's vendor rows take: each reporting vendor's resets, while there are any to say.
    private(set) var byVendor: [AgentKind: UsageResets] = [:]

    @ObservationIgnored private let readers: [AgentKind: any UsageResetsReader]
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let keep: TimeInterval
    @ObservationIgnored private let coalesce: TimeInterval
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private var polling: PollLoop?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var lastAttempt: Date?

    init(readers: [AgentKind: any UsageResetsReader], interval: Duration = .seconds(15 * 60), keep: TimeInterval = 2 * 60 * 60,
         coalesce: TimeInterval = 30, clock: @escaping @MainActor () -> Date = { Date() }) {
        self.readers = readers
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
        let readers = self.readers
        guard !readers.isEmpty else { return }
        let now = Int(clock().timeIntervalSince1970)
        let ordered = AgentKind.allCases.compactMap { vendor in readers[vendor].map { (vendor, $0) } }
        let results = await ThreadWork.run {
            ordered.map { vendor, reader in (vendor, reader.read(now: now)) }
        }
        var next = byVendor
        let nowInterval = clock().timeIntervalSince1970
        for (vendor, found) in results {
            if let found {
                next[vendor] = found
            } else if let existing = next[vendor], nowInterval - TimeInterval(existing.readAt) >= keep {
                next.removeValue(forKey: vendor)
            }
        }
        if next != byVendor { byVendor = next }
    }

    #if DEBUG
    /// The snapshot renderer's resets, which no read replaces: it never starts the monitor.
    func seedSnapshot(_ resets: UsageResets?, for vendor: AgentKind) { byVendor[vendor] = resets }
    #endif
}
