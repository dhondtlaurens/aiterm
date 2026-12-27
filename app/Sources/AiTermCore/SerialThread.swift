import Foundation
import Synchronization

/// A serial queue on a thread of its own, for blocking work that must run one job at a time — a
/// Wi-Fi join, `sudo pmset`. Not a `DispatchQueue`: a serial Dispatch queue still borrows the global
/// workers Swift concurrency's cooperative pool shares, and work that blocks for seconds (or a test
/// that holds a job in flight) parks them past other callers' deadlines (see `ProcessRunner`).
///
/// The thread lives as long as this object; it ends once the object goes and its queue is empty.
public final class SerialThread: Sendable {
    private let worker: Worker

    public init(name: String) {
        let worker = Worker()
        self.worker = worker
        let thread = Thread { worker.loop() }
        thread.name = name
        thread.stackSize = 512 * 1024
        thread.start()
    }

    deinit { worker.stop() }

    /// Runs `work` on the thread, after what is already queued, and hands back its answer.
    public func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            worker.add { continuation.resume(returning: work()) }
        }
    }

    /// Queues `work` on the thread, after what is already queued, and returns at once.
    public func enqueue(_ work: @escaping @Sendable () -> Void) {
        worker.add(work)
    }

    /// The queue and its condition, shared by the owner and the thread, so the thread does not keep
    /// the owner alive.
    private final class Worker: @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [@Sendable () -> Void] = []
        private var stopped = false

        func add(_ job: @escaping @Sendable () -> Void) {
            condition.lock()
            jobs.append(job)
            condition.signal()
            condition.unlock()
        }

        func stop() {
            condition.lock()
            stopped = true
            condition.signal()
            condition.unlock()
        }

        func loop() {
            while true {
                condition.lock()
                while jobs.isEmpty && !stopped { condition.wait() }
                if jobs.isEmpty { condition.unlock(); return }
                let job = jobs.removeFirst()
                condition.unlock()
                job()
            }
        }
    }
}

/// One blocking call on a fresh `Thread` of its own, awaited: an admin prompt that waits on the
/// person, a `networksetup` listing, a Keychain read. For the same reason as `SerialThread`.
public enum ThreadWork {
    public static func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: work()) }
            thread.name = "aiterm.blocking"
            thread.stackSize = 512 * 1024
            thread.start()
        }
    }

    /// `run`, waited for no longer than `limit`: nil then, while the call keeps its thread until it returns.
    public static func run<Value: Sendable>(within limit: TimeInterval, _ work: @escaping @Sendable () -> Value) async -> Value? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
            let first = FirstAnswer(continuation)
            Task { first.give(await run(work)) }
            Task { try? await Task.sleep(for: .seconds(limit)); first.give(nil) }
        }
    }
}

/// A continuation resumed by whichever answer comes first.
private final class FirstAnswer<Value: Sendable>: Sendable {
    private let waiting: Mutex<CheckedContinuation<Value?, Never>?>
    init(_ continuation: CheckedContinuation<Value?, Never>) { waiting = Mutex(continuation) }
    func give(_ value: Value?) {
        waiting.withLock { waiting in defer { waiting = nil }; return waiting }?.resume(returning: value)
    }
}
