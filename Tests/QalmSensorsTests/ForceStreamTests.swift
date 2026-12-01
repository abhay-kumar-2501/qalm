import Foundation
import QalmCore
import Testing
@testable import QalmSensors

// MARK: - Contact frame parsing

/// Builds `MTTouch` bytes with the 96-byte layout.
private struct ContactBytes {
    var state: Int32 = 4
    var pressure: Float = 0
    var zTotal: Float = 0.5
    var x: Float = 0.5
    var y: Float = 0.5

    static func frame(_ contacts: [ContactBytes], layout: ContactLayout = .mtTouch96) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: contacts.count * layout.stride)
        bytes.withUnsafeMutableBytes { raw in
            for (i, c) in contacts.enumerated() {
                let base = i * layout.stride
                raw.storeBytes(of: c.state, toByteOffset: base + layout.stateOffset, as: Int32.self)
                raw.storeBytes(of: c.pressure, toByteOffset: base + layout.pressureOffset, as: Float.self)
                raw.storeBytes(of: c.zTotal, toByteOffset: base + layout.zTotalOffset, as: Float.self)
                raw.storeBytes(of: c.x, toByteOffset: base + layout.positionXOffset, as: Float.self)
                raw.storeBytes(of: c.y, toByteOffset: base + layout.positionYOffset, as: Float.self)
            }
        }
        return bytes
    }
}

private func parse(_ bytes: [UInt8], count: Int, timestamp: Double = 100) -> ForceFrame? {
    bytes.withUnsafeBytes { ContactFrameParser.parse($0, count: count, timestamp: timestamp, layout: .mtTouch96) }
}

private func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = s.startIndex
    while index < s.endIndex {
        let next = s.index(index, offsetBy: 2)
        out.append(UInt8(s[index..<next], radix: 16)!)
        index = next
    }
    return out
}

struct ForceParserTests {
    /// The first contact of a real frame on this Mac (macOS 26.5.2): frame 184, a finger landing
    /// (state 1 "starting", pressure 0, zTotal 0.125). Recorded with tools/probes/force_frames.swift.
    static let recordedLanding = hex(
        "b80000000000000052b81e85fda5184103000000010000000000000000000000e6ca053fe2b1a43e00000000000000000000003e"
        + "00000000e038a63fc3f50441295ce740713da240713dae41000000000000000000000000000000000000483e")

    @Test func recordedBytesMatchTheLayout() throws {
        let bytes = Self.recordedLanding
        #expect(bytes.count == 96)
        let contacts = try #require(bytes.withUnsafeBytes { ContactFrameParser.contacts($0, count: 1, layout: .mtTouch96) })
        #expect(contacts == [ContactSample(state: 1, pressure: 0, zTotal: 0.125)])
        bytes.withUnsafeBytes { raw in
            #expect(raw.loadUnaligned(fromByteOffset: 0, as: Int32.self) == 184)              // frame
            #expect(raw.loadUnaligned(fromByteOffset: 16, as: Int32.self) == 3)               // identifier
            #expect(abs(raw.loadUnaligned(fromByteOffset: 8, as: Double.self) - 403839.38) < 0.01)
            #expect(abs(raw.loadUnaligned(fromByteOffset: 32, as: Float.self) - 0.523) < 0.001)
        }
        // A landing finger is not yet touching: no contact, no force.
        #expect(parse(bytes, count: 1) == ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: 100))
    }

    @Test func recordedBytesWithTouchingStateCountPressure() {
        var bytes = Self.recordedLanding
        bytes.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: Int32(4), toByteOffset: 20, as: Int32.self)
            raw.storeBytes(of: Float(58), toByteOffset: 52, as: Float.self)
        }
        #expect(parse(bytes, count: 1) == ForceFrame(grams: 58, normalized: 58 / 500, contacts: 1, timestamp: 100))
    }

    @Test func sumsOnlyTouchingContacts() {
        let bytes = ContactBytes.frame([ContactBytes(state: 4, pressure: 58),
                                        ContactBytes(state: 2, pressure: 5),      // hovering: ignored
                                        ContactBytes(state: 3, pressure: 12),     // making
                                        ContactBytes(state: 5, pressure: 10),     // breaking
                                        ContactBytes(state: 7, pressure: 3)])     // leaving: ignored
        let frame = parse(bytes, count: 5)
        #expect(frame?.grams == 80)
        #expect(frame?.contacts == 3)
        #expect(frame?.normalized == 80.0 / ContactFrameParser.fullScale)
    }

    @Test func emptyFrameMeansLifted() {
        #expect(parse([], count: 0) == ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: 100))
    }

    @Test func normalizedIsClamped() {
        let bytes = ContactBytes.frame(Array(repeating: ContactBytes(state: 4, pressure: 400), count: 3))
        let frame = parse(bytes, count: 3)
        #expect(frame?.normalized == 1)
        #expect(frame?.grams == 1200)
    }

    @Test func dropsImplausibleFrames() {
        let good = ContactBytes(state: 4, pressure: 30)
        #expect(parse(ContactBytes.frame([good]), count: 1) != nil)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: .nan)]), count: 1) == nil)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: -1)]), count: 1) == nil)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: 1e6)]), count: 1) == nil)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: .infinity)]), count: 1) == nil)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 9, pressure: 30)]), count: 1) == nil)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: 30, zTotal: .nan)]), count: 1) == nil)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: 30, x: 1e9)]), count: 1) == nil)
        // One bad contact poisons the frame: the layout is probably wrong.
        #expect(parse(ContactBytes.frame([good, ContactBytes(state: -3, pressure: 1)]), count: 2) == nil)
        // Count and buffer must agree; the count must be sane.
        #expect(parse(ContactBytes.frame([good]), count: 2) == nil)
        #expect(parse(ContactBytes.frame(Array(repeating: good, count: 33)), count: 33) == nil)
        #expect(parse([], count: -1) == nil)
        #expect(parse(ContactBytes.frame([good]), count: 1, timestamp: .nan) == nil)
        #expect(parse(ContactBytes.frame([good]), count: 1, timestamp: -1) == nil)
    }

    @Test func layoutIsKnownOnlyOnAllowlistedMajors() {
        #expect(ContactLayout.forOS(major: 26) == .mtTouch96)
        #expect(ContactLayout.forOS(major: 14) == .mtTouch96)
        #expect(ContactLayout.forOS(major: 27) == nil)
        #expect(ContactLayout.forOS(major: 13) == nil)
        #expect(ContactLayout.mtTouch96.stride == 96)
    }
}

// MARK: - Stream lifecycle on a fake device

@MainActor private final class FakeForceBackend: ForceDeviceBackend {
    var starts = 0
    var stops = 0
    var startResult = true
    var running = false
    var onFrame: (@Sendable (ForceFrame) -> Void)?

    func start(_ onFrame: @escaping @Sendable (ForceFrame) -> Void) -> Bool {
        starts += 1
        guard startResult else { return false }
        running = true
        self.onFrame = onFrame
        return true
    }

    func stop() {
        stops += 1
        running = false
    }

    /// Delivers a frame from a background thread, like MultitouchSupport, then lets main run.
    func emit(_ frame: ForceFrame) async {
        guard let onFrame else { return }
        await Task.detached { onFrame(frame) }.value
        await settle()
    }
}

@MainActor private func settle() async {
    for _ in 0..<3 {
        try? await Task.sleep(for: .milliseconds(20))
        await Task.yield()
    }
}

private func frame(_ grams: Double, contacts: Int = 1, at t: Double = 1) -> ForceFrame {
    ForceFrame(grams: grams, normalized: grams / 500, contacts: contacts, timestamp: t)
}

private func tempQuarantine(build: String = "TEST1") -> Quarantine {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("force-q-\(UUID().uuidString)")
    return Quarantine(directory: dir, build: build)
}

@MainActor struct ForceStreamTests {
    @Test func firstSubscriberStartsAndLastStops() async {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        #expect(force.isAvailable)
        #expect(backend.starts == 0)   // nothing runs while nobody subscribes

        var a: [ForceFrame] = []
        var b: [ForceFrame] = []
        let tokenA = force.start { a.append($0) }
        let tokenB = force.start { b.append($0) }
        #expect(backend.starts == 1)
        #expect(force.subscriberCount == 2)
        #expect(force.isRunning)

        await backend.emit(frame(10, at: 1))
        #expect(a.map(\.grams) == [10] && b.map(\.grams) == [10])

        tokenA.cancel()
        #expect(force.subscriberCount == 1)
        #expect(backend.stops == 0)
        await backend.emit(frame(20, at: 2))
        #expect(a.count == 1 && b.map(\.grams) == [10, 20])

        tokenB.cancel()
        #expect(force.subscriberCount == 0)
        #expect(backend.stops == 1)
        #expect(!force.isRunning)
        // A frame still in flight from the device thread is not delivered after the stop.
        await backend.emit(frame(30, at: 3))
        #expect(a.count == 1 && b.count == 2)

        // A new subscriber starts the device again.
        let tokenC = force.start { _ in }
        #expect(backend.starts == 2)
        tokenC.cancel()
        #expect(backend.stops == 2)
    }

    @Test func releasingTheTokenStops() {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        var token: ObservationToken? = force.start { _ in }
        #expect(force.subscriberCount == 1)
        token = nil
        _ = token
        #expect(force.subscriberCount == 0)
        #expect(backend.stops == 1)
    }

    @Test func cancelFromABackgroundThreadStopsOnMain() async {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        let token = force.start { _ in }
        await Task.detached { token.cancel() }.value
        await settle()
        #expect(force.subscriberCount == 0)
        #expect(backend.stops == 1)
    }

    @Test func burstsAreBatchedNotLost() async {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        var received: [Double] = []
        let token = force.start { received.append($0.timestamp) }
        let onFrame = backend.onFrame!
        await Task.detached { for i in 0..<40 { onFrame(frame(1, at: Double(i))) } }.value
        await settle()
        #expect(received == (0..<40).map(Double.init))
        token.cancel()
    }

    @Test func subscriberCancellingInsideDeliveryIsSafe() async {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        var token: ObservationToken?
        var count = 0
        token = force.start { _ in
            count += 1
            token?.cancel()
        }
        let onFrame = backend.onFrame!
        await Task.detached { for i in 0..<5 { onFrame(frame(1, at: Double(i))) } }.value
        await settle()
        #expect(count == 1)
        #expect(backend.stops == 1)
    }

    @Test func disabledLoadsNothing() {
        let backend = FakeForceBackend()
        let asked = QuarantineCounter()
        let force = LiveTrackpadForce(enabled: false, quarantine: { asked.bump(); return nil }, backend: backend)
        #expect(!force.isAvailable)
        let token = force.start { _ in }
        #expect(backend.starts == 0)
        #expect(force.subscriberCount == 0)
        #expect(asked.value == 0)
        token.cancel()
    }

    @Test func switchingOffStopsARunningStream() async {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        var received = 0
        let token = force.start { _ in received += 1 }
        let onFrame = backend.onFrame!
        force.setEnabled(false)
        #expect(!force.isAvailable)
        #expect(backend.stops == 1)
        #expect(force.subscriberCount == 0)
        await Task.detached { onFrame(frame(5)) }.value
        await settle()
        #expect(received == 0)
        // The old token is inert; a new start while off does nothing.
        token.cancel()
        #expect(backend.stops == 1)
        _ = force.start { _ in }
        #expect(backend.starts == 1)
        // On again: available, and a start runs the device.
        force.setEnabled(true)
        #expect(force.isAvailable)
        let again = force.start { _ in }
        #expect(backend.starts == 2)
        again.cancel()
    }

    @Test func stopAllStopsAndDropsSubscribers() {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        let t1 = force.start { _ in }
        let t2 = force.start { _ in }
        force.stopAll()
        #expect(force.subscriberCount == 0)
        #expect(backend.stops == 1)
        t1.cancel()
        t2.cancel()
        #expect(backend.stops == 1)
        #expect(force.isAvailable)
    }

    @Test func failedStartMakesItUnavailable() {
        let backend = FakeForceBackend()
        backend.startResult = false
        let quarantine = tempQuarantine()
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: backend)
        #expect(force.isAvailable)                // optimistic until the first start
        let token = force.start { _ in }
        #expect(!force.isAvailable)
        #expect(force.subscriberCount == 0)
        #expect(quarantine.state(LiveTrackpadForce.probeID) == nil)   // graceful failure clears inflight
        _ = force.start { _ in }
        #expect(backend.starts == 1)              // no retry this session
        token.cancel()
    }

    // MARK: Quarantine

    @Test func quarantinedNeverStarts() {
        let backend = FakeForceBackend()
        let quarantine = tempQuarantine()
        quarantine.markQuarantined(LiveTrackpadForce.probeID)
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: backend)
        #expect(!force.isAvailable)
        _ = force.start { _ in }
        #expect(backend.starts == 0)
    }

    @Test func quarantineFromAnotherBuildDoesNotBlock() {
        let old = tempQuarantine(build: "OLD")
        old.markQuarantined(LiveTrackpadForce.probeID)
        let quarantine = Quarantine(directory: old.fileURL.deletingLastPathComponent(), build: "NEW")
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: FakeForceBackend())
        #expect(force.isAvailable)
    }

    @Test func inflightUntilATouchedFrame() async {
        let backend = FakeForceBackend()
        let quarantine = tempQuarantine()
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: backend)
        let token = force.start { _ in }
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .inflight)
        await backend.emit(frame(0, contacts: 0))
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .inflight)
        await backend.emit(frame(42, contacts: 1))
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .ok(build: "TEST1"))
        token.cancel()
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .ok(build: "TEST1"))
    }

    @Test func cleanStopConfirmsOK() {
        let quarantine = tempQuarantine()
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: FakeForceBackend())
        let token = force.start { _ in }
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .inflight)
        token.cancel()
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .ok(build: "TEST1"))
    }

    @Test func crashWhileInflightQuarantinesNextLaunch() {
        let quarantine = tempQuarantine()
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: FakeForceBackend())
        let token = force.start { _ in }
        // "Crash": the next launch reads the file while the entry is still inflight.
        let nextLaunch = Quarantine(directory: quarantine.fileURL.deletingLastPathComponent(), build: "TEST1")
        #expect(nextLaunch.isQuarantined(LiveTrackpadForce.probeID))
        let after = LiveTrackpadForce(enabled: true, quarantine: { nextLaunch }, backend: FakeForceBackend())
        #expect(!after.isAvailable)
        token.cancel()
    }

    @Test func verifiedBuildSkipsTheCheck() {
        let quarantine = tempQuarantine()
        quarantine.markOK(LiveTrackpadForce.probeID)
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: FakeForceBackend())
        let token = force.start { _ in }
        #expect(quarantine.state(LiveTrackpadForce.probeID) == .ok(build: "TEST1"))
        token.cancel()
    }

    @Test func quarantineIsCreatedOnce() {
        let asked = QuarantineCounter()
        let quarantine = tempQuarantine()
        let force = LiveTrackpadForce(enabled: true, quarantine: { asked.bump(); return quarantine },
                                      backend: FakeForceBackend())
        _ = force.isAvailable
        let token = force.start { _ in }
        token.cancel()
        _ = force.isAvailable
        #expect(asked.value == 1)
    }
}

private final class QuarantineCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
