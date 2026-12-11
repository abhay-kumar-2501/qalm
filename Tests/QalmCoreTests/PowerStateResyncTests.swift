import AppKit
import Foundation
import Testing
@testable import QalmCore

/// A reader that records how often, and on which thread, it was asked. `PowerState` reads off the
/// main thread, so the fake is thread-safe.
final class FakeScreenReader: SystemScreenReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _snapshot = SystemScreenSnapshot()
    private var _reads = 0
    private var _readsOnMain = 0
    var snapshot: SystemScreenSnapshot {
        get { lock.withLock { _snapshot } }
        set { lock.withLock { _snapshot = newValue } }
    }
    var reads: Int { lock.withLock { _reads } }
    var readsOnMain: Int { lock.withLock { _readsOnMain } }
    func read() -> SystemScreenSnapshot {
        lock.withLock {
            _reads += 1
            if Thread.isMainThread { _readsOnMain += 1 }
            return _snapshot
        }
    }
}

/// Runs both steps at once, so a test sees the result of a notification right away.
final class InlineOffMain: OffMainRunning {
    func run<T: Sendable>(_ work: @escaping @Sendable () -> T, deliver: @escaping @MainActor @Sendable (T) -> Void) {
        let value = work()
        MainActor.assumeIsolated { deliver(value) }
    }
}

/// Holds the one armed re-check so tests fire it by hand instead of waiting.
@MainActor final class ResyncScheduler {
    private(set) var armed: [(delay: Duration, block: @MainActor () -> Void)?] = []
    private(set) var cancelled = 0
    /// The delay of the most recent re-check armed.
    private(set) var lastDelay: Duration?
    var armedCount: Int { armed.compactMap { $0 }.count }
    var recheck: PowerState.Recheck {
        { [self] delay, block in
            let index = armed.count
            lastDelay = delay
            armed.append((delay, block))
            return { [self] in if armed[index] != nil { armed[index] = nil; cancelled += 1 } }
        }
    }
    /// Fires the oldest armed re-check, if any.
    func fire() {
        guard let index = armed.firstIndex(where: { $0 != nil }), let item = armed[index] else { return }
        armed[index] = nil
        item.block()
    }
}

@MainActor private final class ResyncCounter { var value = 0 }

@MainActor private struct Rig {
    let reader: FakeScreenReader
    let app = NotificationCenter()
    let workspace = NotificationCenter()
    let distributed = NotificationCenter()
    let scheduler = ResyncScheduler()
    let state: PowerState

    init(reader: FakeScreenReader = FakeScreenReader()) {
        self.reader = reader
        state = PowerState(reader: reader, recheck: scheduler.recheck, offMain: InlineOffMain(), appCenter: app,
                           workspaceCenter: workspace, distributedCenter: distributed)
    }

    func lock() {
        reader.snapshot.screenLocked = true
        distributed.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
    }
}

@MainActor @Suite struct PowerStateResyncTests {
    @Test func startsFromTheRealState() {
        let reader = FakeScreenReader()
        reader.snapshot.screenLocked = true
        let scheduler = ResyncScheduler()
        let state = PowerState(reader: reader, recheck: scheduler.recheck, offMain: InlineOffMain(), appCenter: NotificationCenter(),
                               workspaceCenter: NotificationCenter(), distributedCenter: NotificationCenter())
        #expect(state.isScreenAsleepOrLocked)
        #expect(scheduler.armedCount == 1)
    }

    @Test func aMissedUnlockIsCorrectedOnTheNextActivation() {
        let rig = Rig()
        let count = ResyncCounter()
        let token = rig.state.observe { count.value += 1 }
        rig.lock()
        #expect(rig.state.isScreenAsleepOrLocked)
        #expect(count.value == 1)
        // The unlock notification never arrives; the system is unlocked.
        rig.reader.snapshot.screenLocked = false
        rig.app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(!rig.state.isScreenAsleepOrLocked)
        #expect(count.value == 2)
        token.cancel()
    }

    @Test func aMissedWakeIsCorrectedByTheWorkspaceActivation() {
        let rig = Rig()
        rig.workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        rig.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        rig.workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(rig.state.isScreenAsleepOrLocked)
        rig.workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(!rig.state.isScreenAsleepOrLocked)
    }

    @Test func lockedToUnlockedIsReadFromTheSystemNotTheFlags() {
        let rig = Rig()
        rig.lock()
        #expect(rig.state.isScreenAsleepOrLocked)
        // An unlock notification while the system still says locked: stay locked.
        rig.distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(rig.state.isScreenAsleepOrLocked)
        rig.reader.snapshot.screenLocked = false
        rig.distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(!rig.state.isScreenAsleepOrLocked)
    }

    @Test func readingTheStateNeverNotifiesNorTouchesTheSystem() {
        let rig = Rig()
        let count = ResyncCounter()
        let token = rig.state.observe { count.value += 1 }
        rig.lock()
        let reads = rig.reader.reads, calls = count.value
        rig.reader.snapshot.screenLocked = false       // changed behind our back
        for _ in 0..<5 { #expect(rig.state.isScreenAsleepOrLocked) }
        #expect(rig.reader.reads == reads)
        #expect(count.value == calls)
        token.cancel()
    }

    @Test func theRecheckRecoversAMissedUnlockWithNoAppSwitch() {
        let rig = Rig()
        let count = ResyncCounter()
        let token = rig.state.observe { count.value += 1 }
        rig.lock()
        #expect(rig.scheduler.armedCount == 1)         // exactly one, however many hints came
        rig.reader.snapshot.screenLocked = false       // the unlock notification was missed
        rig.scheduler.fire()
        #expect(!rig.state.isScreenAsleepOrLocked)
        #expect(count.value == 2)
        #expect(rig.scheduler.armedCount == 0)         // nothing armed once clear
        token.cancel()
    }

    @Test func theRecheckKeepsWatchingWhileStillLockedAndStopsOnUnlock() {
        let rig = Rig()
        rig.lock()
        rig.scheduler.fire()                           // still locked: re-arms
        #expect(rig.state.isScreenAsleepOrLocked)
        #expect(rig.scheduler.armedCount == 1)
        rig.reader.snapshot.screenLocked = false
        rig.distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(rig.scheduler.armedCount == 0)         // cancelled with the last flag
        #expect(rig.scheduler.cancelled == 1)
    }

    @Test func anAppSwitchReadsNothingWhileTheFlagsAreClear() {
        let rig = Rig()
        let reads = rig.reader.reads
        rig.app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        rig.workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(rig.reader.reads == reads)
    }

    @Test func systemSleepSurvivesAReconcileUntilTheRealWake() {
        let rig = Rig()
        rig.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        rig.workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)   // reconciles
        #expect(rig.state.isScreenAsleepOrLocked)
        rig.scheduler.fire()
        #expect(rig.state.isScreenAsleepOrLocked)
        rig.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!rig.state.isScreenAsleepOrLocked)
    }

    @Test func lowPowerModeNeverDisturbsALockedScreen() {
        let rig = Rig()
        rig.lock()
        let reads = rig.reader.reads
        rig.app.post(name: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil)
        #expect(rig.state.isScreenAsleepOrLocked)
        #expect(rig.reader.reads == reads)
    }

    @Test func theLoginWindowAndFastUserSwitchCountAsAway() {
        let reader = FakeScreenReader()
        reader.snapshot.onConsole = false              // another user, or the login window, owns the console
        let rig = Rig(reader: reader)
        #expect(rig.state.isScreenAsleepOrLocked)
        reader.snapshot.onConsole = true
        rig.workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        #expect(!rig.state.isScreenAsleepOrLocked)
    }

    @Test func aLidClosedOnAnExternalDisplayDoesNotStayAsleep() {
        let rig = Rig()
        // Clamshell: the built-in panel sleeps, but the main display (the external one) is awake.
        rig.workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(rig.state.isScreenAsleepOrLocked)      // the hint, until the system is asked
        rig.scheduler.fire()
        #expect(!rig.state.isScreenAsleepOrLocked)
    }

    @Test func theLiveReaderIsReadOnlyAndFast() {
        let reader = LiveSystemScreenReader()
        let took = ContinuousClock().measure { _ = reader.read() }
        #expect(took < .milliseconds(100))
    }

    @Test func aMissedScreenSaverStopIsCorrectedByTheRecheck() {
        let rig = Rig()
        rig.state.screenSaverChanged(active: true)
        #expect(rig.state.isScreenAsleepOrLocked)
        rig.scheduler.fire()                           // the system says no saver is running
        #expect(!rig.state.isScreenAsleepOrLocked)
    }

    @Test func theScreenSaverStopNotifiesOnceNotTwice() {
        let rig = Rig()
        let count = ResyncCounter()
        let token = rig.state.observe { count.value += 1 }
        rig.state.screenSaverChanged(active: true)
        #expect(count.value == 1)
        rig.state.screenSaverChanged(active: false)
        #expect(count.value == 2)
        #expect(!rig.state.isScreenAsleepOrLocked)
        token.cancel()
    }

    // MARK: Main-thread stall watchdog

    /// Runs `step` and returns how long the main thread was held. A test on the main actor cannot be
    /// sampled by a queue heartbeat (it would not tick until the test returns), so each step is timed
    /// directly: any block over 100 ms fails.
    private func held(_ step: () -> Void) -> Duration {
        let clock = ContinuousClock()
        return clock.measure(step)
    }

    @Test func everyPowerScenarioEndsRightAndNeverStallsTheMainThread() {
        let rig = Rig()
        var worst = Duration.zero
        func run(_ step: () -> Void) { worst = max(worst, held(step)) }
        let ws = rig.workspace, dnc = rig.distributed

        // Sleep, then wake.
        run {
            rig.reader.snapshot.displaysAsleep = true
            ws.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            ws.post(name: NSWorkspace.willSleepNotification, object: nil)
        }
        #expect(rig.state.isScreenAsleepOrLocked)
        run {
            rig.reader.snapshot.displaysAsleep = false
            ws.post(name: NSWorkspace.didWakeNotification, object: nil)
            ws.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        }
        #expect(!rig.state.isScreenAsleepOrLocked)

        // Lid closed (display asleep, system awake), then opened. A re-check while closed stays asleep.
        run {
            rig.reader.snapshot.displaysAsleep = true
            ws.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        }
        rig.scheduler.fire()                          // still closed: the re-check keeps it asleep
        #expect(rig.state.isScreenAsleepOrLocked)
        run {
            rig.reader.snapshot.displaysAsleep = false
            ws.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        }
        #expect(!rig.state.isScreenAsleepOrLocked)

        // Lock, then unlock.
        run { rig.lock() }
        #expect(rig.state.isScreenAsleepOrLocked)
        run {
            rig.reader.snapshot.screenLocked = false
            dnc.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        }
        #expect(!rig.state.isScreenAsleepOrLocked)

        // Fast user switch away and back.
        run {
            rig.reader.snapshot.onConsole = false
            ws.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        }
        #expect(rig.state.isScreenAsleepOrLocked)
        run {
            rig.reader.snapshot.onConsole = true
            ws.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        }
        #expect(!rig.state.isScreenAsleepOrLocked)

        // A missed unlock, fixed on activation.
        run { rig.lock() }
        rig.reader.snapshot.screenLocked = false
        #expect(rig.state.isScreenAsleepOrLocked)
        run { rig.app.post(name: NSApplication.didBecomeActiveNotification, object: nil) }
        #expect(!rig.state.isScreenAsleepOrLocked)

        #expect(worst < .milliseconds(100))
    }

}
