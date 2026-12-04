import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmSensors

/// The real MultitouchSupport device on this Mac. Skipped on CI (no trackpad on the runner).
/// Somebody may be touching the pad, so the number of frames while running is not asserted;
/// that none arrive after the stop is.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil), .serialized)
struct ForceLiveTests {
    @Test func deviceStartsAndStopReallyStops() async throws {
        let backend = MultitouchForceBackend()
        #expect(backend.resolve(), "symbols or the built-in force device are missing")
        #expect(backend.forceDeviceCount == 1)

        let frames = Atomic<Int>(0)
        #expect(backend.start { _ in frames.add(1, ordering: .relaxed) } == .started)
        #expect(backend.isRunning)
        try await Task.sleep(for: .milliseconds(500))
        let whileRunning = frames.load(ordering: .relaxed)
        backend.stop()
        #expect(!backend.isRunning)
        #expect(ContactFrameRegistry.count == 0)
        let atStop = frames.load(ordering: .relaxed)
        try await Task.sleep(for: .milliseconds(700))
        #expect(frames.load(ordering: .relaxed) == atStop, "frames arrived after MTDeviceStop")
        if ProcessInfo.processInfo.environment["QALM_PROBE_DUMP"] != nil {
            print("[trackpad.force] frames in 0.5 s while running: \(whileRunning) (0 when untouched)")
        }

        // The device can be started again after a stop.
        #expect(backend.start { _ in } == .started)
        backend.stop()
    }

    @Test func streamEndToEndWithQuarantine() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("force-live-\(UUID().uuidString)")
        let quarantine = Quarantine(directory: dir)
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine })
        #expect(force.isAvailable)
        let token = force.start { _ in }
        #expect(force.subscriberCount == 1)
        #expect(force.isRunning)
        try await Task.sleep(for: .milliseconds(200))
        token.cancel()
        #expect(force.subscriberCount == 0)
        #expect(!force.isRunning)
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .ok(build: Sysctl.osBuild))
        #expect(force.isAvailable)
    }
}
