import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmSensors

/// True on a Mac with a built-in force trackpad (a Mac mini or a headless runner has none). The
/// same enumeration the backend does, read-only: it starts nothing. File scope so the suite's
/// trait can read it off the main actor.
private let hasForceTrackpad: Bool = {
    let fw = PrivateSymbol.multitouchSupport
    guard let createList = PrivateSymbol.load(framework: fw, symbol: "MTDeviceCreateList", as: MTDeviceCreateListFn.self),
          let isBuiltIn = PrivateSymbol.load(framework: fw, symbol: "MTDeviceIsBuiltIn", as: MTDeviceBoolFn.self),
          let supportsForce = PrivateSymbol.load(framework: fw, symbol: "MTDeviceSupportsForce", as: MTDeviceBoolFn.self)
    else { return true }   // a symbol is gone (a macOS update): run the suite so it fails loudly, never skips
    guard let list = createList()?.takeRetainedValue() else { return false }
    return (0..<CFArrayGetCount(list)).contains { index in
        guard let raw = CFArrayGetValueAtIndex(list, index) else { return false }
        let device = UnsafeMutableRawPointer(mutating: raw)
        return isBuiltIn(device) && supportsForce(device)
    }
}()

/// The real MultitouchSupport device on this Mac. Skipped on CI, and on a Mac with no force
/// trackpad (the skip shows in the test report). Somebody may be touching the pad, so the number
/// of frames while running is not asserted; that none arrive after the stop is.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil && hasForceTrackpad,
                           "needs a Mac with a built-in force trackpad, outside CI"), .serialized)
struct ForceLiveTests {
    @Test func deviceStartsAndStopReallyStops() async throws {
        let backend = MultitouchForceBackend()
        #expect(backend.resolve(), "symbols or the built-in force device are missing")
        #expect(backend.forceDeviceCount == 1)

        let frames = Atomic<Int>(0)
        #expect(backend.start { _ in frames.add(1, ordering: .relaxed) } == .started)
        #expect(backend.isRunning)
        // The registry is global and other suites run in parallel with this one (the fake-device
        // tests add entries and some never stop), so check this device's own entry, not the count.
        let key = try #require(backend.registryKey)
        #expect(ContactFrameRegistry.contains(key))
        try await Task.sleep(for: .milliseconds(500))
        let whileRunning = frames.load(ordering: .relaxed)
        backend.stop()
        #expect(!backend.isRunning)
        #expect(!ContactFrameRegistry.contains(key), "stop left this device's callback registered")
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
