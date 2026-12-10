import CoreGraphics
import Foundation
import AppKit
import IOKit
import QalmCore
import Synchronization

/// Decides which brightness samples are a change the user made (brightness keys, Control Center)
/// rather than noise or auto-brightness drifting with the room. Pure, so it is unit-tested.
///
/// - The first sample is the current state, never a change (no echo at launch).
/// - A burst starts only for a key-like step within `window` seconds: the slider moving by at
///   least `keyStep` (3/4 of one 1/16 key step), or the luminance moving by at least
///   `relativeKeyStep` of itself (one 1/16 step at the top of the range is about 13 %). The slider
///   reports the animated level, so a key step arrives as a ramp spread over several samples;
///   measured auto-brightness moves the slider about 0.002 per 0.2 s, and even a fast 2.5 %/s
///   ramp stays under `keyStep` per window. A fine ⌥⇧ step (1/64) alone is not reported.
/// - During a burst (until `burst` seconds after the last change) every change larger than the
///   noise floor is reported, so the readout follows the ramp to its final value.
struct BrightnessChangeDetector: Sendable, Equatable {
    static let keyStep = 0.045
    static let relativeKeyStep = 0.11
    static let sliderEpsilon = 0.002
    static let nitsEpsilon = 0.5
    static let burst: TimeInterval = 1.5
    /// Covers one idle tick (1 s) plus a 0.2 s burst tick, so a step caught on the first burst
    /// tick is compared with the last idle sample.
    static let window: TimeInterval = 1.2

    private var lastNits: Double?
    private var lastSlider: Double?
    /// When `lastSlider` was read. An idle tick (no slider read) carries it only while it is
    /// within `window`: an older slider says nothing about the state just before a change, and
    /// comparing with it would turn silent auto-brightness drift into a "key press".
    private var lastSliderAt: TimeInterval = -.infinity
    /// The last values reported: during a burst a slow tail that moves under the noise floor per
    /// sample (the 30 Hz cadence) is still reported once it adds up, so the final value shows.
    private var reportedNits: Double?
    private var reportedSlider: Double?
    /// The last report only caught up with a sub-noise tail: it extends no burst, so a room
    /// drifting after a key press never keeps the fast cadence (or the readout) alive.
    private(set) var lastReportWasTail = false
    private var recent: [Recent] = []
    private var burstUntil: TimeInterval = -.infinity

    private struct Recent: Sendable, Equatable {
        let time: TimeInterval
        let nits: Double
        let slider: Double?
    }

    /// True once a first sample (the current state) was taken.
    var hasBaseline: Bool { lastNits != nil }

    /// True when the luminance moved past the noise floor since the last sample.
    func nitsMoved(_ nits: Double) -> Bool {
        guard let lastNits else { return true }
        return abs(nits - lastNits) >= Self.nitsEpsilon
    }

    /// True when the slider moved past the noise floor since it was last read.
    func sliderMoved(_ slider: Double) -> Bool {
        guard let lastSlider else { return false }
        return abs(slider - lastSlider) >= Self.sliderEpsilon
    }

    /// Feeds one sample (`slider` 0...1, nil when it was not read or is unavailable); returns
    /// true when it should be reported.
    mutating func ingest(nits: Double, slider: Double?, at time: TimeInterval) -> Bool {
        let window = recent.filter { time - $0.time <= Self.window }
        // An idle tick reads only the luminance: when it did not move, the slider did not either.
        let still = lastNits.map { abs(nits - $0) < Self.nitsEpsilon } ?? false
        defer {
            lastNits = nits
            let carried = still && time - lastSliderAt <= Self.window ? lastSlider : nil
            if let slider {
                lastSlider = slider
                lastSliderAt = time
            }
            recent = window + [Recent(time: time, nits: nits, slider: slider ?? carried)]
        }
        guard let previousNits = lastNits else { return false }   // the current state
        let nitsDelta = abs(nits - previousNits)
        let sliderDelta = slider.flatMap { new in lastSlider.map { abs(new - $0) } }
        let sliderSpan = slider.map { s in window.compactMap(\.slider).map { abs(s - $0) }.max() ?? 0 } ?? 0
        let nitsSpan = window.map { abs(nits - $0.nits) / max(nits, $0.nits, 1) }.max() ?? 0
        let bigEnough = window.contains { abs(nits - $0.nits) >= Self.nitsEpsilon * 4 }
        // With the slider in hand it decides (the luminance curve makes slow ramps look steep at
        // low levels); the luminance decides only when no slider was read in the window.
        let haveSlider = slider != nil && window.contains { $0.slider != nil }
        let keyLike = haveSlider ? sliderSpan >= Self.keyStep : nitsSpan >= Self.relativeKeyStep && bigEnough
        let moved = nitsDelta >= Self.nitsEpsilon || (sliderDelta ?? 0) >= Self.sliderEpsilon
        let sinceReport = reportedNits.map { abs(nits - $0) >= Self.nitsEpsilon } == true
            || zip2(slider, reportedSlider).map { abs($0 - $1) >= Self.sliderEpsilon } == true
        lastReportWasTail = false
        if moved, keyLike {   // a settled sample never starts a burst by itself
            return report(nits: nits, slider: slider, at: time, extends: true)
        }
        if moved || sinceReport, time <= burstUntil {
            lastReportWasTail = !moved
            return report(nits: nits, slider: slider, at: time, extends: moved)
        }
        return false
    }

    private mutating func report(nits: Double, slider: Double?, at time: TimeInterval, extends: Bool) -> Bool {
        if extends { burstUntil = time + Self.burst }
        reportedNits = nits
        if let slider { reportedSlider = slider }
        return true
    }

    private func zip2(_ a: Double?, _ b: Double?) -> (Double, Double)? {
        guard let a, let b else { return nil }
        return (a, b)
    }
}

/// Whether the watch should be sampling at all, how often, plus the detector it feeds. Pure, so
/// it is unit-tested with an injected clock. The watch is pointless while the screens are asleep,
/// the system is asleep, the screen is locked, the user's session is switched out or the screen
/// saver runs; it resumes with a fresh detector and stays quiet for `settle` seconds (the panel
/// re-adapts after wake, never a key press). Starting is a resume too (`starting`): the gates are
/// seeded from the system, never assumed open, and the first reads settle.
///
/// Cadence: idle, one luminance read (about 30 µs) per `idleInterval`; once the luminance or the
/// slider moves (or the system says the brightness changed), `burstInterval` with slider reads
/// until `burstHold` seconds after the last move, so the detector can tell a key from the room;
/// once it reports a change, `liveInterval` (30 Hz) until `liveHold` seconds after the last
/// reported change, so the readout tracks every step of a held key and lands on the final value.
/// Nothing faster than the idle read runs unless something moved.
struct BrightnessWatchState: Sendable, Equatable {
    enum Event: Sendable, Equatable {
        case screensSlept, screensWoke, systemSlept, systemWoke, locked, unlocked
        case sessionResigned, sessionActivated, screenSaverStarted, screenSaverStopped

        /// The user is back (or the Mac is): the moment to re-check every gate.
        var isResume: Bool {
            switch self {
            case .screensWoke, .systemWoke, .unlocked, .sessionActivated, .screenSaverStopped: true
            default: false
            }
        }
    }

    /// The gates the system can report right now.
    struct Gates: Sendable, Equatable {
        var screensAsleep: Bool
        var locked: Bool
        var sessionInactive: Bool
    }

    static let idleInterval: TimeInterval = 1.0
    static let burstInterval: TimeInterval = 0.2
    static let burstHold: TimeInterval = 1.0
    static let liveInterval: TimeInterval = 1.0 / 30
    static let liveHold: TimeInterval = 1.0
    static let settle: TimeInterval = 2.0

    private(set) var screensAsleep = false
    private(set) var systemAsleep = false
    private(set) var locked = false
    private(set) var sessionInactive = false
    private(set) var screenSaver = false
    private(set) var detector = BrightnessChangeDetector()
    private var sampledUntil: TimeInterval = -.infinity
    private var liveUntil: TimeInterval = -.infinity
    private var quietUntil: TimeInterval?
    private var resumed = false

    var isActive: Bool { !screensAsleep && !systemAsleep && !locked && !sessionInactive && !screenSaver }

    init() {}

    /// The state a watch starts in: the gates as the system reports them now, and, when active,
    /// a resume (a baseline, then `settle` quiet seconds). A watch started at wake or by a
    /// display change never reports the panel re-adapting, and one started on the lock screen
    /// does not read at all.
    static func starting(screensAsleep: Bool, locked: Bool, sessionInactive: Bool) -> BrightnessWatchState {
        var state = BrightnessWatchState()
        state.screensAsleep = screensAsleep
        state.locked = locked
        state.sessionInactive = sessionInactive
        state.resumed = state.isActive
        return state
    }

    /// Applies an event; returns true when the active state changed. On a resume event, `truth`
    /// (the gates as the system reports them) opens every gate the system says is open, so one
    /// missed or out-of-order "unlocked", "woke" or "session back" notification cannot keep the
    /// watch off until the next lock. Truth never closes a gate: only an event does.
    @discardableResult
    mutating func apply(_ event: Event, truth: Gates? = nil) -> Bool {
        let before = isActive
        switch event {
        case .screensSlept: screensAsleep = true
        case .screensWoke: screensAsleep = false
        case .systemSlept: systemAsleep = true
        case .systemWoke: systemAsleep = false
        case .locked: locked = true
        case .unlocked: locked = false
        case .sessionResigned: sessionInactive = true
        case .sessionActivated: sessionInactive = false
        case .screenSaverStarted: screenSaver = true
        case .screenSaverStopped: screenSaver = false
        }
        if event.isResume, let truth {
            if !truth.screensAsleep { screensAsleep = false }
            if !truth.locked { locked = false }
            if !truth.sessionInactive { sessionInactive = false }
            // None of these arrives while the system sleeps, and an unlock or a session coming
            // back ends the screen saver.
            if event != .screenSaverStopped { systemAsleep = false }
            if event == .unlocked || event == .sessionActivated { screenSaver = false }
        }
        if isActive, !before {   // resume: next sample is a baseline, then settle
            detector = BrightnessChangeDetector()
            resumed = true
            sampledUntil = -.infinity
            liveUntil = -.infinity
        }
        return isActive != before
    }

    /// True when `nits` moved enough to be worth reading the slider (always false while gated).
    func nitsMoved(_ nits: Double) -> Bool { isActive && detector.nitsMoved(nits) }

    /// The timer interval wanted at `time`.
    func interval(at time: TimeInterval) -> TimeInterval {
        if time <= liveUntil { return Self.liveInterval }
        return time <= sampledUntil ? Self.burstInterval : Self.idleInterval
    }

    /// The system said the brightness changed (DisplayServices' notification, where it exists):
    /// look now and keep looking at the burst cadence, as for a move the idle read saw.
    mutating func notified(at time: TimeInterval) {
        guard isActive else { return }
        sampledUntil = max(sampledUntil, time + Self.burstHold)
    }

    /// Whether this tick should read the slider: during a burst, when the luminance moved, or
    /// when there is no luminance to watch.
    func readsSlider(nits: Double?, at time: TimeInterval) -> Bool {
        guard isActive else { return false }
        guard let nits else { return true }
        return time <= sampledUntil || detector.nitsMoved(nits)
    }

    /// Feeds one sample at `time`; false while gated, else the detector's verdict.
    mutating func ingest(nits: Double, slider: Double?, at time: TimeInterval) -> Bool {
        guard isActive else { return false }
        return detector.ingest(nits: nits, slider: slider, at: time)
    }

    /// One watch tick. Without the luminance the nits are estimated from the slider (flagged).
    /// Returns the event `[nits, slider %, estimated 0/1]` to emit, or nil.
    mutating func step(nits measured: Double?, slider: Double?, at time: TimeInterval) -> [Double]? {
        guard isActive else { return nil }
        guard let nits = measured ?? slider.map(DisplayFormat.estimatedNits) else { return nil }
        let moved = detector.nitsMoved(nits) || slider.map(detector.sliderMoved) == true
        if resumed {
            resumed = false
            quietUntil = time + Self.settle
        }
        let report = detector.ingest(nits: nits, slider: slider, at: time)
        let tail = report && detector.lastReportWasTail
        if moved || (report && !tail) { sampledUntil = time + Self.burstHold }
        if let quietUntil, time < quietUntil { return nil }
        guard report else { return nil }
        if !tail { liveUntil = time + Self.liveHold }
        return BrightnessEvent.vector(nits: nits, slider: slider, estimated: measured == nil)
    }
}

/// `display.brightnessEvents`: a cheap change watch on the built-in display's brightness, for
/// the brightness readouts. While (and only while) someone listens it reads the panel's commanded
/// luminance (`IOMFBBrightnessLevel`, one IORegistry property, about 30 µs) once a second; after
/// that (or the slider) moves, five times a second with slider reads for 1 s; once a change is
/// accepted, 30 times a second until 1 s after the last one (`BrightnessWatchState` cadence), so
/// a held key is tracked step by step and the final value always lands. DisplayServices'
/// brightness-change notification (`DisplayServicesRegisterForBrightnessChangeNotifications`,
/// signature read from the framework on macOS 26: display, observer, callback) is used only as a
/// "look now" trigger when it exists: its payload is ignored and the reads decide. Never while
/// the screens or system are asleep, the screen is locked, the session is switched out or the
/// screen saver runs. It emits `[nits, slider %,
/// estimated]` only for a change `BrightnessChangeDetector` accepts. Nothing is sampled on a
/// tier timer (`maxDemand` is `event`). Read-only: no setter is ever looked up.
final class DisplayBrightnessWatchProbe: SensorProbe, @unchecked Sendable {
    static let id = "display.brightnessWatch"
    static let isUndocumented = true
    static let usesPrivateFramework = true
    static let title = "Display brightness changes (framebuffer, DisplayServices)"
    static let metricIDs: [MetricID] = ["display.brightnessEvents"]

    typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    /// A CFNotificationCallback-shaped callback; every argument is ignored.
    typealias ChangeCallback = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?,
                                               UnsafeRawPointer?, UnsafeRawPointer?) -> Void
    typealias RegisterChanges = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, ChangeCallback) -> Int32
    typealias UnregisterChanges = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32

    /// Everything below is touched only on `queue` (the timer) or, for `discover` and `sample`,
    /// on the hub's queue before events start; `lock` guards the shared reader.
    private let queue = DispatchQueue(label: "qalm.sensors.brightnessWatch", qos: .utility)
    private let lock = NSLock()
    private var timer: (any DispatchSourceTimer)?
    private var timerInterval: TimeInterval?
    private var state = BrightnessWatchState()
    private var emitter: (@Sendable ([MetricReading]) -> Void)?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var framebuffer: io_service_t = 0
    private var display: CGDirectDisplayID?
    private var getBrightness: GetBrightness?
    private var registerChanges: RegisterChanges?
    private var unregisterChanges: UnregisterChanges?
    /// The display the change notification is registered for, while it is.
    private var notifiedDisplay: CGDirectDisplayID?
    /// This watch's observer token for DisplayServices (unique, never dereferenced).
    private lazy var observerToken = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
    /// When the last tick ran (a burst of notifications reads at most once per `burstInterval`).
    private var lastTickAt: TimeInterval = -.infinity
    /// When to look the framebuffer up again after it had no luminance (under `lock`).
    private var rescan = FramebufferRescan()
    private var loaded = false

    var hasEvents: Bool { true }

    deinit {
        timer?.cancel()
        if let notifiedDisplay {
            let token = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
            _ = unregisterChanges?(notifiedDisplay, token)
            BrightnessChangeRelay.clear(token: token)
        }
        for (center, token) in observers { center.removeObserver(token) }
        if framebuffer != 0 { IOObjectRelease(framebuffer) }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        display = DisplayList.builtIn()
        getBrightness = PrivateSymbol.load(framework: PrivateSymbol.displayServices,
                                           symbol: "DisplayServicesGetBrightness", as: GetBrightness.self)
        registerChanges = PrivateSymbol.load(framework: PrivateSymbol.displayServices,
                                             symbol: "DisplayServicesRegisterForBrightnessChangeNotifications",
                                             as: RegisterChanges.self)
        unregisterChanges = PrivateSymbol.load(framework: PrivateSymbol.displayServices,
                                               symbol: "DisplayServicesUnregisterForBrightnessChangeNotifications",
                                               as: UnregisterChanges.self)
    }

    /// The panel's luminance. When the framebuffer has none (some panels, clamshell), the
    /// IORegistry is searched again only as `FramebufferRescan` allows, not on every tick. Under
    /// `lock`.
    private func nits() -> Double? {
        let key = "IOMFBBrightnessLevel"
        if framebuffer != 0, let value = IORegistry.number(framebuffer, key) {
            rescan.found()
            return DisplayFormat.fixed1616(value)
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard rescan.allows(at: now) else { return nil }
        if framebuffer != 0 { IOObjectRelease(framebuffer) }
        framebuffer = PanelFramebuffer.entry()
        guard let value = IORegistry.number(framebuffer, key) else {
            rescan.missed(at: now)
            return nil
        }
        rescan.found()
        return DisplayFormat.fixed1616(value)
    }

    private func slider() -> Double? {
        guard let display, let getBrightness else { return nil }
        var value: Float = -1
        guard getBrightness(display, &value) == 0, value >= 0, value <= 1 else { return nil }
        return Double(value)
    }

    private func reading(_ vector: [Double], at date: Date) -> MetricReading {
        MetricReading(id: "display.brightnessEvents", value: .vector(vector), date: date)
    }

    /// The current state as an event vector (measured nits, else the slider estimate).
    private func current() -> [Double]? {
        let slider = slider()
        let measured = nits()
        guard let nits = measured ?? slider.map(DisplayFormat.estimatedNits) else { return nil }
        return BrightnessEvent.vector(nits: nits, slider: slider, estimated: measured == nil)
    }

    func discover() -> [MetricDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        load()
        guard display != nil, nits() != nil || slider() != nil else { return [] }
        return [.leaf("display.brightnessEvents", "Brightness changes", short: "BRTΔ", unit: .nits,
                      source: .undocumentedKey("IORegistry IOMobileFramebufferShim.IOMFBBrightnessLevel ÷ 65536, watched at 1 Hz, 5 Hz for 1 s after a move, 30 Hz for 1 s after a change, while listened to"),
                      maxDemand: .event, range: 0...600, digits: 0,
                      note: "[luminance, slider %, estimated], emitted when the brightness changes; read-only")]
    }

    /// The current state (a new subscriber's first value; never treated as a change).
    func sample() -> [MetricReading] {
        lock.lock()
        defer { lock.unlock() }
        load()
        guard let vector = current() else { return [] }
        return [reading(vector, at: Date())]
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        queue.sync {
            guard emitter == nil else { return }
            let gates = Self.currentGates()
            state = .starting(screensAsleep: gates.screensAsleep, locked: gates.locked,
                              sessionInactive: gates.sessionInactive)
            emitter = emit
            observe()
            registerForChanges()
            updateTimer()
        }
    }

    func stopEvents() {
        queue.sync {
            emitter = nil
            for (center, token) in observers { center.removeObserver(token) }
            observers = []
            unregisterForChanges()
            updateTimer()
        }
    }

    /// The system's brightness-change notification, when DisplayServices has it: a trigger to
    /// read now (`changeNotified`). On `queue`.
    private func registerForChanges() {
        lock.lock()
        load()
        let display = self.display, register = registerChanges
        lock.unlock()
        guard notifiedDisplay == nil, let display, let register else { return }
        let token = observerToken
        BrightnessChangeRelay.set(token: token) { [weak self] in
            guard let self else { return }
            self.queue.async { self.changeNotified() }
        }
        guard register(display, token, BrightnessChangeRelay.callback) == 0 else {
            BrightnessChangeRelay.clear(token: token)
            return
        }
        notifiedDisplay = display
    }

    /// On `queue`.
    private func unregisterForChanges() {
        guard let display = notifiedDisplay else { return }
        notifiedDisplay = nil
        _ = unregisterChanges?(display, observerToken)
        BrightnessChangeRelay.clear(token: observerToken)
    }

    /// The screens, lock and session as the system reports them right now.
    private static func currentGates() -> BrightnessWatchState.Gates {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool ?? true
        return .init(screensAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0, locked: locked, sessionInactive: !onConsole)
    }

    /// The system said the brightness changed: read now, then at the burst cadence. On `queue`.
    private func changeNotified() {
        guard emitter != nil, state.isActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        state.notified(at: now)
        // Several notifications in one animation frame (or auto-brightness ramps) read at most
        // once per burst interval; the timer takes it from there.
        guard now - lastTickAt >= BrightnessWatchState.burstInterval else {
            updateTimer()
            return
        }
        tick()
    }

    /// Read-only observation of sleep, wake, lock, unlock, session switches and the screen saver
    /// (public NSWorkspace notifications and the distributed `com.apple.screenIsLocked` /
    /// `screenIsUnlocked` and `com.apple.screensaver.didstart` / `didstop`). Called on `queue`.
    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let table: [(NotificationCenter, Notification.Name, BrightnessWatchState.Event)] = [
            (workspace, NSWorkspace.screensDidSleepNotification, .screensSlept),
            (workspace, NSWorkspace.screensDidWakeNotification, .screensWoke),
            (workspace, NSWorkspace.willSleepNotification, .systemSlept),
            (workspace, NSWorkspace.didWakeNotification, .systemWoke),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .locked),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .unlocked),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionActivated),
            (distributed, Notification.Name("com.apple.screensaver.didstart"), .screenSaverStarted),
            (distributed, Notification.Name("com.apple.screensaver.didstop"), .screenSaverStopped),
        ]
        for (center, name, event) in table {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.handle(event) }
            }
            observers.append((center, token))
        }
    }

    /// On `queue`.
    private func handle(_ event: BrightnessWatchState.Event) {
        guard emitter != nil else { return }
        state.apply(event, truth: event.isResume ? Self.currentGates() : nil)
        updateTimer()
    }

    /// Runs the poll exactly while listened to and not gated, at the state's cadence. On `queue`.
    private func updateTimer() {
        let shouldRun = emitter != nil && state.isActive
        guard shouldRun else {
            timer?.cancel()
            timer = nil
            timerInterval = nil
            return
        }
        let interval = state.interval(at: ProcessInfo.processInfo.systemUptime)
        guard timer == nil || timerInterval != interval else { return }
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: queue)
        let leeway: DispatchTimeInterval = .milliseconds(interval >= 1 ? 200 : interval >= 0.1 ? 50 : 5)
        source.schedule(deadline: timer == nil ? .now() : .now() + interval, repeating: interval, leeway: leeway)
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        timerInterval = interval
        source.resume()
    }

    /// One watch tick, on `queue`.
    private func tick() {
        guard let emit = emitter, state.isActive else { return }
        lock.lock()
        load()
        let now = ProcessInfo.processInfo.systemUptime
        lastTickAt = now
        let nits = nits()
        let slider = state.readsSlider(nits: nits, at: now) ? self.slider() : nil
        let out = state.step(nits: nits, slider: slider, at: now).map { reading($0, at: Date()) }
        lock.unlock()
        updateTimer()
        if let out { emit([out]) }
    }
}

/// When the brightness watch searches the IORegistry for the panel's framebuffer again after a
/// read found no luminance: first after `first` seconds, then twice as long each miss, up to
/// `maximum`; at once again after a hit. Pure, so it is unit-tested.
struct FramebufferRescan: Sendable, Equatable {
    static let first: TimeInterval = 2
    static let maximum: TimeInterval = 60
    private var delay: TimeInterval = 0
    private var notBefore: TimeInterval = -.infinity

    func allows(at time: TimeInterval) -> Bool { time >= notBefore }

    mutating func missed(at time: TimeInterval) {
        delay = delay == 0 ? Self.first : min(delay * 2, Self.maximum)
        notBefore = time + delay
    }

    mutating func found() {
        delay = 0
        notBefore = -.infinity
    }
}

/// Routes DisplayServices' C callback (no argument is relied on) to the live watches, each
/// under its own observer token.
enum BrightnessChangeRelay {
    private static let handlers = Mutex<[UInt: @Sendable () -> Void]>([:])

    static func set(token: UnsafeRawPointer, _ handler: @escaping @Sendable () -> Void) {
        handlers.withLock { $0[UInt(bitPattern: token)] = handler }
    }

    static func clear(token: UnsafeRawPointer) {
        _ = handlers.withLock { $0.removeValue(forKey: UInt(bitPattern: token)) }
    }

    static var count: Int { handlers.withLock { $0.count } }

    static let callback: DisplayBrightnessWatchProbe.ChangeCallback = { _, _, _, _, _ in
        for handler in BrightnessChangeRelay.handlers.withLock({ Array($0.values) }) { handler() }
    }
}
