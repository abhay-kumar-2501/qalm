import Foundation
import Observation
import Testing
@testable import QalmClaude

@Observable @MainActor private final class Flag {
    var done = false
}

@MainActor private final class PlainBox {
    var done = false
}

@MainActor @Suite struct WaitUntilTests {
    /// Budget: waiting for an observed change costs at most one wakeup per 250 ms recheck plus the
    /// change itself, where the old helper polled the main actor every 5 ms (50x more).
    @Test func wakesOnTheObservedChangeNotByPolling() async {
        let flag = Flag()
        let started = ContinuousClock.now
        Task { try? await Task.sleep(for: .milliseconds(600)); flag.done = true }
        let wakeups = await waitUntil { flag.done }
        let elapsed = ContinuousClock.now - started
        #expect(flag.done)
        let ceiling = Int(elapsed / WakeOnce.recheck) + 2
        #expect(wakeups <= ceiling, "\(wakeups) wakeups in \(elapsed); 5 ms polling would take \(Int(elapsed / .milliseconds(5)))")
    }

    @Test func unobservedStateIsStillSeenByTheRecheck() async {
        let box = PlainBox()
        Task { try? await Task.sleep(for: .milliseconds(100)); box.done = true }
        await waitUntil { box.done }
        #expect(box.done)
    }

    @Test func aConditionAlreadyTrueReturnsWithoutWaking() async {
        #expect(await waitUntil { true } == 0)
    }

    @Test func runningOutRecordsAnIssueInsteadOfFallingThrough() async {
        await withKnownIssue {
            await waitUntil({ false }, limit: .milliseconds(50))
        }
    }

    @Test func theGateFiresOnceWhicheverComesFirst() async {
        let early = WakeOnce()
        early.fire()
        early.fire()
        await early.wait()        // fired before the wait: returns at once
        let late = WakeOnce()
        Task { late.fire(); late.fire() }
        await late.wait()
    }
}
