import AppKit
import Observation
import QalmCore

/// Settings of the scale (spec 9.5, 9.3).
enum ScaleSettings {
    static let calibration = SettingKey<ScaleCalibration?>("scale.calibration", default: nil)
    static let unit = SettingKey<ScaleUnit>("scale.unit", default: .grams)
    /// The over-range limit in raw grams. 300 until the day-1 spike measures saturation.
    static let maxRaw = SettingKey<Double>("scale.maxRaw", default: ScaleConfig().maxRaw)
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
///   never leave the process.
@MainActor @Observable public final class ScaleSession {
    public static let idleTimeout: TimeInterval = 180
    /// A frame stream that goes quiet for this long means the finger has left.
    public static let frameLossTimeout: TimeInterval = 0.5
    /// The panel redraws at most this often; the processor still sees every frame.
    static let publishInterval: TimeInterval = 1.0 / 30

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
        token = force.start { [weak self] frame in self?.handle(frame) }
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
    }

    // MARK: Frames

    func handle(_ frame: ForceFrame) {
        guard isOpen, !isPaused else { return }
        let hasGrams = frame.grams != nil
        if usesGramsFromSensor != hasGrams { usesGramsFromSensor = hasGrams }
        // A path that reports only a normalised value is a relative meter; scale it to 0...100.
        let raw = frame.grams ?? frame.normalized * 100
        sensorCheck.record(time: frame.timestamp, raw: raw, contacts: frame.contacts, hasGrams: hasGrams)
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
        let phaseChanged = result.phase != reading.phase
        guard phaseChanged || sample.time - lastPublish >= Self.publishInterval else { return }
        lastPublish = sample.time
        updateTrend(result)
        reading = result
        armWatchdog()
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
            return
        }
        if processor.phase != .noContact, current - lastFrameArrival >= Self.frameLossTimeout {
            // Frames stopped: the finger lifted. Feed the processor a contactless sample.
            reading = processor.ingest(ScaleSample(time: lastFrameTime + Self.frameLossTimeout, raw: 0, contacts: 0))
            wasStable = false
            trend = .steady
            trendAnchor = nil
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
    }

    /// H: freeze the digits, or release them.
    public func toggleHold() {
        if held != nil { held = nil } else if let grams = heroGrams { held = grams }
    }

    /// U: grams or ounces.
    public func toggleUnit() { unit = unit.next }

    /// L: add the reading to the list.
    @discardableResult
    public func logCurrent(name: String? = nil) -> ScaleText.LogEntry? {
        guard let grams = held ?? heroGrams, reading.phase == .stable || held != nil else { return nil }
        let entry = ScaleText.LogEntry(name: name ?? "Item \(log.count + 1)", grams: grams, date: now())
        log.append(entry)
        return entry
    }

    public func rename(_ id: UUID, to name: String) {
        guard let index = log.firstIndex(where: { $0.id == id }) else { return }
        log[index].name = name
    }

    public func clearLog() { log.removeAll() }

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
        let wasRunning = isOpen
        if wasRunning {
            configureProcessor()
            resetDisplay()
        }
    }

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
        case .settling: return reading.filtered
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
}
