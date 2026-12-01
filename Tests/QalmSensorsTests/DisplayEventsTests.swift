import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Listener lifecycle of the event-driven Display and Input probes on this Mac: install, remove,
/// install again, remove; and a background-queue sample (the hub's real thread) that hops to the
/// main thread for AppKit and HIToolbox without deadlocking. Skipped on CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
struct DisplayEventsTests {
    @Test func geometryListenersInstallAndRemove() {
        let probe = DisplayGeometryProbe()
        #expect(probe.hasEvents)
        probe.startEvents { _ in }
        probe.stopEvents()
        probe.startEvents { _ in }
        probe.stopEvents()
        probe.stopEvents()
    }

    @Test func inputSourceListenerInstallsAndRemoves() {
        let probe = InputSourceProbe()
        #expect(probe.hasEvents)
        probe.startEvents { _ in }
        probe.stopEvents()
        probe.stopEvents()
    }

    @Test func backgroundSampleHopsToMain() async {
        let queue = DispatchQueue(label: "test.sensors")
        let ids: [MetricID] = await withCheckedContinuation { continuation in
            queue.async {
                let readings = DisplayGeometryProbe().sample() + InputSourceProbe().sample()
                continuation.resume(returning: readings.map(\.id))
            }
        }
        #expect(ids.contains("display.resolution"))
        #expect(ids.contains("input.source"))
    }
}
