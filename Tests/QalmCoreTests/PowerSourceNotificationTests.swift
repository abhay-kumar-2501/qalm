import Foundation
import Testing
@testable import QalmCore

/// Regression: `PowerState` used to leave its IOPS run loop source on the main run loop with an
/// unretained `self` as context, so the first power-source notification after a test dropped its
/// `PowerState` called into freed memory and killed the test process with signal 11.
@MainActor @Suite struct PowerSourceNotificationTests {
    @Test func releasingTheNotificationRemovesItsSource() throws {
        var notification: PowerSourceNotification? = PowerSourceNotification {}
        let source = try #require(notification?.source)
        #expect(CFRunLoopSourceIsValid(source))
        #expect(CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes))
        notification = nil
        #expect(!CFRunLoopSourceIsValid(source))
        #expect(!CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes))
    }

    @Test func releasingPowerStateRemovesItsSource() throws {
        var state: PowerState? = PowerState()
        let source = try #require(state?.powerSourceRunLoopSourceForTesting)
        weak var weakState = state
        state = nil
        #expect(weakState == nil)
        #expect(!CFRunLoopSourceIsValid(source))
        #expect(!CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes))
    }

    /// Review of #102: a screen saver that has not locked counts as asleep, so the Island orders
    /// out and live work (the music bars, a meter's tap) stops as for a lock. Posting the real
    /// distributed notification would reach every app, so the handler is called directly.
    @Test func theScreenSaverCountsAsAsleep() {
        let state = PowerState(reader: FakeScreenReader(), offMain: InlineOffMain(), appCenter: NotificationCenter(),
                               workspaceCenter: NotificationCenter(), distributedCenter: NotificationCenter())
        final class Count { var value = 0 }
        let count = Count()
        let token = state.observe { count.value += 1 }
        let before = state.isScreenAsleepOrLocked
        state.screenSaverChanged(active: true)
        #expect(state.isScreenAsleepOrLocked)
        #expect(count.value == (before ? 0 : 1))
        state.screenSaverChanged(active: true)                    // repeated: no new change
        #expect(count.value == (before ? 0 : 1))
        state.screenSaverChanged(active: false)
        #expect(state.isScreenAsleepOrLocked == before)
        #expect(PowerState.screenSaverDidStart == "com.apple.screensaver.didstart")
        #expect(PowerState.screenSaverDidStop == "com.apple.screensaver.didstop")
        token.cancel()
    }
}
