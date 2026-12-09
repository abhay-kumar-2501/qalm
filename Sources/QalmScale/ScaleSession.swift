import AppKit
import Observation
import QalmCore
import SwiftUI

/// Grams or ounces (`scale.unit`).
public enum ScaleUnit: String, Codable, Sendable, CaseIterable, Equatable {
    case grams = "g", ounces = "oz"

    public static let gramsPerOunce = 28.349523125

    public var title: String { self == .grams ? "Grams" : "Ounces" }

    /// `123 g` or `4.3 oz`; never negative.
    public func format(_ grams: Double) -> String {
        let grams = max(0, grams)
        switch self {
        case .grams: return "\(Int(grams.rounded())) g"
        case .ounces: return String(format: "%.1f oz", grams / Self.gramsPerOunce)
        }
    }
}

/// One weighing session, opened and closed with the panel: it owns the force subscription (the
/// device runs only while the panel is open), the engine and what the panel shows.
///
/// - The stream starts in `open()` and stops in `close()`; a closed panel holds no subscription.
/// - 3 minutes without contact pauses the stream; Tare, Calibrate or a click resumes it.
/// - Frames are reduced to one reading each and never stored; the panel redraws at most 30 Hz.
/// - A calibration saved or reset anywhere (Settings, the sheet) reaches an open session at once.
/// - Each lock gives one haptic and one VoiceOver announcement.
@MainActor @Observable public final class ScaleSession {
    /// Why there is no number at all.
    public enum Availability: Sendable, Equatable {
        case ok
        /// Sensors or undocumented sensors are switched off in Settings.
        case sensorsOff
        /// No force device, a failed start, or a path that reports no grams. The next `open()`
        /// tries again (the force path itself backs off for a moment after a failure).
        case unavailable
    }

    public static let idleTimeout: TimeInterval = 180
    public static let noFrameHintDelay: TimeInterval = 10
    static let publishInterval: TimeInterval = 1.0 / 30
    /// Ready this long with the coins off (steady) before the return-to-zero check reads the raw step.
    static let returnCheckDelay: TimeInterval = 1.0

    public private(set) var reading: ScaleReading = .idle
    public private(set) var isOpen = false
    public private(set) var isPaused = false
    public private(set) var availability: Availability = .ok
    /// No frame within 10 s of opening.
    public private(set) var showsNoTouchHint = false
    public private(set) var record: CalibrationRecord?
    /// The calibration sheet, while it is up.
    public var calibration: CalibrationFlow? {
        didSet { applyEngineModel() }
    }
    public var unit: ScaleUnit {
        didSet { if unit != oldValue { settings.set(ScaleSettings.unit, unit) } }
    }

    @ObservationIgnored private let force: any TrackpadForceProviding
    @ObservationIgnored private let settings: any SettingsStoring
    @ObservationIgnored private let scheduler: any OneShotScheduling
    @ObservationIgnored private let uptime: @MainActor () -> TimeInterval
    @ObservationIgnored private let haptic: @MainActor () -> Void
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored let store: CalibrationStore
    @ObservationIgnored private var engine = ScaleEngine()
    @ObservationIgnored private var token: ObservationToken?
    @ObservationIgnored private var timer: ObservationToken?
    @ObservationIgnored private var calibrationWatch: ObservationToken?
    @ObservationIgnored private var timerDue: TimeInterval?
    @ObservationIgnored private var openedAt: TimeInterval = 0
    @ObservationIgnored private var sawFrame = false
    @ObservationIgnored private var lastArrival: TimeInterval = 0
    @ObservationIgnored private var lastContactArrival: TimeInterval = 0
    @ObservationIgnored private var lastFrameTime: TimeInterval = 0
    @ObservationIgnored private var lastPublish: TimeInterval = -.infinity
    /// Calibration bookkeeping, in the frames' time base.
    @ObservationIgnored private var zeroArmed = false
    @ObservationIgnored private var lastStage: CalibrationFlow.Stage?
    @ObservationIgnored private var stageSince: TimeInterval = 0
    @ObservationIgnored private var pendingCapture: (raw: Double, time: TimeInterval)?

    /// How many force subscriptions this session holds (0 or 1).
    public var subscriptionCount: Int { token == nil ? 0 : 1 }
    public var isCalibrated: Bool { record != nil }
    /// Raw step to grams for this Mac: the saved calibration, or raw ≈ grams capped at 300 g.
    public var model: ScaleModel { record?.model ?? .uncalibrated }

    init(force: any TrackpadForceProviding, settings: any SettingsStoring,
                scheduler: any OneShotScheduling = RunLoopScheduler(),
                uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                haptic: @escaping @MainActor () -> Void = {},
                announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() },
                now: @escaping @MainActor () -> Date = { Date() },
                model: String = CalibrationStore.hardwareModel()) {
        self.force = force
        self.settings = settings
        self.scheduler = scheduler
        self.uptime = uptime
        self.haptic = haptic
        self.announce = announce
        self.now = now
        self.store = CalibrationStore(settings: settings, force: force, model: model)
        self.unit = settings.get(ScaleSettings.unit)
        ScaleSettings.removeRetiredKeys(from: settings)
        store.cleanUp()
    }

    // MARK: Lifecycle

    /// Panel appeared: start the device, unless a setting or the Mac rules it out.
    public func open() {
        guard !isOpen else { return }
        isOpen = true
        unit = settings.get(ScaleSettings.unit)
        openedAt = uptime()
        sawFrame = false
        showsNoTouchHint = false
        if !settings.get(SettingKey<Bool>.featureEnabled(.sensors)) || !settings.get(.sensorsUndocumented) {
            availability = .sensorsOff
        } else if !force.isAvailable {
            availability = .unavailable
        } else {
            availability = .ok
            startStream()
        }
        loadCalibration()
        calibrationWatch = settings.observe(ScaleSettings.calibrations) { [weak self] _ in self?.loadCalibration() }
        armTimer()
    }

    /// Panel closed, screen locked or feature stopped: stop the device.
    public func close() {
        guard isOpen else { return }
        isOpen = false
        isPaused = false
        stopStream()
        cancelTimer()
        calibrationWatch?.cancel()
        calibrationWatch = nil
        engine.reset()
        reading = .idle
        calibration = nil
        showsNoTouchHint = false
    }

    /// "Paused to save power. Click to resume."
    public func resume() {
        guard isOpen, isPaused else { return }
        isPaused = false
        startStream()
        armTimer()
    }

    private func startStream() {
        guard token == nil else { return }
        engine.reset()
        reading = .idle
        lastPublish = -.infinity
        let start = uptime()
        lastArrival = start
        lastContactArrival = start
        token = force.start { [weak self] frame in self?.handle(frame) }
        // A failed start reports itself unavailable: for the session when the path is unsupported,
        // for a moment when there was no device or the start failed (the next open retries).
        if !force.isAvailable {
            stopStream()
            availability = .unavailable
        }
    }

    private func stopStream() {
        token?.cancel()
        token = nil
    }

    /// The stored record, if usable; the engine's model follows it live.
    private func loadCalibration() {
        record = store.record
        applyEngineModel()
        if isOpen {                      // a locked value follows the new model at once
            var next = engine.reading
            if calibration == nil { next.raw = nil }
            if next != reading { reading = next }
        }
    }

    /// While a calibration is running, only the raw ceiling judges "too heavy": an older calibration's limit must
    /// not stop a new, heavier one. Otherwise the saved model (or the uncalibrated one) applies.
    private func applyEngineModel() {
        let wanted = calibration?.stage == nil ? model : .calibrating
        if engine.model != wanted { engine.model = wanted }
    }

    // MARK: Frames

    func handle(_ frame: ForceFrame) {
        guard isOpen, !isPaused, availability == .ok else { return }
        guard let raw = frame.grams else {
            // A path without grams cannot weigh.
            availability = .unavailable
            stopStream()
            reading = .idle
            return
        }
        let arrival = uptime()
        lastArrival = arrival
        lastFrameTime = frame.timestamp
        if frame.contacts > 0 { lastContactArrival = arrival }
        if !sawFrame {
            sawFrame = true
            showsNoTouchHint = false
            if force.deviceFamilyID != nil { loadCalibration() }   // the device is resolved now
        }
        let before = Snapshot(engine)
        engine.ingest(raw: raw, contacts: frame.contacts, time: frame.timestamp, ids: frame.touches.map(\.id))
        afterStep(before: before, time: frame.timestamp)
        armTimer()
    }

    /// What the engine looked like before a step, to see what the step changed.
    private struct Snapshot {
        let kind: Int
        let locks: Int
        let anchorLost: Int
        init(_ engine: ScaleEngine) {
            kind = engine.state.kind
            locks = engine.lockCount
            anchorLost = engine.anchorLostCount
        }
    }

    private func afterStep(before: Snapshot, time: TimeInterval) {
        let changed = engine.state.kind != before.kind
        let locked = engine.lockCount != before.locks
        if locked {
            haptic()
            if case .locked(let grams) = engine.state {
                announce("\(isCalibrated ? "" : "about ")\(unit.format(grams)), stable")
            }
        }
        driveCalibration(before: before, locked: locked, changed: changed, time: time)
        guard changed || time - lastPublish >= Self.publishInterval else { return }
        lastPublish = time
        var next = engine.reading
        if calibration == nil { next.raw = nil }
        if next != reading { reading = next }
    }

    /// Feeds the calibration screens what the engine just did: the zero, a lock that has lasted
    /// `captureHold`, "too shaky", the return to zero, the timeouts, and a lifted finger (which
    /// starts over). The calibration never waits silently: every wait ends in a message.
    private func driveCalibration(before: Snapshot, locked: Bool, changed: Bool, time: TimeInterval) {
        guard let stage = calibration?.stage else {
            zeroArmed = false
            pendingCapture = nil
            return
        }
        let state = engine.state
        if stage != lastStage {
            lastStage = stage
            stageSince = time
            pendingCapture = nil
        }
        if engine.anchorLostCount != before.anchorLost {
            calibration?.restart()
            return
        }
        if changed {
            switch state {
            case .idle, .lifted:
                calibration?.restart()
                return
            default: break
            }
        }
        // A lock counts once it is still the lock `captureHold` later.
        if locked, let raw = engine.lockedRaw { pendingCapture = (raw, time) }
        if case .locked = state {} else { pendingCapture = nil }
        switch stage {
        case .zero:
            if !zeroArmed {
                // The zero must be taken after Start: begin a fresh touch (the finger may already rest).
                zeroArmed = true
                engine.reset()
                engine.model = .calibrating
                reading = engine.reading
            } else if state == .ready, let since = engine.readySince, time - since >= CalibrationFlow.zeroHold {
                calibration?.zeroSet()
            }
        case .first, .second:
            if state == .tooShaky {
                calibration?.unsteady()
            } else if let pending = pendingCapture, time - pending.time >= CalibrationFlow.captureHold {
                pendingCapture = nil
                calibration?.captured(rawStep: pending.raw)
            } else if time - stageSince >= CalibrationFlow.stepTimeout {
                calibration?.timedOut()
            }
        case .back:
            if state == .tooShaky {
                calibration?.unsteady()
            } else if let pending = pendingCapture, time - pending.time >= CalibrationFlow.captureHold {
                pendingCapture = nil
                calibration?.captured(rawStep: pending.raw)
            } else if state == .ready, let since = engine.readySince, time - since >= Self.returnCheckDelay,
                      let net = engine.netRaw {
                calibration?.returned(rawStep: net)
            }
            if calibration?.stage == .back, time - stageSince >= CalibrationFlow.returnTimeout { calibration?.timedOut() }
        }
        saveCalibrationIfAccepted()
    }

    // MARK: The one timer: frame loss, the no-touch hint and the idle pause

    /// Called on every frame, so it keeps a pending timer that fires no later than needed (it
    /// re-arms itself) instead of making a new one 125 times a second.
    private func armTimer() {
        guard isOpen, !isPaused else {
            cancelTimer()
            return
        }
        var deadlines: [TimeInterval] = []
        if token != nil { deadlines.append(lastContactArrival + Self.idleTimeout) }
        if engine.state.hasContact { deadlines.append(lastArrival + ScaleEngine.frameLoss) }
        if availability == .ok, !sawFrame, !showsNoTouchHint { deadlines.append(openedAt + Self.noFrameHintDelay) }
        guard let due = deadlines.min() else {
            cancelTimer()
            return
        }
        if timer != nil, let timerDue, timerDue <= due { return }
        timer?.cancel()
        timerDue = due
        timer = scheduler.schedule(after: max(0.01, due - uptime())) { [weak self] in
            self?.timer = nil
            self?.timerDue = nil
            self?.timerFired()
        }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        timerDue = nil
    }

    private func timerFired() {
        guard isOpen, !isPaused else { return }
        let current = uptime()
        if availability == .ok, !sawFrame, current - openedAt >= Self.noFrameHintDelay { showsNoTouchHint = true }
        if engine.state.hasContact, current - lastArrival >= ScaleEngine.frameLoss {
            let before = Snapshot(engine)
            let frameTime = lastFrameTime + (current - lastArrival)
            engine.tick(now: frameTime)
            afterStep(before: before, time: frameTime)
        }
        if token != nil, current - lastContactArrival >= Self.idleTimeout {
            isPaused = true
            stopStream()
            engine.reset()
            reading = .idle
            calibration = nil
            return
        }
        armTimer()
    }

    // MARK: User actions

    /// T or Space. Also resumes a paused stream.
    public func tare() {
        guard isOpen else { return }
        if isPaused { resume(); return }
        engine.tare()
        reading = engine.reading
    }

    /// Calibrate…: shows the screens (and resumes a paused stream).
    public func beginCalibration() {
        guard isOpen, availability == .ok else { return }
        if isPaused { resume() }
        calibration = CalibrationFlow()
    }

    public func cancelCalibration() { calibration = nil }

    /// Esc: backs out of calibration when it is up (returns true, saved calibration untouched);
    /// otherwise the panel closes.
    public func escape() -> Bool {
        guard calibration != nil else { return false }
        calibration = nil
        return true
    }

    /// An accepted result is stored as soon as it is computed and applies to the open panel at once.
    private func saveCalibrationIfAccepted() {
        guard let flow = calibration, let record = flow.record(date: now()) else { return }
        store.save(record)
        loadCalibration()
    }

    public func resetCalibration() {
        store.reset()
        loadCalibration()
    }

    /// The reading as shown: `≈ 52 g` until calibrated, `Over 150 g` out of range, `—` without one.
    public var numberText: String {
        if case .over(let limit) = reading.state { return "Over \(unit.format(limit))" }
        guard let grams = reading.grams else { return "—" }
        return (isCalibrated ? "" : "≈ ") + unit.format(grams)
    }

    /// `≈ 52 g`, for ⌘C.
    public var copyText: String? { reading.grams == nil ? nil : numberText }
}
