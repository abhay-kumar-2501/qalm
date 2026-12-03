import CoreGraphics
import Foundation
import AppKit
import IOKit
import QalmCore

/// Decides which brightness samples are a change the user made (brightness keys, Control Center)
/// rather than noise or auto-brightness drifting with the room. Pure, so it is unit-tested.
///
/// - The first sample is the current state, never a change (no echo at launch).
/// - A burst starts when the slider moves by at least `jump` between two samples (one key step is
///   1/16 of the range, a fine ⌥⇧ step 1/64), or, without a slider, when the luminance moves by
///   at least `relativeJump` of itself. Auto-brightness moves far slower than that.
/// - During a burst (until `burst` seconds after the last change) every change larger than the
///   noise floor is reported, so the readout follows the ramp to its final value.
struct BrightnessChangeDetector: Sendable, Equatable {
    static let jump = 0.015
    static let relativeJump = 0.04
    static let sliderEpsilon = 0.002
    static let nitsEpsilon = 0.5
    static let burst: TimeInterval = 1.5

    private var lastNits: Double?
    private var lastSlider: Double?
    private var burstUntil: TimeInterval = -.infinity

    /// True when the luminance moved past the noise floor since the last sample (worth reading the slider).
    func nitsMoved(_ nits: Double) -> Bool {
        guard let lastNits else { return true }
        return abs(nits - lastNits) >= Self.nitsEpsilon
    }

    /// Feeds one sample (`slider` 0...1, nil when it was not read or is unavailable); returns
    /// true when it should be reported.
    mutating func ingest(nits: Double, slider: Double?, at time: TimeInterval) -> Bool {
        defer {
            lastNits = nits
            if let slider { lastSlider = slider }
        }
        guard let previousNits = lastNits else { return false }   // the current state
        let nitsDelta = abs(nits - previousNits)
        let sliderDelta = slider.flatMap { new in lastSlider.map { abs(new - $0) } }
        let jumped: Bool
        if let sliderDelta {
            jumped = sliderDelta >= Self.jump
        } else {
            jumped = nitsDelta >= max(Self.nitsEpsilon, Self.relativeJump * max(previousNits, 1))
        }
        if jumped {
            burstUntil = time + Self.burst
            return true
        }
        let moved = nitsDelta >= Self.nitsEpsilon || (sliderDelta ?? 0) >= Self.sliderEpsilon
        if moved, time <= burstUntil {
            burstUntil = time + Self.burst
            return true
        }
        return false
    }
}

/// Whether the watch should be sampling at all, plus the detector it feeds. Pure, so it is
/// unit-tested with an injected clock. The watch is pointless while the screens are asleep, the
/// system is asleep or the screen is locked; it resumes on wake/unlock with a fresh detector, so
/// the first sample after resuming is a baseline and never an echoed change.
struct BrightnessWatchState: Sendable, Equatable {
    enum Event: Sendable, Equatable {
        case screensSlept, screensWoke, systemSlept, systemWoke, locked, unlocked
    }

    private(set) var screensAsleep = false
    private(set) var systemAsleep = false
    private(set) var locked = false
    private(set) var detector = BrightnessChangeDetector()

    var isActive: Bool { !screensAsleep && !systemAsleep && !locked }

    /// Applies an event; returns true when the active state changed.
    @discardableResult
    mutating func apply(_ event: Event) -> Bool {
        let before = isActive
        switch event {
        case .screensSlept: screensAsleep = true
        case .screensWoke: screensAsleep = false
        case .systemSlept: systemAsleep = true
        case .systemWoke: systemAsleep = false
        case .locked: locked = true
        case .unlocked: locked = false
        }
        if isActive, !before { detector = BrightnessChangeDetector() }   // resume: next sample is a baseline
        return isActive != before
    }

    /// True when `nits` moved enough to be worth reading the slider (always false while gated).
    func nitsMoved(_ nits: Double) -> Bool { isActive && detector.nitsMoved(nits) }

    /// Feeds one sample at `time`; false while gated, else the detector's verdict.
    mutating func ingest(nits: Double, slider: Double?, at time: TimeInterval) -> Bool {
        guard isActive else { return false }
        return detector.ingest(nits: nits, slider: slider, at: time)
    }
}

/// `display.brightnessEvents`: a cheap change watch on the built-in display's brightness, for
/// the Island's brightness readout. There is no verified change notification, so while (and only
/// while) someone listens it reads the panel's commanded luminance (`IOMFBBrightnessLevel`, one
/// IORegistry property, about 30 µs) five times a second (but not while the screens or system are asleep or the screen is locked), reads the slider only when that moved,
/// and emits `[nits, slider %]` only for a change `BrightnessChangeDetector` accepts. Nothing is
/// sampled on a tier timer (`maxDemand` is `event`). Read-only: no setter is ever looked up.
final class DisplayBrightnessWatchProbe: SensorProbe, @unchecked Sendable {
    static let id = "display.brightnessWatch"
    static let isUndocumented = true
    static let usesPrivateFramework = true
    static let title = "Display brightness changes (framebuffer, DisplayServices)"
    static let metricIDs: [MetricID] = ["display.brightnessEvents"]
    static let interval: TimeInterval = 0.2

    typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32

    /// Everything below is touched only on `queue` (the timer) or, for `discover` and `sample`,
    /// on the hub's queue before events start; `lock` guards the shared reader.
    private let queue = DispatchQueue(label: "qalm.sensors.brightnessWatch", qos: .utility)
    private let lock = NSLock()
    private var timer: (any DispatchSourceTimer)?
    private var state = BrightnessWatchState()
    private var emitter: (@Sendable ([MetricReading]) -> Void)?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var framebuffer: io_service_t = 0
    private var display: CGDirectDisplayID?
    private var getBrightness: GetBrightness?
    private var loaded = false

    var hasEvents: Bool { true }

    deinit {
        timer?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
        if framebuffer != 0 { IOObjectRelease(framebuffer) }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        display = DisplayList.builtIn()
        getBrightness = PrivateSymbol.load(framework: PrivateSymbol.displayServices,
                                           symbol: "DisplayServicesGetBrightness", as: GetBrightness.self)
    }

    private func nits() -> Double? {
        if framebuffer == 0 { framebuffer = PanelFramebuffer.entry() }
        var value = IORegistry.number(framebuffer, "IOMFBBrightnessLevel")
        if value == nil, framebuffer != 0 {
            IOObjectRelease(framebuffer)
            framebuffer = PanelFramebuffer.entry()
            value = IORegistry.number(framebuffer, "IOMFBBrightnessLevel")
        }
        return value.map(DisplayFormat.fixed1616)
    }

    private func slider() -> Double? {
        guard let display, let getBrightness else { return nil }
        var value: Float = -1
        guard getBrightness(display, &value) == 0, value >= 0, value <= 1 else { return nil }
        return Double(value)
    }

    private func reading(nits: Double, slider: Double?, at date: Date) -> MetricReading {
        MetricReading(id: "display.brightnessEvents", value: .vector(slider.map { [nits, $0 * 100] } ?? [nits]),
                      date: date)
    }

    func discover() -> [MetricDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        load()
        guard display != nil, nits() != nil else { return [] }
        return [.leaf("display.brightnessEvents", "Brightness changes", short: "BRTΔ", unit: .nits,
                      source: .undocumentedKey("IORegistry IOMobileFramebufferShim.IOMFBBrightnessLevel ÷ 65536, watched at 5 Hz while listened to"),
                      maxDemand: .event, range: 0...600, digits: 0,
                      note: "[luminance, slider %], emitted when the brightness changes; read-only")]
    }

    /// The current state (a new subscriber's first value; never treated as a change).
    func sample() -> [MetricReading] {
        lock.lock()
        defer { lock.unlock() }
        load()
        guard let nits = nits() else { return [] }
        return [reading(nits: nits, slider: slider(), at: Date())]
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        queue.sync {
            guard emitter == nil else { return }
            state = BrightnessWatchState()
            emitter = emit
            observe()
            updateTimer()
        }
    }

    func stopEvents() {
        queue.sync {
            emitter = nil
            for (center, token) in observers { center.removeObserver(token) }
            observers = []
            updateTimer()
        }
    }

    /// Read-only observation of sleep, wake, lock and unlock (public NSWorkspace notifications and
    /// the distributed `com.apple.screenIsLocked` / `screenIsUnlocked`). Called on `queue`.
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
        state.apply(event)
        updateTimer()
    }

    /// Runs the poll exactly while listened to and not gated. On `queue`.
    private func updateTimer() {
        let shouldRun = emitter != nil && state.isActive
        if shouldRun, timer == nil {
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(50))
            source.setEventHandler { [weak self] in self?.tick() }
            timer = source
            source.resume()
        } else if !shouldRun, let timer {
            timer.cancel()
            self.timer = nil
        }
    }

    /// One watch tick, on `queue`.
    private func tick() {
        guard let emit = emitter, state.isActive else { return }
        lock.lock()
        load()
        guard let nits = nits() else {
            lock.unlock()
            return
        }
        // The slider costs an XPC round trip: read it only when the luminance moved.
        let slider = state.nitsMoved(nits) ? self.slider() : nil
        let report = state.ingest(nits: nits, slider: slider, at: ProcessInfo.processInfo.systemUptime)
        let out = report ? reading(nits: nits, slider: slider ?? self.slider(), at: Date()) : nil
        lock.unlock()
        if let out { emit([out]) }
    }
}
