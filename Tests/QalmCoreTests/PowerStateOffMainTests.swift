import AppKit
import Foundation
import Testing
@testable import QalmCore

/// Wraps the live runner: records the thread every read runs on and signals each delivery, so a test
/// waits on the delivery itself, never on the clock.
private final class RecordingRunner: OffMainRunning, @unchecked Sendable {
    private let live = LiveOffMainRunner()
    private let lock = NSLock()
    private var _workOnMain = 0
    private var _works = 0
    let delivered: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation

    init() { (delivered, signal) = AsyncStream<Void>.makeStream() }

    var workOnMain: Int { lock.withLock { _workOnMain } }
    var works: Int { lock.withLock { _works } }

    func run<T: Sendable>(_ work: @escaping @Sendable () -> T, deliver: @escaping @MainActor @Sendable (T) -> Void) {
        live.run({ [self] in
            lock.withLock {
                _works += 1
                if Thread.isMainThread { _workOnMain += 1 }
            }
            return work()
        }, deliver: { [signal] value in
            deliver(value)
            signal.yield()
        })
    }
}

/// Holds each read's two steps so a test can run them one at a time, in any order.
@MainActor private final class StepRunner: OffMainRunning {
    nonisolated init() {}
    private var pending: [@Sendable () -> (@MainActor () -> Void)] = []
    nonisolated func run<T: Sendable>(_ work: @escaping @Sendable () -> T, deliver: @escaping @MainActor @Sendable (T) -> Void) {
        MainActor.assumeIsolated {
            pending.append { let value = work(); return { deliver(value) } }
        }
    }
    var count: Int { pending.count }
    /// Reads the system now for the oldest read, and returns the step that delivers it.
    func readOldest() -> @MainActor () -> Void { pending.removeFirst()() }
}

@MainActor @Suite struct PowerStateOffMainTests {
    private func lockedState(reader: FakeScreenReader, scheduler: ResyncScheduler,
                             runner: any OffMainRunning, distributed: NotificationCenter = NotificationCenter(),
                             workspace: NotificationCenter = NotificationCenter()) -> PowerState {
        PowerState(reader: reader, recheck: scheduler.recheck, offMain: runner, appCenter: NotificationCenter(),
                   workspaceCenter: workspace, distributedCenter: distributed)
    }

    @Test func noSystemReadEverRunsOnTheMainThread() async {
        let reader = FakeScreenReader()
        let runner = RecordingRunner()
        let app = NotificationCenter(), workspace = NotificationCenter(), distributed = NotificationCenter()
        let state = PowerState(reader: reader, recheck: ResyncScheduler().recheck, offMain: runner, appCenter: app,
                               workspaceCenter: workspace, distributedCenter: distributed)
        var deliveries = runner.delivered.makeAsyncIterator()
        // Launch: the power source and the screen state.
        await deliveries.next(); await deliveries.next()
        // Every notification that reads the system.
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)           // source + screen
        await deliveries.next(); await deliveries.next()
        distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        await deliveries.next()
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        await deliveries.next()
        state.screenSaverChanged(active: false)
        await deliveries.next()
        #expect(runner.works >= 6)
        #expect(runner.workOnMain == 0)
        #expect(reader.reads >= 4)
        #expect(reader.readsOnMain == 0)
    }

    @Test func aShortFollowUpFollowsAnUnlockThatTheSystemDoesNotConfirmYet() {
        let reader = FakeScreenReader()
        let scheduler = ResyncScheduler()
        let distributed = NotificationCenter()
        let state = lockedState(reader: reader, scheduler: scheduler, runner: InlineOffMain(), distributed: distributed)
        reader.snapshot.screenLocked = true
        distributed.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        #expect(state.isScreenAsleepOrLocked)
        #expect(scheduler.lastDelay == PowerState.recheckInterval)
        // The unlock notification arrives, but the session still says locked for a moment.
        distributed.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(state.isScreenAsleepOrLocked)
        #expect(scheduler.lastDelay == PowerState.followUpInterval)
        #expect(scheduler.armedCount == 1)                 // still one re-check, not two
        reader.snapshot.screenLocked = false
        scheduler.fire()                                   // the follow-up
        #expect(!state.isScreenAsleepOrLocked)
        #expect(scheduler.armedCount == 0)
    }

    @Test func theFollowUpFallsBackToTheNormalIntervalWhileStillLocked() {
        let reader = FakeScreenReader()
        let scheduler = ResyncScheduler()
        let workspace = NotificationCenter()
        let state = lockedState(reader: reader, scheduler: scheduler, runner: InlineOffMain(), workspace: workspace)
        reader.snapshot.displaysAsleep = true
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(scheduler.lastDelay == PowerState.followUpInterval)
        scheduler.fire()                                    // still asleep: back to the slow check
        #expect(state.isScreenAsleepOrLocked)
        #expect(scheduler.lastDelay == PowerState.recheckInterval)
        #expect(scheduler.armedCount == 1)
    }

    @Test func aReadThatStartedBeforeALockNotificationNeverOverridesIt() {
        let reader = FakeScreenReader()
        let scheduler = ResyncScheduler()
        let runner = StepRunner()
        let distributed = NotificationCenter(), workspace = NotificationCenter()
        let state = lockedState(reader: reader, scheduler: scheduler, runner: runner,
                                distributed: distributed, workspace: workspace)
        // Launch reads (source, screen): deliver them.
        while runner.count > 0 { runner.readOldest()() }
        #expect(!state.isScreenAsleepOrLocked)

        // A read starts and sees "unlocked" ...
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        let staleDelivery = runner.readOldest()
        // ... then the screen locks (a newer fact) before that read is delivered.
        reader.snapshot.screenLocked = true
        distributed.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        #expect(state.isScreenAsleepOrLocked)
        staleDelivery()
        #expect(state.isScreenAsleepOrLocked)               // the old answer was dropped ...
        #expect(runner.count == 1)                          // ... and a fresh read is out
        runner.readOldest()()
        #expect(state.isScreenAsleepOrLocked)               // and it agrees: locked
    }

    /// The saver's stop notification wins over reads that still see its engine quitting, in either
    /// order of delivery.
    private func saverStop(deliverStopReadFirst: Bool) {
        let reader = FakeScreenReader()
        let scheduler = ResyncScheduler()
        let runner = StepRunner()
        let workspace = NotificationCenter()
        let state = lockedState(reader: reader, scheduler: scheduler, runner: runner, workspace: workspace)
        while runner.count > 0 { runner.readOldest()() }
        reader.snapshot.screenSaverRunning = true            // the engine runs, then lingers while quitting
        state.screenSaverChanged(active: true)
        #expect(state.isScreenAsleepOrLocked)

        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        let earlyRead = runner.readOldest()                   // R1: sees the saver running
        state.screenSaverChanged(active: false)              // the stop notification; R2 starts
        let stopRead = runner.readOldest()                    // R2: the engine is still quitting
        if deliverStopReadFirst {
            stopRead()
            #expect(!state.isScreenAsleepOrLocked)
            earlyRead()                                       // stale: must not bring the saver back
        } else {
            earlyRead()
            stopRead()
        }
        while runner.count > 0 { runner.readOldest()() }      // any follow-up read
        #expect(!state.isScreenAsleepOrLocked)
        reader.snapshot.screenSaverRunning = false
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        while runner.count > 0 { runner.readOldest()() }
        #expect(!state.isScreenAsleepOrLocked)
    }

    @Test func theSaverStopWinsWhenItsReadIsDeliveredFirst() { saverStop(deliverStopReadFirst: true) }
    @Test func theSaverStopWinsWhenAnEarlierReadIsDeliveredFirst() { saverStop(deliverStopReadFirst: false) }
}
