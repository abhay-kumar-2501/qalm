import Foundation

/// Where a weighing is. One flow only: a finger rests on the empty pad, its force becomes the
/// zero, and an item set down beside it shows up as a rise in that force (spec 9.2).
public enum ScaleState: Sendable, Equatable {
    /// No contact, or no frame for `ScaleEngine.frameLoss`.
    case idle
    /// A finger is down and the zero is being taken. `tooHard`: it presses over `maxZeroRaw`.
    /// `tooLight`: it has read under `minZeroRaw` for longer than `lightHintDelay`.
    case zeroing(tooHard: Bool, tooLight: Bool = false)
    /// The finger's force is the zero; nothing on the pad.
    case ready
    /// Something arrived or changed; the value is live but not yet trusted.
    case settling
    /// Steady: the value is locked so later finger drift cannot move it.
    case locked(grams: Double)
    /// Over `maxRaw`.
    case tooHeavy
    /// More than one contact: a second finger, a palm, or a metal item the pad takes for a touch.
    /// No number; back to one finger zeroes afresh.
    case tooManyContacts
    /// The finger left. `last` is the value locked during that touch, if any.
    case lifted(last: Double?)

    /// True while a finger is on the pad.
    var hasContact: Bool {
        switch self {
        case .idle, .lifted: false
        case .zeroing, .ready, .settling, .locked, .tooHeavy, .tooManyContacts: true
        }
    }

    /// The state without its values, for "did the state change" checks.
    var kind: Int {
        switch self {
        case .idle: 0
        case .zeroing(let tooHard, let tooLight): tooHard ? 2 : (tooLight ? 9 : 1)
        case .ready: 3
        case .settling: 4
        case .locked: 5
        case .tooHeavy: 6
        case .lifted(let last): last == nil ? 7 : 8
        case .tooManyContacts: 10
        }
    }
}

/// What the panel draws for one moment.
public struct ScaleReading: Sendable, Equatable {
    public var state: ScaleState
    /// Grams to show, or nil for "—". Never negative.
    public var grams: Double?
    public var isStable: Bool { if case .locked = state { true } else { false } }
    /// Drawn dimmed: a live value that is not trusted yet, or a kept value after a lift.
    public var isDimmed: Bool {
        switch state {
        case .settling, .lifted: true
        default: false
        }
    }

    public static let idle = ScaleReading(state: .idle, grams: nil)
}

/// The scale's signal path and state machine as a pure value type: fed one frame at a time,
/// unit-tested without a trackpad.
///
/// - Per frame: median of 5, then an exponential average with τ = 80 ms. Steady means the
///   filtered value stays within `max(2 g, 3 % of |net|)` over a window.
///   `net = (filtered − baseline) × gain`.
/// - The baseline is per touch: it is discarded on every lift, because it is the finger's own
///   force, which differs every time. It is taken only while exactly one contact is down.
/// - Only a fast step (an item set down) leaves Ready; a finger slowly pressing harder is
///   followed by the baseline instead, so it can never lock a phantom weight.
/// - A lift ramps the pressure down over a few frames before the contact goes. Frames that weigh
///   nothing (only making or breaking contacts) are not weights, leaving Locked or Settling waits
///   `liftGuard`, and the lifted state is decided from the state `liftGuard` before the lift.
public struct ScaleEngine: Sendable {
    // Thresholds (spec 9.3).
    public static let tau: TimeInterval = 0.08
    public static let zeroWindow: TimeInterval = 0.4
    public static let lockWindow: TimeInterval = 0.5
    public static let frameLoss: TimeInterval = 0.3
    public static let minZeroRaw = 5.0
    public static let maxZeroRaw = 150.0
    public static let maxRaw = 500.0
    public static let tooHeavyExit = 475.0
    public static let settleAbove = 3.0
    public static let readyBelow = 2.0
    public static let driftTau: TimeInterval = 2
    public static let rezeroBelow = -2.0
    /// Ready → Settling needs the filtered value to have risen by `settleAbove` within this long:
    /// an item set down is a step over 0.1–0.2 s, a firming finger is a slow ramp.
    public static let stepWindow: TimeInterval = 0.25
    /// Leaving Locked or Settling must hold this long, and the lifted state is read from this long
    /// before the lift, so a lift's ramp-down never reads as "item removed".
    public static let liftGuard: TimeInterval = 0.15
    /// A finger under `minZeroRaw` this long gets "Press a little more firmly."
    public static let lightHintDelay: TimeInterval = 0.5
    /// A resting finger wobbles more than an item: the zero accepts a wider band (raw units).
    public static let zeroBandMin = 3.0
    public static let zeroBandFraction = 0.05
    /// A finger in range that never gets steady still gets a zero after this long (the median of
    /// the last `zeroWindow`), so zeroing can never stall: that stall read 0 g forever before.
    public static let zeroTimeout: TimeInterval = 1.5

    /// Grams per raw unit, from the calibration (1.0 by default).
    public var gain: Double = 1.0

    public private(set) var state: ScaleState = .idle
    /// The raw step (filtered minus baseline, before gain) at the last lock: what calibration reads.
    public private(set) var lockedRaw: Double?
    /// Counts locks; a change means "just locked" (haptic, calibration capture).
    public private(set) var lockCount = 0

    private var medianBuffer: [Double] = []
    private var filtered: Double?
    private var baseline: Double?
    private var window: [(time: TimeInterval, value: Double)] = []
    private var windowStart: TimeInterval?
    /// The time of the last frame that was weighed.
    private var lastTime: TimeInterval?
    private var lockedThisTouch: Double?
    /// When the value first left Locked or Settling; the change counts after `liftGuard`.
    private var departureSince: TimeInterval?
    /// What Settling shows: the live net, held while a fall waits out `liftGuard`.
    private var shown = 0.0
    /// When the finger first read under `minZeroRaw` in this zeroing.
    private var lightSince: TimeInterval?
    /// The states of the last `liftGuard` or so; the first entry is at or before `lastTime − liftGuard`.
    private var recentStates: [(time: TimeInterval, state: ScaleState)] = []

    public init(gain: Double = 1.0) { self.gain = gain }

    /// Net grams now (filtered minus baseline, times gain); nil without a baseline.
    public var net: Double? {
        guard let filtered, let baseline else { return nil }
        return (filtered - baseline) * gain
    }

    public var reading: ScaleReading {
        switch state {
        case .idle, .zeroing, .tooHeavy, .tooManyContacts: ScaleReading(state: state, grams: nil)
        case .ready: ScaleReading(state: state, grams: 0)
        case .settling: ScaleReading(state: state, grams: max(0, shown))
        case .locked(let grams): ScaleReading(state: state, grams: max(0, grams))
        case .lifted(let last): ScaleReading(state: state, grams: last.map { max(0, $0) })
        }
    }

    // MARK: Input

    /// One frame: `raw` is the summed force of the touching contacts (roughly grams), `contacts`
    /// the count of contacts making, touching or breaking.
    public mutating func ingest(raw: Double, contacts: Int, time: TimeInterval) {
        guard contacts > 0 else {
            lift()
            return
        }
        // Contacts but no force: a finger arriving or leaving, not a weight. Hold what is shown.
        guard raw > 0 else { return }
        if !state.hasContact { beginTouch(at: time) }
        guard contacts == 1 else {
            tooManyContacts(at: time)
            return
        }
        if state == .tooManyContacts { beginTouch(at: time) }   // one finger again: zero afresh
        let dt = lastTime.map { max(0, time - $0) } ?? 0
        lastTime = time
        filter(raw, dt: dt)
        guard let value = filtered else { return }
        window.append((time, value))
        window.removeAll { $0.time < time - Self.lockWindow - 0.05 }
        step(time: time, dt: dt, value: value)
        remember(state, at: time)
    }

    /// Call when no frame arrived for a while: `now` is in the frames' time base.
    public mutating func tick(now: TimeInterval) {
        guard state.hasContact, let lastTime, now - lastTime >= Self.frameLoss else { return }
        lift()
    }

    /// Tare (T, Space): the filtered value now becomes the zero. During contact only.
    public mutating func tare() {
        guard state.hasContact, state != .tooHeavy, state != .tooManyContacts, let filtered else { return }
        baseline = filtered
        lockedThisTouch = nil
        departureSince = nil
        state = .ready
    }

    /// Forget everything (panel closed, paused).
    public mutating func reset() {
        let gain = self.gain
        self = ScaleEngine(gain: gain)
    }

    // MARK: Filter

    private mutating func filter(_ raw: Double, dt: TimeInterval) {
        medianBuffer.append(raw)
        if medianBuffer.count > 5 { medianBuffer.removeFirst() }
        let sorted = medianBuffer.sorted()
        let median = sorted[sorted.count / 2]
        if let previous = filtered {
            let alpha = 1 - exp(-dt / Self.tau)
            filtered = previous + alpha * (median - previous)
        } else {
            filtered = median
        }
    }

    /// True when the filtered value covered `duration` and its spread stayed within `band`:
    /// in grams (spread × gain) by default, in raw units when `gained` is false.
    private func isSteady(over duration: TimeInterval, now: TimeInterval, band: Double? = nil, gained: Bool = true) -> Bool {
        guard let windowStart, now - windowStart >= duration - 1e-9 else { return false }
        let values = recentValues(over: duration, now: now)
        guard let low = values.min(), let high = values.max() else { return false }
        let band = band ?? max(2, 0.03 * abs(net ?? 0))
        return (gained ? (high - low) * gain : high - low) <= band
    }

    /// True when the filtered value rose by at least `grams` within `stepWindow`: a step, not a creep.
    private func roseQuickly(by grams: Double, now: TimeInterval) -> Bool {
        let values = recentValues(over: Self.stepWindow, now: now)
        guard let low = values.min(), let latest = values.last else { return false }
        return (latest - low) * gain >= grams
    }

    private func recentValues(over duration: TimeInterval, now: TimeInterval) -> [Double] {
        window.filter { $0.time >= now - duration - 1e-9 }.map { $0.value }
    }

    private func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    // MARK: State machine

    /// Drops the filter, the zero and everything learnt in this touch.
    private mutating func clearTouch() {
        medianBuffer = []
        filtered = nil
        baseline = nil
        window = []
        windowStart = nil
        lastTime = nil
        lockedThisTouch = nil
        departureSince = nil
        lightSince = nil
        shown = 0
        recentStates = []
    }

    private mutating func beginTouch(at time: TimeInterval) {
        clearTouch()
        windowStart = time
        state = .zeroing(tooHard: false)
    }

    /// A second finger or a palm: nothing is weighed and nothing from before is kept.
    private mutating func tooManyContacts(at time: TimeInterval) {
        clearTouch()
        lastTime = time            // frame loss still ends the touch
        state = .tooManyContacts
    }

    private mutating func remember(_ state: ScaleState, at time: TimeInterval) {
        recentStates.append((time, state))
        while recentStates.count > 1, recentStates[1].time <= time - Self.liftGuard { recentStates.removeFirst() }
    }

    private mutating func lift() {
        guard state.hasContact else { return }
        state = liftedState()
        clearTouch()
    }

    /// Locked now → keep its value. Otherwise read the state `liftGuard` before the last weighed
    /// frame, so a fast fall right before the lift cannot turn Locked into Ready: Locked → keep
    /// its value; Settling or TooHeavy → "Lifted too soon"; Ready → the value locked earlier in
    /// this touch, if any, else Idle.
    private func liftedState() -> ScaleState {
        if case .locked(let grams) = state { return .lifted(last: grams) }
        switch recentStates.first?.state ?? state {
        case .locked(let grams): return .lifted(last: grams)
        case .settling, .tooHeavy: return .lifted(last: nil)
        default: return lockedThisTouch.map { .lifted(last: $0) } ?? .idle
        }
    }

    /// True once a departure from Locked or Settling has lasted `liftGuard`.
    private mutating func departed(at time: TimeInterval) -> Bool {
        let since = departureSince ?? time
        departureSince = since
        return time - since >= Self.liftGuard
    }

    private mutating func step(time: TimeInterval, dt: TimeInterval, value: Double) {
        if value > Self.maxRaw {
            state = .tooHeavy
            departureSince = nil
            return
        }
        switch state {
        case .idle, .lifted, .tooManyContacts:
            break
        case .tooHeavy:
            guard value < Self.tooHeavyExit else { return }
            if let net {
                shown = net
                state = .settling
            } else {
                state = .zeroing(tooHard: false)
            }
        case .zeroing:
            stepZeroing(time: time, value: value)
        case .ready:
            guard let net, let baseline else { return }
            if net > Self.settleAbove, roseQuickly(by: Self.settleAbove, now: time) {
                shown = net
                departureSince = nil
                state = .settling
            } else if net < Self.rezeroBelow, isSteady(over: Self.lockWindow, now: time) {
                self.baseline = value
            } else {
                // A finger relaxing or firming slowly: the zero follows (τ = 2 s).
                self.baseline = baseline + (1 - exp(-dt / Self.driftTau)) * (value - baseline)
            }
        case .settling:
            guard let net else { return }
            if net < Self.readyBelow {
                if departed(at: time) {
                    departureSince = nil
                    state = .ready
                }
            } else {
                departureSince = nil
                shown = net
                if isSteady(over: Self.lockWindow, now: time) { lock(now: time) }
            }
        case .locked(let grams):
            guard let net else { return }
            guard net < Self.readyBelow || abs(net - grams) > max(3, 0.10 * grams) else {
                departureSince = nil
                return
            }
            guard departed(at: time) else { return }
            departureSince = nil
            if net < Self.readyBelow {
                state = .ready
            } else {
                shown = net
                state = .settling
            }
        }
    }

    private mutating func stepZeroing(time: TimeInterval, value: Double) {
        if value > Self.maxZeroRaw {
            state = .zeroing(tooHard: true)
            lightSince = nil
            windowStart = time      // the steadiness window and the timeout restart after a hard press
        } else if value < Self.minZeroRaw {
            let since = lightSince ?? time
            lightSince = since
            windowStart = time      // and after a touch too light to register
            state = .zeroing(tooHard: false, tooLight: time - since > Self.lightHintDelay)
        } else {
            lightSince = nil
            state = .zeroing(tooHard: false)
            // A raw band against the raw spread: the gain only applies to net values.
            let band = max(Self.zeroBandMin, Self.zeroBandFraction * value)
            let timedOut = windowStart.map { time - $0 >= Self.zeroTimeout } ?? false
            if isSteady(over: Self.zeroWindow, now: time, band: band, gained: false) || timedOut,
               let zero = median(recentValues(over: Self.zeroWindow, now: time)) {
                baseline = zero
                state = .ready
            }
        }
    }

    /// The locked value is the median of the steady window, so one noisy frame cannot set it.
    private mutating func lock(now: TimeInterval) {
        guard let baseline else { return }
        let values = window.filter { $0.time >= now - Self.lockWindow - 1e-9 }.map { $0.value }.sorted()
        guard !values.isEmpty else { return }
        let raw = values[values.count / 2] - baseline
        lockedRaw = raw
        lockCount += 1
        let grams = raw * gain
        lockedThisTouch = grams
        departureSince = nil
        state = .locked(grams: grams)
    }
}
