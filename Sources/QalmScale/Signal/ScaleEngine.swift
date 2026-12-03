import Foundation

/// Where a weighing is. One flow only: a finger rests on the empty pad, its force becomes the
/// zero, and an item set down beside it shows up as a rise in that force (spec 9.2).
public enum ScaleState: Sendable, Equatable {
    /// No contact, or no frame for `ScaleEngine.frameLoss`.
    case idle
    /// A finger is down and the zero is being taken. `tooHard`: it presses over `maxZeroRaw`.
    case zeroing(tooHard: Bool)
    /// The finger's force is the zero; nothing on the pad.
    case ready
    /// Something arrived or changed; the value is live but not yet trusted.
    case settling
    /// Steady: the value is locked so later finger drift cannot move it.
    case locked(grams: Double)
    /// Over `maxRaw`.
    case tooHeavy
    /// The finger left. `last` is the value locked during that touch, if any.
    case lifted(last: Double?)

    /// True while a finger is on the pad.
    var hasContact: Bool {
        switch self {
        case .idle, .lifted: false
        case .zeroing, .ready, .settling, .locked, .tooHeavy: true
        }
    }

    /// The state without its values, for "did the state change" checks.
    var kind: Int {
        switch self {
        case .idle: 0
        case .zeroing(let tooHard): tooHard ? 2 : 1
        case .ready: 3
        case .settling: 4
        case .locked: 5
        case .tooHeavy: 6
        case .lifted(let last): last == nil ? 7 : 8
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
/// Per frame: median of 5, then an exponential average with τ = 80 ms. Steady means the filtered
/// value stays within `max(2 g, 3 % of |net|)` over a window. `net = (filtered − baseline) × gain`.
/// The baseline is per touch: it is discarded on every lift, because it is the finger's own
/// force, which differs every time.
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
    public static let driftBand = 1.5
    public static let driftTau: TimeInterval = 2
    public static let rezeroBelow = -2.0
    /// A resting finger wobbles more than an item: the zero accepts a wider band.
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
    private var lastTime: TimeInterval?
    private var lockedThisTouch: Double?

    public init(gain: Double = 1.0) { self.gain = gain }

    /// Net grams now (filtered minus baseline, times gain); nil without a baseline.
    public var net: Double? {
        guard let filtered, let baseline else { return nil }
        return (filtered - baseline) * gain
    }

    public var reading: ScaleReading {
        switch state {
        case .idle, .zeroing, .tooHeavy: ScaleReading(state: state, grams: nil)
        case .ready: ScaleReading(state: state, grams: 0)
        case .settling: ScaleReading(state: state, grams: max(0, net ?? 0))
        case .locked(let grams): ScaleReading(state: state, grams: max(0, grams))
        case .lifted(let last): ScaleReading(state: state, grams: last.map { max(0, $0) })
        }
    }

    // MARK: Input

    /// One frame: `raw` is the summed contact force (roughly grams), `contacts` the touching count.
    public mutating func ingest(raw: Double, contacts: Int, time: TimeInterval) {
        guard contacts > 0 else {
            lift()
            return
        }
        if !state.hasContact { beginTouch(at: time) }
        let dt = lastTime.map { max(0, time - $0) } ?? 0
        lastTime = time
        filter(raw, dt: dt)
        guard let value = filtered else { return }
        window.append((time, value))
        window.removeAll { $0.time < time - Self.lockWindow - 0.05 }
        step(time: time, dt: dt, value: value)
    }

    /// Call when no frame arrived for a while: `now` is in the frames' time base.
    public mutating func tick(now: TimeInterval) {
        guard state.hasContact, let lastTime, now - lastTime >= Self.frameLoss else { return }
        lift()
    }

    /// Tare (T, Space): the filtered value now becomes the zero. During contact only.
    public mutating func tare() {
        guard state.hasContact, state != .tooHeavy, let filtered else { return }
        baseline = filtered
        lockedThisTouch = nil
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

    /// True when the filtered value covered `duration` and stayed within the band.
    private func isSteady(over duration: TimeInterval, now: TimeInterval, band: Double? = nil) -> Bool {
        guard let windowStart, now - windowStart >= duration - 1e-9 else { return false }
        let values = recentValues(over: duration, now: now)
        guard let low = values.min(), let high = values.max() else { return false }
        let band = band ?? max(2, 0.03 * abs(net ?? 0))
        return (high - low) * gain <= band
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

    private mutating func beginTouch(at time: TimeInterval) {
        medianBuffer = []
        filtered = nil
        baseline = nil
        window = []
        windowStart = time
        lastTime = nil
        lockedThisTouch = nil
        state = .zeroing(tooHard: false)
    }

    private mutating func lift() {
        guard state.hasContact else { return }
        if let kept = lockedThisTouch {
            state = .lifted(last: kept)
        } else if state == .settling || state == .tooHeavy || isLocked {
            state = .lifted(last: nil)
        } else {
            state = .idle          // nothing was being weighed
        }
        medianBuffer = []
        filtered = nil
        baseline = nil
        window = []
        windowStart = nil
        lastTime = nil
        lockedThisTouch = nil
    }

    private var isLocked: Bool { if case .locked = state { true } else { false } }

    private mutating func step(time: TimeInterval, dt: TimeInterval, value: Double) {
        if value > Self.maxRaw {
            state = .tooHeavy
            return
        }
        switch state {
        case .idle, .lifted:
            break
        case .tooHeavy:
            guard value < Self.tooHeavyExit else { return }
            state = baseline == nil ? .zeroing(tooHard: false) : .settling
        case .zeroing:
            if value > Self.maxZeroRaw {
                state = .zeroing(tooHard: true)
                windowStart = time      // the steadiness window and the timeout restart after a hard press
            } else {
                state = .zeroing(tooHard: false)
                guard value >= Self.minZeroRaw else { return }
                let band = max(Self.zeroBandMin, Self.zeroBandFraction * value)
                let timedOut = windowStart.map { time - $0 >= Self.zeroTimeout } ?? false
                if isSteady(over: Self.zeroWindow, now: time, band: band) || timedOut,
                   let zero = median(recentValues(over: Self.zeroWindow, now: time)) {
                    baseline = zero
                    state = .ready
                }
            }
        case .ready:
            guard let net else { return }
            if net > Self.settleAbove {
                state = .settling
            } else if abs(net) < Self.driftBand, let baseline {
                // Finger relaxation: the zero follows slowly while nothing is on the pad.
                self.baseline = baseline + (1 - exp(-dt / Self.driftTau)) * (value - baseline)
            } else if net < Self.rezeroBelow, isSteady(over: Self.lockWindow, now: time) {
                baseline = value
            }
        case .settling:
            guard let net else { return }
            if net < Self.readyBelow {
                state = .ready
            } else if isSteady(over: Self.lockWindow, now: time) {
                lock(now: time)
            }
        case .locked(let grams):
            guard let net else { return }
            if net < Self.readyBelow {
                state = .ready
            } else if abs(net - grams) > max(3, 0.10 * grams) {
                state = .settling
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
        state = .locked(grams: grams)
    }
}
