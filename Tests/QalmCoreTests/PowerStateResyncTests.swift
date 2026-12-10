import AppKit
import Foundation
import Testing
@testable import QalmCore

@MainActor final class FakeScreenReader: SystemScreenReading {
    var snapshot = SystemScreenSnapshot()
    func read() -> SystemScreenSnapshot { snapshot }
}

@MainActor final class ResyncClock {
    var now = ContinuousClock.now
    func advance(_ d: Duration) { now = now.advanced(by: d) }
}

@MainActor private final class ResyncCounter { var value = 0 }

@MainActor private struct Rig {
    let reader = FakeScreenReader()
    let app = NotificationCenter()
    let workspace = NotificationCenter()
    let distributed = NotificationCenter()
    let clock = ResyncClock()
    let state: PowerState

    init() {
        let reader = self.reader, clock = self.clock
        state = PowerState(reader: reader, now: { clock.now }, appCenter: app,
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
        let state = PowerState(reader: reader, appCenter: NotificationCenter(), workspaceCenter: NotificationCenter(),
                               distributedCenter: NotificationCenter())
        #expect(state.isScreenAsleepOrLocked)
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

    @Test func askingWhileLockedRechecksAtMostOnceEveryFewSeconds() {
        let rig = Rig()
        let count = ResyncCounter()
        let token = rig.state.observe { count.value += 1 }
        rig.lock()
        rig.reader.snapshot.screenLocked = false       // the unlock notification was missed
        #expect(rig.state.isScreenAsleepOrLocked)      // too soon to re-read
        rig.clock.advance(.seconds(1))
        #expect(rig.state.isScreenAsleepOrLocked)
        rig.clock.advance(.seconds(3))
        #expect(!rig.state.isScreenAsleepOrLocked)     // the re-read corrects it
        #expect(count.value == 2)
        token.cancel()
    }

    @Test func aMissedScreenSaverStopIsCorrected() {
        let rig = Rig()
        rig.state.screenSaverChanged(active: true)
        #expect(rig.state.isScreenAsleepOrLocked)
        rig.clock.advance(.seconds(4))
        #expect(!rig.state.isScreenAsleepOrLocked)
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
        rig.clock.advance(.seconds(10))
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
}
