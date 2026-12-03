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
}
