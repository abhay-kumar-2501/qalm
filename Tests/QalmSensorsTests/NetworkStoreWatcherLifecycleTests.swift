import Foundation
import Testing
@testable import QalmSensors

/// Regression: the watcher used to hand SystemConfiguration an unretained box and had no `deinit`,
/// so a callback after the watcher was released could reach freed memory.
@Suite struct NetworkStoreWatcherLifecycleTests {
    private final class Sentinel: Sendable {}

    @Test func createAndReleaseWithoutStartingIsSafe() {
        var watcher: NetworkStoreWatcher? = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv4"])
        #expect(watcher?.isRunning == false)
        watcher = nil
    }

    @Test func repeatedStartStopIsSafeAndStopIsIdempotent() {
        let watcher = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv4"])
        for _ in 0..<5 {
            watcher.start {}
            #expect(watcher.isRunning)
            watcher.stop()
            watcher.stop()
            #expect(!watcher.isRunning)
        }
    }

    @Test func stopReleasesTheHandler() {
        weak var weakSentinel: Sentinel?
        let watcher = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv4"])
        do {
            let sentinel = Sentinel()
            weakSentinel = sentinel
            watcher.start { _ = sentinel }
        }
        watcher.stop()
        #expect(weakSentinel == nil)
    }

    @Test func releasingARunningWatcherRemovesItsRegistration() {
        weak var weakSentinel: Sentinel?
        weak var weakWatcher: NetworkStoreWatcher?
        do {
            let watcher = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv4"], patterns: ["State:/Network/Interface/.*/IPv4"])
            weakWatcher = watcher
            let sentinel = Sentinel()
            weakSentinel = sentinel
            watcher.start { _ = sentinel }
            #expect(watcher.isRunning)
        }
        #expect(weakWatcher == nil)
        #expect(weakSentinel == nil)  // the store, and with it the callback box, is gone
    }

    @Test func restartReplacesTheOldHandler() {
        weak var first: Sentinel?
        let watcher = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv6"])
        do {
            let s = Sentinel()
            first = s
            watcher.start { _ = s }
        }
        watcher.start {}
        #expect(first == nil)
        watcher.stop()
    }
}
