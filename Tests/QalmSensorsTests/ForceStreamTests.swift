import Foundation
import QalmCore
import Synchronization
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
    var id: Int32 = 1
    var angle: Float = 1.5708
    var major: Float = 8
    var minor: Float = 7

    static func frame(_ contacts: [ContactBytes], layout: ContactLayout = .mtTouch96) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: contacts.count * layout.stride)
        bytes.withUnsafeMutableBytes { raw in
            for (i, c) in contacts.enumerated() {
                let base = i * layout.stride
                raw.storeBytes(of: c.id, toByteOffset: base + layout.identifierOffset, as: Int32.self)
                raw.storeBytes(of: c.angle, toByteOffset: base + layout.angleOffset, as: Float.self)
                raw.storeBytes(of: c.major, toByteOffset: base + layout.majorAxisOffset, as: Float.self)
                raw.storeBytes(of: c.minor, toByteOffset: base + layout.minorAxisOffset, as: Float.self)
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
        let contact = try #require(contacts.first)
        #expect(contacts.count == 1)
        #expect(contact.state == 1 && contact.pressure == 0 && contact.zTotal == 0.125)
        // The drawing fields of the same recorded contact (offsets 16, 32/36, 56, 60, 64).
        #expect(contact.id == 3)
        #expect(abs(contact.x - 0.5226) < 0.001 && abs(contact.y - 0.3217) < 0.001)
        #expect(abs(contact.angle - 1.2986) < 0.001)
        #expect(abs(contact.major - 8.31) < 0.01 && abs(contact.minor - 7.23) < 0.01)
        bytes.withUnsafeBytes { raw in
            #expect(raw.loadUnaligned(fromByteOffset: 0, as: Int32.self) == 184)              // frame
            #expect(raw.loadUnaligned(fromByteOffset: 16, as: Int32.self) == 3)               // identifier
            #expect(abs(raw.loadUnaligned(fromByteOffset: 8, as: Double.self) - 403839.38) < 0.01)
            #expect(abs(raw.loadUnaligned(fromByteOffset: 32, as: Float.self) - 0.523) < 0.001)
        }
        // A landing finger is not yet touching: no contact, no force.
        #expect(parse(bytes, count: 1) == ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: 100))
    }

    @Test func recordedBytesWithTouchingStateCountPressure() throws {
        var bytes = Self.recordedLanding
        bytes.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: Int32(4), toByteOffset: 20, as: Int32.self)
            raw.storeBytes(of: Float(58), toByteOffset: 52, as: Float.self)
        }
        let frame = parse(bytes, count: 1)
        #expect(frame?.grams == 58 && frame?.normalized == 58.0 / 500 && frame?.contacts == 1 && frame?.timestamp == 100)
        // The touching contact comes through for the diagram, as recorded.
        let touch = try #require(frame?.touches.first)
        #expect(frame?.touches.count == 1)
        #expect(touch.id == 3 && touch.pressure == 58)
        #expect(abs(touch.x - 0.5226) < 0.001 && abs(touch.y - 0.3217) < 0.001)
        #expect(abs(touch.angle - 1.2986) < 0.001 && abs(touch.majorAxis - 8.31) < 0.01 && abs(touch.minorAxis - 7.23) < 0.01)
    }

    @Test func weighsSettledContactsAndCountsPresence() {
        let bytes = ContactBytes.frame([ContactBytes(state: 4, pressure: 58),
                                        ContactBytes(state: 2, pressure: 5),      // hovering: ignored
                                        ContactBytes(state: 3, pressure: 12),     // making
                                        ContactBytes(state: 5, pressure: 10),     // breaking
                                        ContactBytes(state: 7, pressure: 3)])     // leaving: ignored
        let frame = parse(bytes, count: 5)
        // Only the settled (state 4) contact weighs; making and breaking still count as present.
        #expect(frame?.grams == 58)
        #expect(frame?.contacts == 3 && frame?.touches.count == 3)
        #expect(frame?.normalized == 58.0 / ContactFrameParser.fullScale)
    }

    @Test func makingAndBreakingOnlyWeighNothing() {
        let frame = parse(ContactBytes.frame([ContactBytes(state: 3, pressure: 12), ContactBytes(state: 5, pressure: 10)]), count: 2)
        #expect(frame?.grams == 0 && frame?.contacts == 2)
    }

    @Test func largePressureIsClampedNotDropped() {
        let max = ContactFrameParser.maxContactPressure
        let frame = parse(ContactBytes.frame([ContactBytes(state: 4, pressure: 1e6)]), count: 1)
        #expect(frame?.grams == max && frame?.touches.first?.pressure == max && frame?.contacts == 1)
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: Float(max) + 1)]), count: 1)?.grams == max)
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

    // MARK: Per-contact touches (design spec D2)

    @Test func touchesCarryPositionAxesAngleAndIdentifier() throws {
        let bytes = ContactBytes.frame([ContactBytes(state: 4, pressure: 35, x: 0.12, y: 0.16, id: 2, angle: 1.3, major: 8.3, minor: 7.2),
                                        ContactBytes(state: 4, pressure: 23, x: 0.56, y: 0.5, id: 5, angle: 0.4, major: 16, minor: 13)])
        let frame = try #require(parse(bytes, count: 2))
        #expect(frame.touches.count == 2)
        let finger = frame.touches[0], object = frame.touches[1]
        #expect(finger.id == 2 && object.id == 5)
        #expect(abs(finger.x - 0.12) < 1e-6 && abs(finger.y - 0.16) < 1e-6)
        #expect(abs(object.x - 0.56) < 1e-6 && abs(object.y - 0.5) < 1e-6)
        #expect(finger.pressure == 35 && object.pressure == 23)
        #expect(abs(finger.angle - 1.3) < 1e-6 && abs(object.angle - 0.4) < 1e-6)
        #expect(abs(finger.majorAxis - 8.3) < 1e-5 && abs(finger.minorAxis - 7.2) < 1e-5)
        #expect(abs(object.majorAxis - 16) < 1e-6 && abs(object.minorAxis - 13) < 1e-6)
        // The summed force is unchanged by the new fields.
        #expect(frame.grams == 58 && frame.contacts == 2)
    }

    @Test func nonTouchingContactsAreExcludedFromTouches() {
        let bytes = ContactBytes.frame([ContactBytes(state: 2, pressure: 5, id: 1),        // hovering
                                        ContactBytes(state: 3, pressure: 12, id: 2),       // making
                                        ContactBytes(state: 4, pressure: 30, id: 3),       // touching
                                        ContactBytes(state: 5, pressure: 10, id: 4),       // breaking
                                        ContactBytes(state: 7, pressure: 3, id: 5)])       // leaving
        let frame = parse(bytes, count: 5)
        #expect(frame?.touches.map(\.id) == [2, 3, 4])
        #expect(frame?.touches.count == frame?.contacts)
    }

    @Test func positionsAreClampedAndOddAxesNeverDropTheFrame() throws {
        // Positions inside the -1…2 range check but outside the pad are clamped to 0…1.
        let edge = ContactBytes.frame([ContactBytes(state: 4, pressure: 20, x: -0.4, y: 1.7),
                                       ContactBytes(state: 4, pressure: 20, x: 1.3, y: -0.2)])
        let frame = try #require(parse(edge, count: 2))
        #expect(frame.touches[0].x == 0 && frame.touches[0].y == 1)
        #expect(frame.touches[1].x == 1 && frame.touches[1].y == 0)
        // Axes and angle only draw the contact: odd values are clamped, not fatal.
        let odd = ContactBytes.frame([ContactBytes(state: 4, pressure: 20, angle: .nan, major: 1e6, minor: -3)])
        let oddFrame = try #require(parse(odd, count: 1))
        #expect(oddFrame.touches[0].angle == 0)
        #expect(oddFrame.touches[0].majorAxis == ContactFrameParser.maxAxisMillimeters)
        #expect(oddFrame.touches[0].minorAxis == 0)
        let infinite = ContactBytes.frame([ContactBytes(state: 4, pressure: 20, major: .infinity)])
        #expect(parse(infinite, count: 1)?.touches.first?.majorAxis == 0)
        // The existing range checks still drop a frame with a bad position.
        #expect(parse(ContactBytes.frame([ContactBytes(state: 4, pressure: 20, x: 2.5)]), count: 1) == nil)
    }

    @Test func layoutKeepsTheDocumentedDrawingOffsets() {
        let layout = ContactLayout.mtTouch96
        #expect(layout.identifierOffset == 16)
        #expect(layout.angleOffset == 56 && layout.majorAxisOffset == 60 && layout.minorAxisOffset == 64)
        #expect(layout.minorAxisOffset + 4 <= layout.stride)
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
    var startResult: ForceStartResult = .started
    var running = false
    var onFrame: (@Sendable (ForceFrame) -> Void)?
    /// Uses the real `ContactFrameRegistry` like the real backend: an entry under this key from a
    /// successful start until the stop. A key no real device pointer can have.
    let registryKey = UInt.max - UInt.random(in: 0..<1_000_000)
    var registry: Bool { ContactFrameRegistry.contains(registryKey) }

    func start(_ onFrame: @escaping @Sendable (ForceFrame) -> Void) -> ForceStartResult {
        starts += 1
        guard startResult == .started else { return startResult }
        running = true
        ContactFrameRegistry.set(registryKey, .init(layout: .mtTouch96, onFrame: onFrame))
        self.onFrame = onFrame
        return .started
    }

    func stop() {
        stops += 1
        running = false
        ContactFrameRegistry.set(registryKey, nil)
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

    @Test func unsupportedStartMakesItUnavailableForTheSession() {
        let backend = FakeForceBackend()
        backend.startResult = .unsupported
        let clock = TestClock()
        let quarantine = tempQuarantine()
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: backend, clock: { clock.now })
        #expect(force.isAvailable)                // optimistic until the first start
        let token = force.start { _ in }
        #expect(!force.isAvailable)
        #expect(force.subscriberCount == 0)
        #expect(quarantine.state(LiveTrackpadForce.probeID) == nil)   // graceful failure clears inflight
        clock.now += 60
        #expect(!force.isAvailable)
        _ = force.start { _ in }
        #expect(backend.starts == 1)              // no retry this session
        token.cancel()
    }

    /// No device, or a start error, may pass (wake, a device that appears): the next start after
    /// a short back-off retries, with no setting toggled.
    @Test(arguments: [ForceStartResult.noDevice, .startFailed])
    func aTransientFailureIsRetriedAfterTheBackoff(failure: ForceStartResult) {
        let backend = FakeForceBackend()
        backend.startResult = failure
        let clock = TestClock()
        let quarantine = tempQuarantine()
        let force = LiveTrackpadForce(enabled: true, quarantine: { quarantine }, backend: backend, clock: { clock.now })
        _ = force.start { _ in }
        #expect(backend.starts == 1 && force.subscriberCount == 0)
        #expect(!force.isAvailable)               // the caller sees this failure
        #expect(quarantine.state(LiveTrackpadForce.probeID) == nil)
        // Within the back-off nothing touches the device.
        clock.now += LiveTrackpadForce.retryDelay - 0.5
        _ = force.start { _ in }
        #expect(backend.starts == 1)
        // After it, a start retries; still failing, it backs off again.
        clock.now += 0.5
        #expect(force.isAvailable)
        _ = force.start { _ in }
        #expect(backend.starts == 2 && !force.isAvailable)
        // And once the device works, the stream runs.
        clock.now += LiveTrackpadForce.retryDelay
        backend.startResult = .started
        let token = force.start { _ in }
        #expect(backend.starts == 3 && force.isRunning && force.subscriberCount == 1 && force.isAvailable)
        token.cancel()
    }

    @Test func unsupportedStartIsRetriedAfterReEnabling() {
        let backend = FakeForceBackend()
        backend.startResult = .unsupported
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        _ = force.start { _ in }
        #expect(!force.isAvailable && backend.starts == 1)
        backend.startResult = .started
        force.setEnabled(false)
        force.setEnabled(true)
        #expect(force.isAvailable)
        let token = force.start { _ in }
        #expect(backend.starts == 2 && force.isRunning && backend.registry && force.subscriberCount == 1)
        token.cancel()
    }

    /// The real `ContactFrameRegistry` holds the entry while running and drops it on the stop.
    /// Checked by key, because other tests may register entries at the same time.
    @Test func stopClearsTheRegistry() {
        let backend = FakeForceBackend()
        let force = LiveTrackpadForce(enabled: true, quarantine: { nil }, backend: backend)
        #expect(!ContactFrameRegistry.contains(backend.registryKey))
        let token = force.start { _ in }
        #expect(ContactFrameRegistry.contains(backend.registryKey))
        force.stopAll()
        #expect(!ContactFrameRegistry.contains(backend.registryKey) && !backend.running)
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

@MainActor private final class TestClock { var now: TimeInterval = 1000 }

private final class QuarantineCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

// MARK: - Frame gate

/// A frame already past the registry lookup when `stop()` runs is dropped: the stop closes the
/// entry's gate first, and `dispatch` checks it before delivering.
@Suite struct ContactFrameGateTests {
    @Test func aClosedGateDropsFramesAndAnOpenOneDelivers() {
        let delivered = Mutex(0)
        let key = UInt.max - 2_000_000 - UInt.random(in: 0..<1_000_000)
        let device = UnsafeMutableRawPointer(bitPattern: key)!
        let gate = FrameGate()
        ContactFrameRegistry.set(key, .init(layout: .mtTouch96, onFrame: { _ in delivered.withLock { $0 += 1 } },
                                            gate: gate))
        defer { ContactFrameRegistry.set(key, nil) }

        ContactFrameRegistry.dispatch(device: device, touches: nil, count: 0, timestamp: 1)
        #expect(delivered.withLock { $0 } == 1)

        gate.close()
        ContactFrameRegistry.dispatch(device: device, touches: nil, count: 0, timestamp: 2)
        #expect(delivered.withLock { $0 } == 1)
        #expect(!gate.isOpen)
    }
}
