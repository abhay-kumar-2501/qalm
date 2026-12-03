import AppKit
import Observation
import QalmCore

/// Settings of the scale (spec 9.5, 9.3).
enum ScaleSettings {
    static let calibration = SettingKey<ScaleCalibration?>("scale.calibration", default: nil)
    static let unit = SettingKey<ScaleUnit>("scale.unit", default: .grams)
    /// The over-range limit in raw grams. 300 until the day-1 spike measures saturation.
    static let maxRaw = SettingKey<Double>("scale.maxRaw", default: ScaleConfig().maxRaw)
    /// Logged readings (D8), newest last, at most `ScaleSession.historyLimit`. Written only on the
    /// user's Log, Rename, Delete and Clear.
    static let history = SettingKey<[ScaleText.LogEntry]>("scale.history", default: [])
}

/// Which engine feeds the panel (9.1).
public enum ScaleMode: Sendable, Equatable {
    /// `context.force`: contact frames, grams after calibration.
    case contactForce
    /// `pressureChange(with:)` in the panel: relative unless the user calibrated it.
    case pressureEvent

    public var engine: ScaleEngine { self == .contactForce ? .contactForce : .pressureEvent }
}

/// One weighing session: owns the force subscription, the processor and everything the panel
/// shows. It exists to be opened and closed with the panel (9.4):
///
/// - the stream starts in `open()` and stops in `close()`, so a closed panel holds no
///   subscription (Diagnostics shows zero force subscribers);
/// - 3 minutes without contact pauses the stream until `resume()`;
/// - frames are reduced to one number each, never stored beyond the processor's 0.6 s window and
///   never leave the process. The latest frame's contacts are kept only to draw that frame, and
///   up to 8 s of the filtered net value (`trace`) only for the on-screen trace, in memory.
@MainActor @Observable public final class ScaleSession {
    public static let idleTimeout: TimeInterval = 180
    /// A frame stream that goes quiet for this long means the finger has left.
    public static let frameLossTimeout: TimeInterval = 0.5
    /// The panel redraws at most this often; the processor still sees every frame.
    static let publishInterval: TimeInterval = 1.0 / 30
    /// `trace` holds at most this many published values: 8 s at 30 Hz.
    public static let traceCapacity = 240
    /// `stable` must hold this long before the reading is locked into `lastStable`.
    public static let lockHold: TimeInterval = 1.0
    /// `log` keeps at most this many entries; the oldest are dropped.
    public static let historyLimit = 200

    public enum Trend: Sendable, Equatable { case rising, falling, steady }

    // What the panel shows.
    public private(set) var reading: ScaleReading = .empty
    public private(set) var mode: ScaleMode = .contactForce
    public private(set) var isOpen = false
    public private(set) var isPaused = false
    public private(set) var pointerOutside = false
    public private(set) var trend: Trend = .steady
    public private(set) var frameRate: Double?
    public private(set) var usesGramsFromSensor = true
    public var held: Double?
    public private(set) var log: [ScaleText.LogEntry] = []
    public private(set) var calibration: ScaleCalibration?
    /// The latest published frame's touching contacts (D4): only the current frame, cleared on
    /// lift, pause and close. Never stored beyond that.
    public private(set) var contacts: [ScaleContact] = []
    /// Pressure-weighted mean position of `contacts`, normalised; nil without contacts.
    public private(set) var centerOfPressure: CGPoint?
    /// The force device's sensing surface, once the force path reports it.
    public private(set) var surface: TrackpadSurface?
    /// Locked after `stable` held for `lockHold` (D5); cleared by tare, close and a calibration change.
    public private(set) var lastStable: ScaleLock?
    /// The last `traceCapacity` published net values (D6), oldest first; NaN marks a gap (no
    /// contact, settling, over range). In memory only; cleared on close, pause and tare.
    public private(set) var trace: [Float] = []
    public var unit: ScaleUnit {
        didSet { if unit != oldValue { settings.set(ScaleSettings.unit, unit) } }
    }

    /// Per-frame counters for the sensor check; the sheet reads them on every published reading.
    @ObservationIgnored public private(set) var sensorCheck = SensorCheck()
    @ObservationIgnored private let force: any TrackpadForceProviding
    @ObservationIgnored private let settings: any SettingsStoring
    @ObservationIgnored private let scheduler: any OneShotScheduling
    @ObservationIgnored private let uptime: @MainActor () -> TimeInterval
    @ObservationIgnored private let haptic: @MainActor () -> Void
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored public let osBuild: String
    @ObservationIgnored private var processor = ScaleProcessor()
    @ObservationIgnored private var token: ObservationToken?
    @ObservationIgnored private var watchdog: ObservationToken?
    @ObservationIgnored private var watchdogDue: TimeInterval?
    @ObservationIgnored private var lastFrameArrival: TimeInterval = 0
    @ObservationIgnored private var lastContactArrival: TimeInterval = 0
    @ObservationIgnored private var lastFrameTime: TimeInterval = 0
    @ObservationIgnored private var lastPublish: TimeInterval = -.infinity
    @ObservationIgnored private var trendAnchor: (time: TimeInterval, net: Double)?
    @ObservationIgnored private var rateAnchor: (time: TimeInterval, frames: Int)?
    @ObservationIgnored private var wasStable = false
    @ObservationIgnored private var pendingTouches: [ForceContact] = []
    @ObservationIgnored private var stableSince: TimeInterval?
    @ObservationIgnored private var stableSum = 0.0
    @ObservationIgnored private var stableCount = 0
    @ObservationIgnored private var lockedThisStable = false

    /// How many force subscriptions this session holds (0 or 1); a test and Diagnostics read it.
    public var subscriptionCount: Int { token == nil ? 0 : 1 }

    public init(force: any TrackpadForceProviding, settings: any SettingsStoring,
                scheduler: any OneShotScheduling = RunLoopScheduler(),
                uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                haptic: @escaping @MainActor () -> Void = {},
                now: @escaping @MainActor () -> Date = { Date() },
                osBuild: String = ScaleSession.currentOSBuild()) {
        self.force = force
        self.settings = settings
        self.scheduler = scheduler
        self.uptime = uptime
        self.haptic = haptic
        self.now = now
        self.osBuild = osBuild
        self.unit = settings.get(ScaleSettings.unit)
        self.calibration = settings.get(ScaleSettings.calibration)
        self.log = Self.capped(settings.get(ScaleSettings.history))
    }

    /// The OS build string, for example `25F84`, from `kern.osversion`.
    public nonisolated static func currentOSBuild() -> String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return "unknown" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Lifecycle

    /// Starts the stream (panel appeared).
    public func open() {
        guard !isOpen else { return }
        isOpen = true
        isPaused = false
        mode = force.isAvailable ? .contactForce : .pressureEvent
        calibration = settings.get(ScaleSettings.calibration)
        log = Self.capped(settings.get(ScaleSettings.history))     // Settings may have cleared it
        surface = force.surface
        configureProcessor()
        resetDisplay()
        sensorCheck = SensorCheck()
        let start = uptime()
        lastFrameArrival = start
        lastContactArrival = start
        startStream()
        armWatchdog()
    }

    /// Stops the stream (panel closed, screen locked, panel unloaded).
    public func close() {
        guard isOpen else { return }
        isOpen = false
        stopStream()
        watchdog?.cancel()
        watchdog = nil
        watchdogDue = nil
        resetDisplay()
    }

    /// "Paused. Touch to resume": a click restarts the stream.
    public func resume() {
        guard isOpen, isPaused else { return }
        isPaused = false
        let start = uptime()
        lastFrameArrival = start
        lastContactArrival = start
        processor.reset()
        resetDisplay()
        startStream()
        armWatchdog()
    }

    private func startStream() {
        guard mode == .contactForce, token == nil else { return }
        let started = force.start { [weak self] frame in self?.handle(frame) }
        // A start that failed (no device, a missing symbol, MTDeviceStart refused) turns the path
        // unavailable. Say so instead of waiting forever on a stream that never delivers.
        guard force.isAvailable else {
            started.cancel()
            mode = .pressureEvent
            configureProcessor()
            return
        }
        token = started
    }

    private func stopStream() {
        token?.cancel()
        token = nil
    }

    private func configureProcessor() {
        var config = ScaleConfig()
        switch mode {
        case .contactForce:
            config.maxRaw = max(10, settings.get(ScaleSettings.maxRaw))
        case .pressureEvent:
            config.maxRaw = .infinity          // a 0...3 relative value cannot be "over" anything
        }
        if let calibration, calibration.engine == mode.engine { config.gain = calibration.gain }
        processor = ScaleProcessor(config: config)
    }

    private func resetDisplay() {
        processor.reset()
        reading = .empty
        held = nil
        trend = .steady
        trendAnchor = nil
        rateAnchor = nil
        frameRate = nil
        wasStable = false
        lastPublish = -.infinity
        clearContacts()
        trace.removeAll()
        lastStable = nil
        resetLock()
    }

    private func clearContacts() {
        pendingTouches = []
        if !contacts.isEmpty { contacts = [] }
        if centerOfPressure != nil { centerOfPressure = nil }
    }

    private func resetLock() {
        stableSince = nil
        stableSum = 0
        stableCount = 0
        lockedThisStable = false
    }

    // MARK: Frames

    func handle(_ frame: ForceFrame) {
        guard isOpen, !isPaused else { return }
        let hasGrams = frame.grams != nil
        if usesGramsFromSensor != hasGrams { usesGramsFromSensor = hasGrams }
        // A path that reports only a normalised value is a relative meter; scale it to 0...100.
        let raw = frame.grams ?? frame.normalized * 100
        sensorCheck.record(time: frame.timestamp, raw: raw, contacts: frame.contacts, hasGrams: hasGrams)
        if surface != force.surface { surface = force.surface }
        pendingTouches = frame.contacts > 0 ? frame.touches : []
        ingest(ScaleSample(time: frame.timestamp, raw: raw, contacts: frame.contacts))
    }

    /// `pressureChange(with:)` on the fallback engine: stage and pressure as one 0...3 value (9.1).
    public func ingestPressure(stage: Int, pressure: Double) {
        guard isOpen, !isPaused, mode == .pressureEvent else { return }
        let value = min(3, max(0, Double(max(stage, 0)) + pressure))
        ingest(ScaleSample(time: uptime(), raw: value, contacts: 1))
    }

    private func ingest(_ sample: ScaleSample) {
        let arrival = uptime()
        lastFrameArrival = arrival
        lastFrameTime = sample.time
        if sample.contacts > 0 { lastContactArrival = arrival }
        let result = processor.ingest(sample)
        updateRate(sample.time)
        let enteredStable = result.isStable && !wasStable
        wasStable = result.isStable
        if enteredStable { haptic() }
        trackLock(result)
        let phaseChanged = result.phase != reading.phase
        guard phaseChanged || sample.time - lastPublish >= Self.publishInterval else { return }
        lastPublish = sample.time
        updateTrend(result)
        reading = result
        publishContacts(result)
        appendTrace(result)
        armWatchdog()
    }

    /// D5: the mean net over the first second of each stable stretch becomes `lastStable`.
    private func trackLock(_ result: ScaleReading) {
        guard result.phase == .stable else {
            resetLock()
            return
        }
        if stableSince == nil { stableSince = result.time }
        stableSum += result.net
        stableCount += 1
        guard !lockedThisStable, let since = stableSince, result.time - since >= Self.lockHold,
              !isRelative else { return }
        lockedThisStable = true
        let grams = max(0, stableSum / Double(stableCount))
        lastStable = ScaleLock(grams: grams, plusMinus: ScaleAccuracy.plusMinus(grams: grams, calibration: calibration),
                               noise: result.noise, date: now())
    }

    private func publishContacts(_ result: ScaleReading) {
        guard result.contacts > 0, !pendingTouches.isEmpty else {
            clearContacts()
            return
        }
        let current = pendingTouches.map(ScaleContact.init)
        if current != contacts { contacts = current }
        let center = ScaleContactMath.centerOfPressure(current)
        if center != centerOfPressure { centerOfPressure = center }
    }

    private func appendTrace(_ result: ScaleReading) {
        switch result.phase {
        case .tared, .weighing, .stable:
            trace.append(Float(result.net))
        case .noContact, .settling, .overRange:
            // A gap: one NaN per stretch, and never a leading one.
            guard let last = trace.last, !last.isNaN else { return }
            trace.append(.nan)
        }
        if trace.count > Self.traceCapacity { trace.removeFirst(trace.count - Self.traceCapacity) }
    }

    private func updateRate(_ time: TimeInterval) {
        guard let anchor = rateAnchor else {
            rateAnchor = (time, 0)
            return
        }
        let frames = anchor.frames + 1
        rateAnchor = (anchor.time, frames)
        if time - anchor.time >= 1 {
            frameRate = Double(frames) / (time - anchor.time)
            rateAnchor = (time, 0)
        }
    }

    private func updateTrend(_ result: ScaleReading) {
        guard result.phase == .weighing || result.phase == .stable else {
            trend = .steady
            trendAnchor = nil
            return
        }
        guard let anchor = trendAnchor else {
            trendAnchor = (result.time, result.net)
            return
        }
        guard result.time - anchor.time >= 0.5 else { return }
        let change = result.net - anchor.net
        let epsilon = max(0.3, 0.01 * abs(result.net))
        trend = change > epsilon ? .rising : change < -epsilon ? .falling : .steady
        trendAnchor = (result.time, result.net)
    }

    // MARK: Watchdog (the only timer, and only while the panel is open)

    private func armWatchdog() {
        guard isOpen, !isPaused else { return }
        let current = uptime()
        var deadline = lastContactArrival + Self.idleTimeout
        if reading.contacts > 0 || processor.phase != .noContact {
            deadline = min(deadline, lastFrameArrival + Self.frameLossTimeout)
        }
        // A pending timer that fires no later than this deadline will re-arm itself.
        if watchdog != nil, let due = watchdogDue, due <= deadline { return }
        watchdog?.cancel()
        watchdogDue = deadline
        watchdog = scheduler.schedule(after: max(0.05, deadline - current)) { [weak self] in
            self?.watchdog = nil
            self?.watchdogDue = nil
            self?.watchdogFired()
        }
    }

    private func watchdogFired() {
        guard isOpen, !isPaused else { return }
        let current = uptime()
        if current - lastContactArrival >= Self.idleTimeout {
            isPaused = true
            stopStream()
            processor.reset()
            reading = .empty
            held = nil
            clearContacts()
            trace.removeAll()
            resetLock()
            return
        }
        if processor.phase != .noContact, current - lastFrameArrival >= Self.frameLossTimeout {
            // Frames stopped: the finger lifted. Feed the processor a contactless sample.
            reading = processor.ingest(ScaleSample(time: lastFrameTime + Self.frameLossTimeout, raw: 0, contacts: 0))
            wasStable = false
            trend = .steady
            trendAnchor = nil
            clearContacts()
            appendTrace(reading)
            resetLock()
        }
        armWatchdog()
    }

    // MARK: User actions

    /// T or Space.
    public func tare() {
        guard isOpen, !isPaused else { return }
        processor.retare()
        held = nil
        reading = processor.last
        wasStable = false
        trace.removeAll()
        lastStable = nil
        resetLock()
    }

    /// H: freeze the digits, or release them.
    public func toggleHold() {
        if held != nil { held = nil } else if let grams = heroGrams { held = grams }
    }

    /// U: grams, ounces, carats.
    public func toggleUnit() { unit = unit.next }

    /// L: add the reading to the list.
    @discardableResult
    public func logCurrent(name: String? = nil) -> ScaleText.LogEntry? {
        guard let grams = held ?? heroGrams, reading.phase == .stable || held != nil else { return nil }
        let entry = ScaleText.LogEntry(name: name ?? "Item \(log.count + 1)", grams: grams, date: now(),
                                       plusMinus: plusMinus, calibrated: isCalibrated)
        log.append(entry)
        log = Self.capped(log)
        saveLog()
        return entry
    }

    /// The last-stable chip's Log button: logs the locked reading with its ±.
    @discardableResult
    public func logLastStable(name: String? = nil) -> ScaleText.LogEntry? {
        guard let lock = lastStable else { return nil }
        let entry = ScaleText.LogEntry(name: name ?? "Item \(log.count + 1)", grams: lock.grams, date: lock.date,
                                       plusMinus: lock.plusMinus, calibrated: isCalibrated)
        log.append(entry)
        log = Self.capped(log)
        saveLog()
        return entry
    }

    public func rename(_ id: UUID, to name: String) {
        guard let index = log.firstIndex(where: { $0.id == id }), log[index].name != name else { return }
        log[index].name = name
        saveLog()
    }

    /// Removes one logged reading (History, Delete key).
    public func delete(_ id: UUID) {
        guard let index = log.firstIndex(where: { $0.id == id }) else { return }
        log.remove(at: index)
        saveLog()
    }

    public func clearLog() {
        log.removeAll()
        saveLog()
    }

    /// D8: the only writes of `scale.history` are the user's Log, Rename, Delete and Clear.
    private func saveLog() { settings.set(ScaleSettings.history, log) }

    static func capped(_ entries: [ScaleText.LogEntry]) -> [ScaleText.LogEntry] {
        entries.count > historyLimit ? Array(entries.suffix(historyLimit)) : entries
    }

    public func setPointerOutside(_ outside: Bool) {
        if pointerOutside != outside { pointerOutside = outside }
    }

    // MARK: Calibration

    /// Saves a calibration (nil deletes it). A new one is stamped with the force device's family
    /// ID and surface (spec 9.5) when the force path reports them.
    public func applyCalibration(_ calibration: ScaleCalibration?) {
        var calibration = calibration
        if calibration != nil {
            if calibration?.deviceFamilyID == nil { calibration?.deviceFamilyID = force.deviceFamilyID }
            if let surface = force.surface { calibration?.surface = surface.label }
        }
        self.calibration = calibration
        settings.set(ScaleSettings.calibration, calibration)
        lastStable = nil
        let wasRunning = isOpen
        if wasRunning {
            configureProcessor()
            resetDisplay()
        }
    }

    /// The over-range limit in raw grams (`scale.maxRaw`), for the inspector.
    public var maxRawLimit: Double { settings.get(ScaleSettings.maxRaw) }

    /// A calibration for the active engine is in use.
    public var isCalibrated: Bool { calibration.map { $0.engine == mode.engine } ?? false }

    public var needsRecheck: Bool { calibration?.needsRecheck(currentBuild: osBuild) ?? false }

    /// Net raw force right now (filtered minus tare, before gain) if the reading is stable; the
    /// calibration and check flows read it.
    public var stableRawNet: Double? {
        guard reading.phase == .stable, let tare = reading.tare else { return nil }
        return reading.filtered - tare
    }

    // MARK: Derived display values

    /// True when readings are in arbitrary units: no calibration for the active engine, or a
    /// sensor path that reports only a normalised value (9.1).
    public var isRelative: Bool {
        if let calibration, calibration.engine == mode.engine { return false }
        return mode == .pressureEvent || !usesGramsFromSensor
    }

    /// Why the panel is in relative mode, shown in its caption.
    public var relativeCaption: String? {
        guard isRelative else { return nil }
        if mode == .pressureEvent {
            return settings.get(.sensorsUndocumented)
                ? "Relative only. The force stream is not available (a macOS update may have changed it)."
                : "Relative only. Weighing needs undocumented sensors."
        }
        return "Relative only. This sensor path reports no grams; calibrate with a known mass."
    }

    /// Grams for the hero digits, or nil when there is nothing to show.
    public var heroGrams: Double? {
        if let held { return held }
        switch reading.phase {
        case .noContact, .overRange: return nil
        case .settling: return awaitingTare ? nil : reading.filtered
        case .tared: return 0
        case .weighing, .stable: return max(0, reading.net)
        }
    }

    /// 0...1 level for the relative bar.
    public var relativeLevel: Double {
        guard reading.phase != .noContact else { return 0 }
        let full: Double = mode == .pressureEvent ? 3 : 100
        return min(1, max(0, reading.filtered / full))
    }

    public var plusMinus: Double? {
        guard !isRelative, let grams = heroGrams else { return nil }
        return ScaleAccuracy.plusMinus(grams: grams, calibration: calibration)
    }

    /// `23.4 g`, for ⌘C.
    public var copyText: String? {
        guard !isRelative, let grams = heroGrams else { return nil }
        return ScaleText.reading(grams: grams, unit: unit)
    }

    public var limitsNote: String { ScaleLimits.summary }

    // MARK: Guidance (what to do when there is no reading)

    /// The finger left the pad after contact: there is no reading and the old zero is gone. Shown
    /// as "Lift-off detected", never as 0 g.
    public var liftOffDetected: Bool {
        isOpen && !isPaused && mode == .contactForce && reading.phase == .noContact && processor.needsTare
    }

    /// The finger is back after a lift-off: the item may already be on the pad, so the zero waits
    /// for Tare instead of silently swallowing the item.
    public var awaitingTare: Bool {
        isOpen && !isPaused && mode == .contactForce && reading.phase == .settling && processor.needsTare
    }

    public static let restGuidance =
        "Rest one finger on the trackpad, press Tare, then place the item while keeping your finger on it."
    public static let liftOffGuidance =
        "The trackpad only weighs while a finger touches it. Put one finger back, press Tare, then place the item while keeping your finger on it."
    public static let tareGuidance =
        "Press Tare (Space) with only your finger on the trackpad, then place the item while keeping your finger on it."

    /// Why weighing is impossible right now, in plain words; nil while the force stream is in use.
    public var unavailableMessage: String? {
        guard mode == .pressureEvent else { return nil }
        return settings.get(.sensorsUndocumented)
            ? "Weighing isn't available: qalm can't read the trackpad's force sensor on this Mac right now. Clicks on the pad drawing show relative pressure only, not weight."
            : "Weighing needs undocumented sensors. Turn them on in Settings > Sensors, then open the scale again."
    }

    /// A short title and a sentence for the hero and the tape whenever there is no number to show;
    /// nil while a reading (or the relative meter) is shown.
    public var guidance: (title: String, text: String)? {
        guard isOpen, !isPaused else { return nil }
        if let message = unavailableMessage {
            return reading.phase == .noContact ? ("Weighing unavailable", message) : nil
        }
        if reading.phase == .overRange { return ("Over range", "Too heavy for the trackpad. Remove some weight.") }
        if liftOffDetected { return ("Lift-off detected", Self.liftOffGuidance) }
        if awaitingTare { return ("Press Tare", Self.tareGuidance) }
        if reading.phase == .noContact { return ("No finger on the trackpad", Self.restGuidance) }
        return nil
    }
}
