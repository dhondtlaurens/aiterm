import Foundation
import Synchronization
import Testing
@testable import AiTermCore

@Suite struct SerialThreadTests {
    /// One job at a time, in the order they came: a turn-on, a turn-off and a check never overlap.
    @Test func jobsRunOneAtATimeInOrder() async {
        let worker = SerialThread(name: "test.serial")
        let log = Mutex<[Int]>([])
        async let first: Void = worker.run { Thread.sleep(forTimeInterval: 0.05); log.withLock { $0.append(1) } }
        try? await Task.sleep(for: .milliseconds(10))
        async let second: Void = worker.run { log.withLock { $0.append(2) } }
        _ = await (first, second)
        #expect(log.withLock { $0 } == [1, 2])
    }

    /// The work runs on the worker's own thread, never on a Dispatch worker the test pool shares.
    @Test func workRunsOnItsOwnNamedThread() async {
        let worker = SerialThread(name: "test.serial.named")
        let name = await worker.run { Thread.current.name }
        #expect(name == "test.serial.named")
        let oneOff = await ThreadWork.run { Thread.current.name ?? "" }
        #expect(oneOff == "aiterm.blocking")
    }

    /// A call that never answers, a `stat` on a dead mount say, is given up on; one that does is waited for.
    @Test func aCallThatDoesNotAnswerIsGivenUpOn() async {
        let held = DispatchSemaphore(value: 0)
        defer { held.signal() }
        #expect(await ThreadWork.run(within: 0.05) { held.wait(); return 1 } == nil)
        #expect(await ThreadWork.run(within: 60) { 2 } == 2)
    }
}
