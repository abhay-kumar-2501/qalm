import Foundation
import QalmCore
import Synchronization

/// The trackpad force stream (spec 3.3, 9) over the private MultitouchSupport path.
///
/// - The device runs only while at least one `start` token lives: the first subscriber starts it,
///   the last cancellation stops it (`MTDeviceStop` and unregister). `subscriberCount` feeds
///   Diagnostics (spec 9.4, 12).
/// - Frames arrive on MultitouchSupport's thread at 90 to 125 Hz, are parsed there into
///   `ForceFrame`s, and reach the main actor in batches: one main-queue hop per batch, so main is
///   never flooded and every frame is still delivered (up to `FrameRelay.capacity` per hop).
/// - `isAvailable` never loads the framework. It is `enabled`, not quarantined, and not failed:
///   optimistic until the first `start` resolves the symbols and the device.
///   - An unsupported path (missing symbol, unknown layout) turns it false for the session; a
///     re-enable of "Undocumented sensors" tries again.
///   - No device or a failed `MTDeviceStart` turns it false for `retryDelay` only, so the caller
///     sees the failure, and the next `start` after that retries (wake, a device that appears).
///   The scale must anyway treat "started but no frames" as unavailable (spec 9.1).
/// - Quarantine (spec 4.4, probe id `trackpad.force`): skipped when quarantined. When the build
///   needs a check, the entry is `inflight` before the first MultitouchSupport call and becomes
///   `ok` once the device started AND either a touched frame was parsed or the stream stopped
///   cleanly, so a crash inside the frame callback (a wrong struct layout) is also caught. A
///   graceful failure (no device, missing symbol, start ≠ 0) clears the entry.
@MainActor final class LiveTrackpadForce: TrackpadForceProviding {
    static let probeID = "trackpad.force"
    /// No new device start within this long of a failed one.
    static let retryDelay: TimeInterval = 2

    private var enabled: Bool
    private let makeQuarantine: @Sendable () -> Quarantine?
    private var quarantineLoaded = false
    private var cachedQuarantine: Quarantine?
    private let backend: any ForceDeviceBackend
    /// The path cannot work this session (missing symbols or an unknown layout).
    private var unsupported = false
    /// When the last start failed for a reason that may pass (no device, start error).
    private var lastFailure: TimeInterval?
    private let clock: @MainActor () -> TimeInterval
    private var subscribers: [Int: @MainActor (ForceFrame) -> Void] = [:]
    private var nextSubscriber = 0
    /// Non-nil while the device runs.
    private var relay: FrameRelay?
    /// The quarantine entry is `inflight` and waits for the first touched frame or a clean stop.
    private var pendingOK = false

    var subscriberCount: Int { subscribers.count }
    /// Known once a `start` has resolved the device.
    var deviceFamilyID: Int? { backend.deviceFamilyID }
    var surface: TrackpadSurface? { backend.surface }
    var isRunning: Bool { relay != nil }

    init(enabled: Bool, quarantine: @escaping @Sendable () -> Quarantine?) {
        self.enabled = enabled
        self.makeQuarantine = quarantine
        self.backend = MultitouchForceBackend()
        self.clock = { ProcessInfo.processInfo.systemUptime }
    }

    init(enabled: Bool, quarantine: @escaping @Sendable () -> Quarantine?, backend: any ForceDeviceBackend,
         clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.enabled = enabled
        self.makeQuarantine = quarantine
        self.backend = backend
        self.clock = clock
    }

    /// Created once, on first need: every `Quarantine` instance rewrites the whole file.
    private var quarantine: Quarantine? {
        if !quarantineLoaded {
            quarantineLoaded = true
            cachedQuarantine = makeQuarantine()
        }
        return cachedQuarantine
    }

    var isAvailable: Bool {
        guard enabled, !unsupported, !isBackingOff else { return false }
        return !(quarantine?.isQuarantined(Self.probeID) ?? false)
    }

    private var isBackingOff: Bool {
        guard let lastFailure else { return false }
        return clock() - lastFailure < Self.retryDelay
    }

    func start(_ onFrame: @escaping @MainActor (ForceFrame) -> Void) -> ObservationToken {
        guard isAvailable else { return ObservationToken {} }
        if relay == nil, !startDevice() { return ObservationToken {} }
        nextSubscriber += 1
        let id = nextSubscriber
        subscribers[id] = onFrame
        return ObservationToken { [weak self] in
            onMain { self?.remove(id) }
        }
    }

    /// The "Undocumented sensors" switch. Off stops everything; no framework call happens while off.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            unsupported = false
            lastFailure = nil
        } else {
            stopAll()
        }
    }

    /// Drops every subscriber and stops the device (Quit, sensors off). Old tokens become inert.
    func stopAll() {
        subscribers.removeAll()
        stopDevice()
    }

    // MARK: Device

    private func startDevice() -> Bool {
        let quarantine = self.quarantine
        if quarantine?.isQuarantined(Self.probeID) == true { return false }
        let checked = quarantine?.needsCheck(Self.probeID) ?? false
        if checked { quarantine?.markInflight(Self.probeID) }
        let relay = FrameRelay { [weak self] frames, relay in
            self?.deliver(frames, from: relay)
        }
        let result = backend.start { relay.push($0) }
        guard result == .started else {
            relay.close()
            if checked { quarantine?.reset(Self.probeID) }
            if result == .unsupported { unsupported = true } else { lastFailure = clock() }
            return false
        }
        lastFailure = nil
        self.relay = relay
        pendingOK = checked
        return true
    }

    private func stopDevice() {
        guard let relay else { return }
        relay.close()
        self.relay = nil
        backend.stop()
        confirmOK()
    }

    private func confirmOK() {
        guard pendingOK else { return }
        pendingOK = false
        quarantine?.markOK(Self.probeID)
    }

    private func remove(_ id: Int) {
        guard subscribers.removeValue(forKey: id) != nil else { return }
        if subscribers.isEmpty { stopDevice() }
    }

    private func deliver(_ frames: [ForceFrame], from source: FrameRelay) {
        for frame in frames {
            guard source === relay else { return }
            if pendingOK, frame.contacts > 0 { confirmOK() }
            for (id, handler) in subscribers.sorted(by: { $0.key < $1.key }) where subscribers[id] != nil {
                handler(frame)
            }
        }
    }
}

/// Carries frames from MultitouchSupport's thread to the main actor: frames queue under a lock,
/// the first one of a batch schedules one main-queue hop, and the hop delivers the whole batch.
/// After `close()` nothing is delivered, even if a hop is already queued.
final class FrameRelay: Sendable {
    /// At most this many frames wait for main (about 0.5 s at 125 Hz); older ones are dropped.
    static let capacity = 64

    private struct State {
        var open = true
        var pending: [ForceFrame] = []
    }

    private let state = Mutex(State())
    private let onDrain: @MainActor @Sendable ([ForceFrame], FrameRelay) -> Void

    init(onDrain: @escaping @MainActor @Sendable ([ForceFrame], FrameRelay) -> Void) {
        self.onDrain = onDrain
    }

    /// Any thread.
    func push(_ frame: ForceFrame) {
        let schedule = state.withLock { s -> Bool in
            guard s.open else { return false }
            let first = s.pending.isEmpty
            s.pending.append(frame)
            if s.pending.count > Self.capacity { s.pending.removeFirst(s.pending.count - Self.capacity) }
            return first
        }
        guard schedule else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.drain() } }
    }

    @MainActor func drain() {
        let frames = state.withLock { s -> [ForceFrame] in
            defer { s.pending = [] }
            return s.open ? s.pending : []
        }
        if !frames.isEmpty { onDrain(frames, self) }
    }

    func close() {
        state.withLock { $0 = State(open: false, pending: []) }
    }
}
