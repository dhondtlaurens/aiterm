import Foundation
import AppKit
import SwiftUI
import AiTermUI
import Synchronization
import Testing
@testable import AiTermCore
@testable import AiTerm
@testable import AiTermTestSupport

@MainActor
@Suite(.serialized) struct BackpackControllerTests {
    @Test func crashRecoveryLetsTheMainActorRunWhileRestoringSleep() async {
        let fake = FakeBackpack()
        fake.settings.engaged = true
        let yielded = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        fake.lid.onSet = { _ in
            Task { @MainActor in release.signal() }
            // Match eventually's wall-clock ceiling: the full suite can queue main-actor work for tens of seconds.
            yielded.withLock { $0 = release.wait(timeout: .now() + TestDeadline.seconds * Double(wallClockFactor)) == .success }
        }
        let backpack = controller(fake)
        await backpack.launch()
        #expect(yielded.withLock { $0 })
        #expect(!fake.settings.engaged)
    }

    private func controller(_ fake: FakeBackpack, toasts: Recorder = Recorder(),
                            working: @escaping @MainActor () -> Bool = { true },
                            now: @escaping @Sendable () -> Date = Date.init,
                            openLocationSettings: @escaping @MainActor () -> Void = {}) -> BackpackController {
        BackpackController(ports: fake.ports, settings: fake.settings, tickInterval: .seconds(3600),
                           retryDelays: [.milliseconds(10)], now: now, agentsWorking: working,
                           openLocationSettings: openLocationSettings, toast: { toasts.lines.append($0) })
    }

    final class Recorder { var lines: [String] = [] }

    @Test func aFailedCrashRestoreRetriesWithoutAConnect() async throws {
        let fake = FakeBackpack(), toasts = Recorder()
        fake.settings.engaged = true
        fake.lid.onSet = { [lid = fake.lid] _ in lid.succeeds = !lid.calls.isEmpty }
        defer { fake.lid.onSet = { _ in } }
        let backpack = BackpackController(ports: fake.ports, settings: fake.settings, tickInterval: .milliseconds(10),
                                           toast: { toasts.lines.append($0) })
        defer { backpack.shutdown() }
        await backpack.launch()
        try #require(toasts.lines == [BackpackController.restoreFailed])
        await eventually(describing: "retry after launch") { !fake.settings.engaged }
        #expect(fake.lid.calls == [false, false])
    }

    @Test func failedReconnectCannotForgetAnOutstandingSleepRestore() async {
        let fake = FakeBackpack(), backpack = controller(fake)
        await backpack.connect(network: "Phone", password: nil)
        fake.lid.succeeds = false
        await backpack.turnOff()
        await backpack.connect(network: "Phone", password: nil)
        #expect(!backpack.isOn && fake.settings.engaged)
        await backpack.removeSetup()
        #expect(fake.installer.removes == 0)
        fake.lid.succeeds = true
        await backpack.tick()
        #expect(!fake.settings.engaged && fake.lid.calls.last == false)
        backpack.shutdown()
    }

    @Test(arguments: [false, true])
    func automaticEndChecksTheLidAgainWhenRestoreFinallySucceeds(stillClosed: Bool) async {
        let fake = FakeBackpack(), backpack = controller(fake)
        await backpack.connect(network: "Phone", password: nil)
        fake.lidSensor.closed = true
        fake.power.value = PowerReading(level: BackpackSettings.cutoff, onBattery: true)
        fake.lid.succeeds = false
        await backpack.tick()
        await backpack.tick()
        #expect(fake.lid.sleeps == 0 && fake.settings.engaged)
        fake.lidSensor.closed = stillClosed
        fake.lid.succeeds = true
        await backpack.tick()
        await backpack.tick()
        #expect(!fake.settings.engaged)
        #expect(fake.lid.sleeps == (stillClosed ? 1 : 0))
        backpack.shutdown()
    }

    @Test func aConnectEndsSafeAndOnWithoutAToast() async {
        let fake = FakeBackpack(), toasts = Recorder()
        let backpack = controller(fake, toasts: toasts)
        await backpack.connect(network: "Phone", password: nil)
        #expect(backpack.phase == .safe)
        #expect(backpack.isOn)
        #expect(backpack.state.until == .turnedOff)
        #expect(toasts.lines.isEmpty, "the sheet says it; a toast would say it twice")
    }

    @Test func aConnectSavesTheHotspotAndATypedPassword() async {
        let fake = FakeBackpack()
        fake.settings.network = "Home"
        let backpack = controller(fake)
        await backpack.connect(network: "Phone", password: "hunter2")
        #expect(fake.settings.network == "Phone")
        #expect(fake.settings.password == "hunter2")
        #expect(fake.wifi.passwords == ["hunter2"])
    }

    @Test func anEmptyPasswordKeepsTheSavedOne() async {
        let fake = FakeBackpack()
        fake.settings.password = "saved"
        let backpack = controller(fake)
        await backpack.connect(network: "Phone", password: nil)
        #expect(fake.wifi.passwords == ["saved"])
    }

    /// The phase walks joining → keepingAwake → safe; keepingAwake is set from `onJoined`.
    @Test func thePhaseIsKeepingAwakeOnceJoined() async {
        let fake = FakeBackpack()
        let release = DispatchSemaphore(value: 0)
        fake.lid.onSet = { if $0 { release.wait() } }
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { backpack.phase == .keepingAwake }
        #expect(backpack.transition == .turningOn)
        release.signal()
        await run.value
        #expect(backpack.phase == .safe)
    }

    @Test func aHotspotOutOfSightIsRetriedUntilItShows() async {
        let fake = FakeBackpack()
        fake.wifi.inRange = ["Home"]
        fake.wifi.joinSucceeds = false
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { fake.wifi.joins.count >= 2 }
        #expect(backpack.phase == .notInRange || backpack.phase == .joining)
        fake.wifi.joinSucceeds = true
        await run.value
        #expect(backpack.phase == .safe)
    }

    @Test func aWrongPasswordIsFinal() async {
        let fake = FakeBackpack()
        fake.wifi.joinSucceeds = false   // in range: a password problem
        let backpack = controller(fake)
        await backpack.connect(network: "Phone", password: nil)
        #expect(backpack.phase == .failed(.joinFailed(network: "Phone")))
        #expect(!backpack.busy && !backpack.isOn)
    }

    /// The failed joins dropped "Home": the undo joins it again.
    @Test func cancelStopsTheRetriesAndPutsTheWiFiBack() async {
        let fake = FakeBackpack()
        fake.wifi.inRange = ["Home"]
        fake.wifi.failingJoins = ["Phone"]
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { !fake.wifi.joins.isEmpty }
        await backpack.cancelConnect()
        await run.value
        #expect(!backpack.isOn && !backpack.busy)
        #expect(fake.lid.calls.isEmpty, "sleep was never touched")
        #expect(backpack.phase == nil)
        #expect(fake.wifi.current == "Home")
        #expect(fake.wifi.joins.last == "Home")
        #expect(backpack.currentNetwork == "Home")
    }

    /// Started on "Home", the join failed for good and dropped it: Cancel brings the Mac back
    /// onto a preferred network, not leaves it on none.
    @Test func cancelAfterAFailedJoinPutsTheMacBackOnAPreferredNetwork() async {
        let fake = FakeBackpack()
        fake.wifi.failingJoins = ["Phone"]   // in range: joinFailed
        let backpack = controller(fake)
        await backpack.connect(network: "Phone", password: nil)
        #expect(backpack.phase == .failed(.joinFailed(network: "Phone")))
        #expect(fake.wifi.current == nil)
        await backpack.cancelConnect()
        #expect(fake.wifi.current == "Home")
        #expect(backpack.currentNetwork == "Home")
        #expect(backpack.phase == nil && !backpack.busy)
        #expect(fake.lid.calls.isEmpty, "sleep was never touched")
    }

    @Test func cancelAfterAJoinLeavesTheHotspot() async {
        let fake = FakeBackpack()
        fake.wifi.known = ["Home", "Phone"]
        let release = DispatchSemaphore(value: 0)
        fake.lid.onSet = { if $0 { release.wait() } }
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { backpack.phase == .keepingAwake }
        let cancel = Task { await backpack.cancelConnect() }
        release.signal()
        await run.value
        await cancel.value
        #expect(!backpack.isOn)
        #expect(fake.wifi.current == "Home")
        #expect(fake.lid.calls == [true, false])
    }

    /// Already on the hotspot when the connect began: Cancel puts sleep back and leaves the Wi-Fi.
    @Test func cancelLeavesAMacThatWasAlreadyOnTheHotspotThere() async {
        let fake = FakeBackpack()
        fake.wifi.current = "Phone"
        let release = DispatchSemaphore(value: 0)
        fake.lid.onSet = { @Sendable in if $0 { release.wait() } }
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { backpack.phase == .keepingAwake }
        let cancel = Task { await backpack.cancelConnect() }
        release.signal()
        await run.value
        await cancel.value
        #expect(!backpack.isOn)
        #expect(fake.wifi.joins.isEmpty)
        #expect(fake.wifi.current == "Phone")
        #expect(fake.lid.calls == [true, false])
    }

    /// Cancel after `disablesleep 1` ran, and `disablesleep 0` then fails: said, and retried by the
    /// checks, as a turn-off by hand is — never left disabled until the next launch.
    @Test func aFailedRestoreOnCancelSaysSoAndKeepsTrying() async {
        let fake = FakeBackpack(), toasts = Recorder()
        let release = DispatchSemaphore(value: 0)
        let lid = fake.lid
        // `disablesleep 1` succeeds once released; the `disablesleep 0` after it fails.
        lid.onSet = { @Sendable disabled in if disabled { release.wait() } else { lid.succeeds = false } }
        // Checks every 10 ms: the retry has to come from them, not from the test.
        let backpack = BackpackController(ports: fake.ports, settings: fake.settings, tickInterval: .milliseconds(10),
                                          retryDelays: [.milliseconds(10)], agentsWorking: { true },
                                          toast: { toasts.lines.append($0) })
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { backpack.phase == .keepingAwake }
        let cancel = Task { await backpack.cancelConnect() }
        release.signal()
        await run.value
        await cancel.value
        #expect(!backpack.isOn)
        #expect(toasts.lines == [BackpackController.restoreFailed])
        #expect(fake.settings.engaged)
        lid.onSet = { _ in }
        lid.succeeds = true
        await eventually(describing: "sleep restored") { !fake.settings.engaged }
        #expect(!fake.settings.engaged, "the checks put sleep back")
        backpack.shutdown()
    }

    /// No other known network in range: the Mac stays on the hotspot, and the tooltip says so.
    @Test func anUndoWithNowhereToGoReportsTheHotspot() async {
        let fake = FakeBackpack()
        fake.wifi.inRange = ["Phone"]
        let release = DispatchSemaphore(value: 0)
        fake.lid.onSet = { @Sendable in if $0 { release.wait() } }
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { backpack.phase == .keepingAwake }
        let cancel = Task { await backpack.cancelConnect() }
        release.signal()
        await run.value
        await cancel.value
        #expect(fake.wifi.current == "Phone")
        #expect(backpack.currentNetwork == "Phone")
    }

    /// Cancel while a join is under way: once it answers, undo at once, not after a retry's wait.
    @Test func cancelDuringAJoinSkipsTheRetryWait() async {
        let fake = FakeBackpack()
        fake.wifi.inRange = ["Home"]
        fake.wifi.failingJoins = ["Phone"]
        let release = DispatchSemaphore(value: 0), entered = Mutex(false)
        // Holds the connect's join only: the undo's join of "Home" runs straight through.
        fake.wifi.onJoin = { @Sendable in if entered.withLock({ let first = !$0; $0 = true; return first }) { release.wait() } }
        let backpack = BackpackController(ports: fake.ports, settings: fake.settings, tickInterval: .seconds(3600),
                                          retryDelays: [.seconds(3600)], toast: { _ in })
        var finished = false
        let run = Task {
            await backpack.connect(network: "Phone", password: nil)
            finished = true
        }
        await eventually { entered.withLock { $0 } }
        await backpack.cancelConnect()
        release.signal()
        // A mistaken retry would wait an hour; ordinary actor contention gets the helper's budget.
        let completed = await eventually(describing: "cancelled join to finish without entering the retry wait", timeout: 5) { finished }
        if !completed { await backpack.cancelConnect() } // Release a mistaken retry so a failure cannot hang the suite.
        await run.value
        #expect(backpack.phase == nil && !backpack.busy)
        #expect(fake.wifi.joins == ["Phone", "Home"], "no retry of the hotspot; the undo puts the dropped network back")
    }

    /// Cancel while a join is under way that then fails for good: Cancel wins, not the refusal.
    @Test func cancelDuringAJoinThatFailsClearsThePhase() async {
        let fake = FakeBackpack()
        fake.wifi.joinSucceeds = false   // in range: joinFailed
        let release = DispatchSemaphore(value: 0), entered = Mutex(false)
        // Holds the connect's join only: the undo's join of "Home" runs straight through.
        fake.wifi.onJoin = { @Sendable in if entered.withLock({ let first = !$0; $0 = true; return first }) { release.wait() } }
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { entered.withLock { $0 } }
        await backpack.cancelConnect()
        release.signal()
        await run.value
        #expect(backpack.phase == nil, "the sheet was cancelled: no failure to show")
        #expect(!backpack.busy && !backpack.isOn)
    }

    /// Quit while it waits to retry stops the loop; sleep stays enabled.
    @Test func quitStopsARetryingConnect() async {
        let fake = FakeBackpack()
        fake.wifi.inRange = ["Home"]
        fake.wifi.joinSucceeds = false
        let backpack = controller(fake)
        let run = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { !fake.wifi.joins.isEmpty }
        backpack.shutdown()
        await run.value
        let joins = fake.wifi.joins.count
        try? await Task.sleep(for: .milliseconds(50))
        #expect(fake.wifi.joins.count == joins, "no retry after quit")
        #expect(fake.lid.calls.allSatisfy { !$0 })
    }

    @Test func turningOffRejoinsTheBestNetworkAndClearsThePhase() async {
        let fake = FakeBackpack()
        fake.wifi.known = ["Phone", "Home"]
        let backpack = controller(fake)
        await backpack.connect(network: "Phone", password: nil)
        await backpack.turnOff()
        #expect(!backpack.isOn)
        #expect(fake.wifi.current == "Home")
        #expect(backpack.phase == nil)
        #expect(backpack.currentNetwork == "Home")
    }

    /// With the lid open only the battery cutoff ends it: an open lid holds the idle grace.
    @Test func endingItselfRejoinsTheNetworkTheMacWasOn() async {
        let fake = FakeBackpack()
        let backpack = controller(fake, working: { false })
        await backpack.connect(network: "Phone", password: nil)
        fake.power.value = PowerReading(level: BackpackSettings.cutoff, onBattery: true)
        await backpack.tick()
        #expect(!backpack.isOn)
        #expect(backpack.phase == nil, "off: the sheet must not read safe")
        #expect(backpack.currentNetwork == "Home", "back on the network the Mac was on")
        #expect(backpack.transition == nil)
        #expect(fake.lid.sleeps == 0, "the lid was open: the Mac decides when to sleep")
    }

    /// macOS sleeps on the lid's close, not on its state: sleep coming back with the lid already
    /// shut — the Mac in a bag — would leave it awake. So the ending asks for sleep itself, and the
    /// Wi-Fi rejoins on wake rather than now.
    @Test(arguments: [false, true])
    func endingItselfWithTheLidClosedPutsTheMacToSleep(onBatteryCutoff: Bool) async {
        let fake = FakeBackpack()
        fake.wifi.known = ["Home", "Phone"]
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = Mutex(start)
        // The cutoff ends it with an agent still working; the idle grace needs none working.
        let backpack = controller(fake, working: { onBatteryCutoff }, now: { clock.withLock { $0 } })
        await backpack.connect(network: "Phone", password: nil, until: .agentsStop)
        fake.lidSensor.closed = true
        if onBatteryCutoff {
            fake.power.value = PowerReading(level: BackpackSettings.cutoff, onBattery: true)
        } else {
            clock.withLock { $0 = start.addingTimeInterval(BackpackMode.idleGrace) }
        }
        await backpack.tick()
        #expect(!backpack.isOn)
        #expect(fake.lid.calls == [true, false])
        #expect(fake.lid.sleeps == 1)
        #expect(fake.wifi.joins == ["Phone"], "no rejoin before sleeping: it happens on wake")
        #expect(backpack.transition == nil)
    }

    /// Sleep did not come back: asking for sleep would be pointless, and the restore retries.
    @Test func aFailedRestoreAtTheEndingNeverAsksForSleep() async {
        let fake = FakeBackpack(), toasts = Recorder()
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = Mutex(start)
        let backpack = controller(fake, toasts: toasts, working: { false }, now: { clock.withLock { $0 } })
        await backpack.connect(network: "Phone", password: nil, until: .agentsStop)
        fake.lidSensor.closed = true
        fake.lid.succeeds = false
        clock.withLock { $0 = start.addingTimeInterval(BackpackMode.idleGrace) }
        await backpack.tick()
        #expect(fake.lid.sleeps == 0)
        #expect(toasts.lines.last == BackpackController.restoreFailed)
    }

    /// A lid already closed (clamshell with a display) never yields; only a close does.
    /// Laurens's Mac often runs lid-closed on an external display: the sheet opening must not end it.
    @Test func aLidAlreadyClosedNeverYields() async {
        let fake = FakeBackpack()
        fake.lidSensor.closed = true
        let backpack = controller(fake)
        let yields = Mutex(0)
        let stream = backpack.lidCloses(every: .milliseconds(5))
        let watch = Task { for await _ in stream { yields.withLock { $0 += 1 } } }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(yields.withLock { $0 } == 0, "closed from the start is not a close")
        fake.lidSensor.closed = false
        try? await Task.sleep(for: .milliseconds(40))
        #expect(yields.withLock { $0 } == 0, "an opening is not a close")
        fake.lidSensor.closed = true
        await eventually(describing: "the lid close") { yields.withLock { $0 } > 0 }
        // Long enough for a second, wrong yield to show while the lid stays closed.
        try? await Task.sleep(for: .milliseconds(40))
        #expect(yields.withLock { $0 } == 1, "open → closed yields, once")
        watch.cancel()
        await watch.value
    }

    @Test func noLidNeverYields() async {
        let fake = FakeBackpack()
        fake.lidSensor.closed = nil
        let backpack = controller(fake)
        let watch = Task { () -> Bool in for await _ in backpack.lidCloses(every: .milliseconds(5)) { return true }; return false }
        try? await Task.sleep(for: .milliseconds(40))
        watch.cancel()
        #expect(await watch.value == false)
    }

    /// Quit during a turn-on: shutdown waits for it, then puts sleep back, so the Mac never stays
    /// sleepless after AiTerm is gone.
    @Test func shutdownWaitsForAnInFlightTurnOnAndEndsOff() async {
        let fake = FakeBackpack()
        let release = DispatchSemaphore(value: 0)
        let entered = Mutex(false)
        fake.lid.onSet = { @Sendable in if $0 { entered.withLock { $0 = true }; release.wait() } }
        let toasts = Recorder()
        let backpack = controller(fake, toasts: toasts)
        let first = Task { await backpack.connect(network: "Phone", password: nil) }
        // Until the turn-on's work is on the queue: `busy` is set a moment before it gets there.
        await eventually { entered.withLock { $0 } }
        let releaser = Thread { Thread.sleep(forTimeInterval: 0.2); release.signal() }
        releaser.start()
        backpack.shutdown()
        #expect(fake.lid.calls == [true, false])
        #expect(!fake.settings.engaged)
        await first.value
        #expect(!backpack.isOn)
        #expect(toasts.lines.isEmpty, "no toast for a mode the quit already turned off")
    }

    /// The gap the test above cannot hold open: quit lands after ⌘B set `busy` but before its work
    /// reached the queue. That turn-on must find the mode closed.
    @Test func aTurnOnThatReachesTheQueueAfterShutdownDoesNothing() async {
        let fake = FakeBackpack()
        let backpack = controller(fake)
        backpack.shutdown()
        await backpack.connect(network: "Phone", password: nil)
        #expect(!fake.lid.calls.contains(true))
        #expect(!backpack.isOn)
    }

    @Test func theTickAtTheCutoffTurnsItOff() async {
        let fake = FakeBackpack(), toasts = Recorder()
        fake.power.value = PowerReading(level: 40, onBattery: true)
        let backpack = controller(fake, toasts: toasts)
        await backpack.connect(network: "Phone", password: nil)
        fake.power.value = PowerReading(level: 9, onBattery: true)
        await backpack.tick()
        #expect(!backpack.isOn)
        #expect(toasts.lines.isEmpty, "no turn-on toast, and the ending is not toasted")
    }

    @Test func setUpRunsTheMissingStepsAndRefreshes() async {
        let fake = FakeBackpack()
        fake.lid.allowed = false
        fake.location.authorized = false
        let backpack = controller(fake)
        await backpack.refreshSetup()
        #expect(backpack.setup.missingSteps == [.sleepRule, .location])
        await backpack.setUp()
        #expect(fake.installer.installs == 1 && fake.location.requests == 1)
        #expect(backpack.setup.missingSteps.isEmpty)
    }

    /// The Battery card reads the level even while the mode is off.
    @Test func refreshingReadsTheBatteryToo() async {
        let fake = FakeBackpack()
        fake.power.value = PowerReading(level: 64, onBattery: true)
        let backpack = controller(fake)
        await backpack.refreshSetup()
        #expect(backpack.power == PowerReading(level: 64, onBattery: true))
    }

    @Test func removeSetupTurnsTheModeOffFirst() async {
        let fake = FakeBackpack()
        let backpack = controller(fake)
        await backpack.connect(network: "Phone", password: nil)
        await backpack.removeSetup()
        #expect(!backpack.isOn)
        #expect(fake.lid.calls == [true, false])
        #expect(fake.installer.removes == 1)
        #expect(backpack.setup.missingSteps == [.sleepRule])
    }

    /// Location already refused: macOS will not ask again, so Allow… opens its pane in System
    /// Settings instead, and the controller is free again at once.
    @Test func allowOpensLocationSettingsWhenTheRequestCannotAsk() async {
        let fake = FakeBackpack()
        fake.location.authorized = false
        fake.location.grantsOnRequest = false
        let opened = Recorder()
        let backpack = controller(fake, openLocationSettings: { opened.lines.append("opened") })
        await backpack.setUp()
        #expect(opened.lines == ["opened"])
        #expect(!backpack.busy)
    }

    @Test func aFailedTurnOffSaysSoAndKeepsTrying() async {
        let fake = FakeBackpack(), toasts = Recorder()
        let backpack = controller(fake, toasts: toasts)
        await backpack.connect(network: "Phone", password: nil)
        fake.lid.succeeds = false
        await backpack.turnOff()
        #expect(!backpack.isOn)
        #expect(toasts.lines.last == "Couldn’t turn lid sleep back on: AiTerm keeps trying")
        #expect(fake.settings.engaged)
        fake.lid.succeeds = true
        await backpack.tick()
        #expect(!fake.settings.engaged)
    }

    /// Removing the rule while sleep is still disabled would leave nothing able to put it back.
    @Test func removeSetupRefusesWhileSleepIsStillDisabled() async {
        let fake = FakeBackpack(), toasts = Recorder()
        let backpack = controller(fake, toasts: toasts)
        await backpack.connect(network: "Phone", password: nil)
        fake.lid.succeeds = false
        await backpack.removeSetup()
        #expect(fake.installer.removes == 0)
        #expect(toasts.lines.last == "Couldn’t turn lid sleep back on: AiTerm keeps trying")
    }

    /// Quit does not sit behind a join that takes a minute: it closes the mode and turns off now.
    @Test func quitDoesNotWaitBehindASlowJoin() async {
        let fake = FakeBackpack()
        let release = DispatchSemaphore(value: 0), entered = Mutex(false)
        fake.wifi.onJoin = { @Sendable in entered.withLock { $0 = true }; release.wait() }
        let backpack = controller(fake)
        let first = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually { entered.withLock { $0 } }
        let started = Date()
        backpack.shutdown()
        #expect(Date().timeIntervalSince(started) < 1)
        release.signal()
        await first.value
        #expect(!fake.lid.calls.contains(true))
        #expect(!backpack.isOn)
    }

    @Test func aSuccessfulTurnOnMarksSetupComplete() async {
        let fake = FakeBackpack()
        let backpack = controller(fake)
        #expect(!backpack.setup.isComplete)
        await backpack.connect(network: "Phone", password: nil)
        #expect(backpack.setup.isComplete)
    }

    /// At launch a marker a crash left puts sleep back (`launch` is the only caller of
    /// `recoverAtLaunch`), and the header's menu must know setup is done, not wait for Settings to open.
    @Test func launchPutsSleepBackAndReadsSetup() async {
        let fake = FakeBackpack()
        fake.settings.engaged = true
        let backpack = controller(fake)
        await backpack.launch()
        #expect(fake.lid.calls == [false])
        #expect(backpack.setup.isComplete)
    }

    @Test func theInertControllerTouchesNothing() async {
        let backpack = BackpackController.inert()
        await backpack.connect(network: "Phone", password: nil)
        #expect(!backpack.isOn)
        #expect(await backpack.networksInRange().isEmpty)
        #expect(await backpack.savedPassword() == nil)
    }

    /// One scan, as names: the sheet lists them, nameless ones dropped.
    @Test func networksInRangeAreOneScansNames() async {
        let fake = FakeBackpack()
        fake.wifi.inRange = ["Home", "", "Phone"]
        let backpack = controller(fake)
        #expect(Set(await backpack.networksInRange()) == ["Home", "Phone"])
    }

    @Test func theSavedPasswordIsReadForTheSheet() async {
        let fake = FakeBackpack()
        fake.settings.password = "saved"
        #expect(await controller(fake).savedPassword() == "saved")
    }
}

@MainActor @Suite(.blocking) struct BackpackAppControllerTests {
    /// The sheet's popup follows workspace changes while it is open. Connect carries the selected option.
    @Test func backpackChoicesFollowEnabledSignals() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeBackpack()
        let controller = AppController(store: StateStore(url: dir.appendingPathComponent("state.json")),
                                       preferences: .scratch(), backpackPorts: fake.ports)
        defer { controller.shutdown() }
        try controller.workspace.load()
        controller.backpack.network = "Phone"
        controller.toggleBackpack()
        guard case .backpack(let model)? = controller.sheet else { Issue.record("no sheet"); return }
        await model.load()
        #expect(model.until == .turnedOff)
        model.until = .agentsStop
        let host = testHost(BackpackSheet(model: model), size: CGSize(width: Sheet.width, height: Sheet.height))
        testWindow(hosting: host, orderFront: false).close()
        settle(host)
        let button = try #require(host.descendants(NSPopUpButton.self).last)
        let agentsDone = try #require(button.itemArray.first { $0.title == "When agents are done" })
        #expect(agentsDone.isEnabled)

        var world = SignalWorld(); let signal = world.signal()
        controller.workspace.mutate { $0.signals = world.state.signals }
        settle(host)
        #expect(!agentsDone.isEnabled)
        #expect(model.until == .turnedOff, "a signal switching on under the sheet falls back to Never")
        #expect(button.titleOfSelectedItem == "Never")
        model.until = .agentsStop
        #expect(model.canConnect)
        model.connect()
        await eventually { model.isSafe && !model.isConnecting }
        #expect(model.backpack.state.until == .turnedOff)
        await model.backpack.turnOff()

        controller.workspace.mutate { state in
            if let index = state.signals.firstIndex(where: { $0.id == signal }) { state.signals[index].enabled = false }
        }
        settle(host)
        let refreshedButton = try #require(host.descendants(NSPopUpButton.self).last)
        #expect(refreshedButton.itemArray.first { $0.title == "When agents are done" }?.isEnabled == true)
        model.until = .agentsStop
        #expect(model.canConnect)
        model.connect()
        await eventually { model.isSafe && !model.isConnecting }
        #expect(model.backpack.state.until == .agentsStop)
    }

    /// Signals enabled after Backpack Mode started must also bridge quiet turns. The cutoff
    /// still wins, and after the Operator pauses the normal idle grace resumes.
    @Test(arguments: [false, true])
    func signalsHoldBackpackModeAwakeButNeverPastTheBatteryCutoff(cutoff: Bool) async {
        let fake = FakeBackpack(), clock = TestClock()
        fake.lidSensor.closed = true
        let operating = Mutex(false)
        let backpack = BackpackController(ports: fake.ports, settings: fake.settings, tickInterval: .seconds(3600),
                                          now: { clock.now }, agentsWorking: { false },
                                          operatorCanStartWork: { operating.withLock { $0 } }, toast: { _ in })
        await backpack.connect(network: "Phone", password: nil, until: .agentsStop)
        operating.withLock { $0 = true }
        clock.advance(by: 3600)
        await backpack.tick()
        #expect(backpack.isOn)
        if cutoff {
            fake.power.value = PowerReading(level: BackpackSettings.cutoff, onBattery: true)
        } else {
            operating.withLock { $0 = false }
            clock.advance(by: BackpackMode.idleGrace)
        }
        await backpack.tick()
        #expect(!backpack.isOn)
    }

    /// The desk click opens the sheet once; ⌘B while it connects neither replaces the sheet, nor
    /// opens another once it is gone, nor turns anything off. The hotspot is out
    /// of range, so the connect keeps retrying and `busy` holds until the Cancel.
    @Test func toggleWhileConnectingDoesNothing() async {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("state.json")
        let fake = FakeBackpack()
        fake.wifi.inRange = ["Home"]
        fake.wifi.joinSucceeds = false
        let controller = AppController(store: StateStore(url: url), preferences: .scratch(), backpackPorts: fake.ports)
        let backpack = controller.backpack
        controller.toggleBackpack()
        guard case .backpack(let model)? = controller.sheet else { Issue.record("no sheet"); return }
        let connecting = Task { await backpack.connect(network: "Phone", password: nil) }
        await eventually(describing: "the connect to start") { backpack.busy }
        controller.toggleBackpack()
        guard case .backpack(let same)? = controller.sheet else { Issue.record("sheet replaced"); return }
        #expect(same === model)
        controller.sheet = nil
        controller.toggleBackpack()
        #expect(controller.sheet == nil, "no sheet while it connects")
        #expect(backpack.busy && !backpack.isOn)
        await backpack.cancelConnect()
        await connecting.value
        #expect(!backpack.isOn && !backpack.busy)
    }

    /// The mode ended itself and is rejoining Wi-Fi: no `busy`, but it switches, so a click does
    /// nothing. Once the rejoin is over the click opens the sheet again.
    @Test func toggleWhileTheSelfEndingRejoinRunsDoesNothing() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("state.json")
        let fake = FakeBackpack()
        let controller = AppController(store: StateStore(url: url), preferences: .scratch(), backpackPorts: fake.ports)
        let setup = BackpackSetup(sleepRule: true, location: true, network: "Phone")
        controller.backpack.preview(state: .off, setup: setup, transition: .turningOff)
        #expect(!controller.backpack.busy)
        controller.toggleBackpack()
        #expect(controller.sheet == nil, "no sheet while it switches")
        controller.backpack.preview(state: .off, setup: setup, transition: nil)
        controller.toggleBackpack()
        guard case .backpack? = controller.sheet else { Issue.record("no sheet once it has switched"); return }
    }
}
