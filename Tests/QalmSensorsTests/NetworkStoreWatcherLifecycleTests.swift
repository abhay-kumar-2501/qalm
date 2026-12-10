import Foundation
import Testing
@testable import QalmSensors

/// Regression: the watcher used to hand SystemConfiguration an unretained box and had no `deinit`,
/// so a callback after the watcher was released could reach freed memory.
@Suite struct NetworkStoreWatcherLifecycleTests {
    private final class Sentinel: Sendable {}

    /// SystemConfiguration frees the store and callback box on its own queue shortly after `stop`.
    private func waitUntilFreed(_ isFreed: () -> Bool) async -> Bool {
        // No event to wait on: the free happens on SystemConfiguration's own queue. The limit only ends a
        // wait for something that never comes, so it is generous for a busy CI Mac.
        let deadline = ContinuousClock.now + .seconds(30)
        while !isFreed(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return isFreed()
    }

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

    @Test func stopReleasesTheHandler() async {
        weak var weakSentinel: Sentinel?
        let watcher = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv4"])
        do {
            let sentinel = Sentinel()
            weakSentinel = sentinel
            watcher.start { _ = sentinel }
        }
        watcher.stop()
        #expect(!watcher.isRunning)
        #expect(await waitUntilFreed { weakSentinel == nil })
    }

    @Test func releasingARunningWatcherRemovesItsRegistration() async {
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
        #expect(await waitUntilFreed { weakSentinel == nil })  // the store, and with it the callback box, is gone
    }

    @Test func restartReplacesTheOldHandler() async {
        weak var first: Sentinel?
        let watcher = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv6"])
        do {
            let s = Sentinel()
            first = s
            watcher.start { _ = s }
        }
        watcher.start {}
        #expect(await waitUntilFreed { first == nil })
        watcher.stop()
    }
}
