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
    /// Not steady `ScaleEngine.settleTimeout` after settling began. No number; it can still lock.
    case tooShaky
    /// Steady: the value is locked so later finger drift cannot move it.
    case locked(grams: Double)
    /// Beyond the range (`limit` grams, or raw over `maxRaw`). No number.
    case over(limit: Double)
    /// More than one contact: a second finger, a palm, or a metal item the pad takes for a touch.
    /// No number and no change to the finger's zero. `paperCup`: it has lasted over
    /// `holdPaperCupDelay`, so the hint about a paper cup is due.
    case hold(paperCup: Bool)
    /// The anchor finger lifted while another contact stayed: no zero until everything is lifted
    /// and one finger rests again (a remaining coin is not a new touch).
    case liftAll
    /// The finger left. `last` is the value locked during that touch, if any.
    case lifted(last: Double?)

    /// True while a finger is on the pad.
    var hasContact: Bool {
        switch self {
        case .idle, .lifted: false
        case .zeroing, .ready, .settling, .tooShaky, .locked, .over, .hold, .liftAll: true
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
        case .over: 6
        case .lifted(let last): last == nil ? 7 : 8
        case .hold(let paperCup): paperCup ? 11 : 10
        case .tooShaky: 12
        case .liftAll: 13
        }
    }
}

/// What the panel draws for one moment.
public struct ScaleReading: Sendable, Equatable {
    public var state: ScaleState
    /// Grams to show, or nil for "—". Never negative.
    public var grams: Double?
    /// 0…1 in steps of 0.05: how long the value has been steady, out of the window it needs
    /// (the "Hold still" ring). 0 outside zeroing and settling.
    public var progress: Double = 0
    /// The raw step (filtered minus the zero, before the model), rounded; for the calibration
    /// readout. The session fills it only while calibrating.
    public var raw: Int?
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
/// - Per frame: median of 5, then an exponential average with τ = 80 ms. Everything here works
///   in raw units (`r` = filtered − zero); only the final number goes through `model`.
/// - Steady means the filtered value stays within `max(3, 4 % of r)` over 0.8 s. Settling that is
///   not steady after 6 s says "Too shaky" instead of waiting silently.
/// - The zero belongs to the contact that took it (its id, when frames carry ids). Extra
///   contacts (a coin the pad takes for a touch, the other hand) put the engine in Hold: no
///   number, the zero kept. If the load arrived meanwhile (r > 3 when Hold ends) it goes straight
///   to Settling. Only the anchor lifting re-zeroes.
/// - Only a fast step (an item set down) leaves Ready; a finger slowly pressing harder is followed
///   by the zero (τ = 2 s), which lags a creep by rate × 2 s. So a step is judged against the trend
///   before it: a rise of `settleAbove` within `stepWindow`, and clear of the values 0.3–0.6 s
///   earlier, after taking off what the trend of the 2 s before explains. If noise still makes a
///   creep look like a step, Settling checks it: no lock while the value ramps (`maxLockSlope`), and
///   a lock that does not stand `stepMinimum` off the line the value was on is no item — the
///   finger's force becomes the zero again. A second fast rise (coins one at a time) means a load,
///   and nothing re-zeroes then.
/// - A lift ramps the pressure down over a few frames before the contact goes. Frames that weigh
///   nothing (only making or breaking contacts) are not weights, leaving Locked or Settling waits
///   `liftGuard`, and the lifted state is decided from the state `liftGuard` before the lift.
public struct ScaleEngine: Sendable {
    // Thresholds (spec 9.3).
    public static let tau: TimeInterval = 0.08
    public static let zeroWindow: TimeInterval = 0.4
    public static let lockWindow: TimeInterval = 0.8
    public static let frameLoss: TimeInterval = 0.3
    public static let minZeroRaw = 5.0
    public static let maxZeroRaw = 150.0
    public static let maxRaw = 500.0
    public static let tooHeavyExit = 475.0
    /// Out of range clears when the reading is under this share of the limit.
    public static let overExitFactor = 0.95
    public static let settleAbove = 3.0
    public static let readyBelow = 2.0
    public static let driftTau: TimeInterval = 2
    public static let rezeroBelow = -3.0
    /// Steady band for a lock: `max(steadyBandMin, steadyBandFraction × r)`, raw units.
    public static let steadyBandMin = 3.0
    public static let steadyBandFraction = 0.04
    /// Not steady this long after settling began: "Too shaky".
    public static let settleTimeout: TimeInterval = 6
    /// Extra contacts this long: the "put it in a paper cup" hint.
    public static let holdPaperCupDelay: TimeInterval = 3
    /// After Hold ends the load is judged for this long without the fast-step rule or drift.
    public static let holdGrace: TimeInterval = 0.3
    /// After entering Ready from a load, the zero neither follows nor re-zeroes for this long.
    public static let readyHoldoff: TimeInterval = 0.6
    /// Ready → Settling needs the filtered value to have risen by `settleAbove` within this long:
    /// an item set down is a step over 0.1–0.2 s, a firming finger is a slow ramp.
    public static let stepWindow: TimeInterval = 0.25
    /// ... and must stand `settleAbove` clear of everything this long before (a plateau, not a creep).
    public static let stepLookback: ClosedRange<TimeInterval> = 0.3...0.6
    /// After Hold, the load must be at least this to go straight to Settling (else back to Ready).
    public static let holdLoadMinimum = 5.0
    /// Leaving Locked or Settling must hold this long, and the lifted state is read from this long
    /// before the lift, so a lift's ramp-down never reads as "item removed".
    public static let liftGuard: TimeInterval = 0.15
    // A creeping finger (see the type's notes). Slopes are least-squares, raw units per second.
    /// Ready: the trend a step is judged against is the slope over this span, ending
    /// `stepLookback.lowerBound` before the frame (so the step itself is not in it).
    public static let trendSpan: TimeInterval = 2
    /// How far back the filtered values are kept: `trendSpan` and its offset.
    static let windowSpan: TimeInterval = 2.4
    /// Settling: a lock needs the slope of the steady window and the settling trend (below) at or
    /// under this. An item is a plateau; a ramp this steep is a finger still moving.
    public static let maxLockSlope = 1.5
    /// The settling trend: the slope from `settleTrendSkip` after settling began (past the step
    /// itself) over at most the last `settleTrendSpan`. Unlike the steady window's slope it is not
    /// picked for looking flat, so it sees a creep that noise made look steady.
    public static let settleTrendSkip: TimeInterval = 0.6
    public static let settleTrendSpan: TimeInterval = 1.5
    /// A Settling that began with a step out of Ready locks only if it stands this far off the line
    /// the value was on before the step; else the "step" was noise on a creeping finger and its
    /// force is the zero again (Ready). Also left that way after `settleTrendSpan` of a ramp steeper
    /// than `maxLockSlope` that the line, at that steeper slope, still explains.
    public static let stepMinimum = 2.5
    /// A finger under `minZeroRaw` this long gets "Press a little more firmly."
    public static let lightHintDelay: TimeInterval = 0.5
    /// A resting finger wobbles more than an item: the zero accepts a wider band (raw units).
    public static let zeroBandMin = 3.0
    public static let zeroBandFraction = 0.05
    /// A finger in range that never gets steady still gets a zero after this long (the median of
    /// the last `zeroWindow`), so zeroing can never stall: that stall read 0 g forever before.
    public static let zeroTimeout: TimeInterval = 1.5

    /// Raw → grams, from the calibration (raw ≈ grams, capped at 300 g, by default). Changing it
    /// updates a locked value at once.
    public var model: ScaleModel {
        didSet {
            guard model != oldValue, case .locked = state, let lockedNet else { return }
            state = .locked(grams: model.grams(forRaw: lockedNet))
        }
    }

    /// True keeps the zero where it was taken: Ready neither follows a slow change nor re-zeroes,
    /// and Settling never turns a creep back into the zero. Calibration sets it for the
    /// return-to-zero check, which must see a finger that changed rather than follow it.
    public var holdsZero = false

    public private(set) var state: ScaleState = .idle
    /// The raw step (filtered minus the zero, before the model) at the last lock: what calibration reads.
    public private(set) var lockedRaw: Double?
    /// Counts locks; a change means "just locked" (haptic, calibration capture).
    public private(set) var lockCount = 0
    /// Counts the times the anchor finger lifted while other contacts stayed (a re-zero).
    public private(set) var anchorLostCount = 0
    /// When Ready began (the frames' time base), nil outside Ready.
    public private(set) var readySince: TimeInterval?
    /// How long the value has been steady, as a share of the window it needs (0…1).
    public private(set) var steadyProgress = 0.0

    private var medianBuffer: [Double] = []
    private var filtered: Double?
    private var baseline: Double?
    private var window: [(time: TimeInterval, value: Double)] = []
    private var windowStart: TimeInterval?
    /// The time of the last frame that was weighed.
    private var lastTime: TimeInterval?
    private var lockedThisTouch: Double?
    /// The raw step of the current lock.
    private var lockedNet: Double?
    /// When the value first left Locked or Settling; the change counts after `liftGuard`.
    private var departureSince: TimeInterval?
    /// What Settling shows: the live raw step, held while a fall waits out `liftGuard`.
    private var shown = 0.0
    /// When the finger first read under `minZeroRaw` in this zeroing.
    private var lightSince: TimeInterval?
    /// The states of the last `liftGuard` or so; the first entry is at or before `lastTime − liftGuard`.
    private var recentStates: [(time: TimeInterval, state: ScaleState)] = []
    /// The contact id that took (or is taking) the zero; nil when frames carry no ids.
    private var anchorID: Int?
    private var holdSince: TimeInterval?
    private var graceUntil: TimeInterval?
    private var settlingSince: TimeInterval?
    /// Where the value was heading before a step out of Ready: (time, value, slope). A lock must
    /// stand `stepMinimum` clear of this line, or the "step" was noise on a creeping finger.
    private var creepLine: (time: TimeInterval, value: Double, slope: Double)?

    public init(model: ScaleModel = .uncalibrated) { self.model = model }

    /// One gain through the origin (tests and the plain case).
    public init(gain: Double) { self.model = .linear(gain: gain) }

    /// The raw step now (filtered minus the zero); nil without a zero.
    public var netRaw: Double? {
        guard let filtered, let baseline else { return nil }
        return filtered - baseline
    }

    /// Net grams now; nil without a zero.
    public var net: Double? { netRaw.map { model.grams(forRaw: $0) } }

    public var reading: ScaleReading {
        let progress = (steadyProgress * 20).rounded() / 20
        let raw = netRaw.map { Int($0.rounded()) }
        let grams: Double?
        switch state {
        case .idle, .zeroing, .over, .hold, .tooShaky, .liftAll: grams = nil
        case .ready: grams = 0
        case .settling: grams = max(0, model.grams(forRaw: shown))
        case .locked(let value): grams = max(0, value)
        case .lifted(let last): grams = last.map { max(0, $0) }
        }
        return ScaleReading(state: state, grams: grams, progress: progress, raw: raw)
    }

    // MARK: Input

    /// One frame: `raw` is the summed force of the settled contacts (roughly grams), `contacts`
    /// the count of contacts making, touching or breaking, `ids` their driver ids when known.
    public mutating func ingest(raw: Double, contacts: Int, time: TimeInterval, ids: [Int] = []) {
        guard contacts > 0 else {
            lift()
            return
        }
        // Contacts but no force: a finger arriving or leaving, not a weight. Hold what is shown.
        guard raw > 0 else { return }
        if !state.hasContact { beginTouch(at: time, contacts: contacts, ids: ids) }
        if state == .liftAll {
            lastTime = time              // wait for everything to lift; frame loss still ends the touch
            return
        }
        if let anchorID, !ids.isEmpty, !ids.contains(anchorID) {
            anchorLifted()
            return
        }
        guard contacts == 1 else {
            hold(at: time)
            return
        }
        if case .hold = state { resumeFromHold(at: time, ids: ids) }
        let dt = lastTime.map { max(0, time - $0) } ?? 0
        lastTime = time
        filter(raw, dt: dt)
        guard let value = filtered else { return }
        window.append((time, value))
        window.removeAll { $0.time < time - Self.windowSpan }
        step(time: time, dt: dt, value: value)
        updateProgress(time: time)
        remember(state, at: time)
    }

    /// Call when no frame arrived for a while: `now` is in the frames' time base.
    public mutating func tick(now: TimeInterval) {
        guard state.hasContact, let lastTime, now - lastTime >= Self.frameLoss else { return }
        lift()
    }

    /// Tare (T, Space): the filtered value now becomes the zero. During contact only.
    public mutating func tare() {
        guard state.hasContact, let filtered else { return }
        switch state {
        case .over, .hold: return
        default: break
        }
        baseline = filtered
        lockedThisTouch = nil
        lockedNet = nil
        departureSince = nil
        settlingSince = nil
        creepLine = nil
        readySince = lastTime
        state = .ready
    }

    /// Forget everything (panel closed, paused).
    public mutating func reset() {
        let model = self.model
        let holdsZero = self.holdsZero
        self = ScaleEngine(model: model)
        self.holdsZero = holdsZero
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

    /// The steady band for a raw step `r`.
    private static func band(for r: Double) -> Double { max(steadyBandMin, steadyBandFraction * abs(r)) }

    /// True when the filtered value covered `duration` and its spread stayed within `band` (raw units;
    /// by default the lock band for the current raw step).
    private func isSteady(over duration: TimeInterval, now: TimeInterval, band: Double? = nil) -> Bool {
        guard let windowStart, now - windowStart >= duration - 1e-9 else { return false }
        let values = recentValues(over: duration, now: now)
        guard let low = values.min(), let high = values.max() else { return false }
        return high - low <= (band ?? Self.band(for: netRaw ?? 0))
    }

    /// True when the filtered value rose by at least `amount` within `stepWindow`: a step, not a creep.
    private func roseQuickly(by amount: Double, now: TimeInterval) -> Bool {
        let values = recentValues(over: Self.stepWindow, now: now)
        guard let low = values.min(), let latest = values.last else { return false }
        return latest - low >= amount
    }

    /// True when `value` is at least `settleAbove` over everything 0.3–0.6 s earlier: a step off a
    /// plateau, not noise or a creep riding on itself.
    private func stoodClear(of value: Double, now: TimeInterval) -> Bool {
        let before = window.filter { $0.time >= now - Self.stepLookback.upperBound - 1e-9 && $0.time <= now - Self.stepLookback.lowerBound }
        guard before.count >= 5, let high = before.map(\.value).max() else { return false }
        return value - high >= Self.settleAbove
    }

    /// The least-squares slope of the filtered value over the last `duration` (raw units per second).
    private func slope(over duration: TimeInterval, now: TimeInterval) -> Double? {
        slope(from: now - duration, to: now)
    }

    /// The least-squares slope of the filtered value between two times; nil with too few samples.
    private func slope(from start: TimeInterval, to end: TimeInterval) -> Double? {
        let samples = window.filter { $0.time >= start - 1e-9 && $0.time <= end + 1e-9 }
        guard samples.count >= 10 else { return nil }
        let n = Double(samples.count)
        let meanT = samples.reduce(0) { $0 + $1.time } / n
        let meanV = samples.reduce(0) { $0 + $1.value } / n
        var sxy = 0.0, sxx = 0.0
        for sample in samples {
            let dt = sample.time - meanT
            sxy += dt * (sample.value - meanV)
            sxx += dt * dt
        }
        return sxx > 0 ? sxy / sxx : nil
    }

    private func recentValues(from start: TimeInterval, to end: TimeInterval) -> [Double] {
        window.filter { $0.time >= start - 1e-9 && $0.time <= end + 1e-9 }.map { $0.value }
    }

    private func recentValues(over duration: TimeInterval, now: TimeInterval) -> [Double] {
        window.filter { $0.time >= now - duration - 1e-9 }.map { $0.value }
    }

    private func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// How long the latest values have stayed within the band, as a share of the window needed.
    private mutating func updateProgress(time: TimeInterval) {
        let needed: TimeInterval
        let band: Double
        switch state {
        case .zeroing(false, false):
            needed = Self.zeroWindow
            band = max(Self.zeroBandMin, Self.zeroBandFraction * (filtered ?? 0))
        case .settling, .tooShaky:
            needed = Self.lockWindow
            band = Self.band(for: netRaw ?? 0)
        case .locked:
            steadyProgress = 1
            return
        default:
            steadyProgress = 0
            return
        }
        guard let latest = window.last else { steadyProgress = 0; return }
        var low = latest.value, high = latest.value, earliest = latest.time
        for sample in window.reversed() {
            low = min(low, sample.value)
            high = max(high, sample.value)
            if high - low > band { break }
            earliest = sample.time
        }
        steadyProgress = min(1, max(0, (latest.time - max(earliest, windowStart ?? earliest)) / needed))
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
        lockedNet = nil
        departureSince = nil
        lightSince = nil
        shown = 0
        recentStates = []
        anchorID = nil
        holdSince = nil
        graceUntil = nil
        settlingSince = nil
        creepLine = nil
        readySince = nil
        steadyProgress = 0
    }

    private mutating func beginTouch(at time: TimeInterval, contacts: Int, ids: [Int]) {
        clearTouch()
        windowStart = time
        anchorID = contacts == 1 ? ids.first : nil
        state = .zeroing(tooHard: false)
    }

    /// The finger that took the zero left while other contacts stay: its zero means nothing now,
    /// and what stays is not a new touch. Nothing is weighed until everything lifts.
    private mutating func anchorLifted() {
        anchorLostCount += 1
        let last = lastTime
        clearTouch()
        lastTime = last
        state = .liftAll
    }

    /// Extra contacts: nothing is weighed and the zero stays as it was. Frame loss still ends the touch.
    private mutating func hold(at time: TimeInterval) {
        lastTime = time
        if case .hold(let paperCup) = state {
            if !paperCup, let holdSince, time - holdSince > Self.holdPaperCupDelay { state = .hold(paperCup: true) }
            return
        }
        holdSince = time
        lockedThisTouch = nil
        lockedNet = nil
        departureSince = nil
        settlingSince = nil
        creepLine = nil
        readySince = nil
        recentStates = []
        steadyProgress = 0
        state = .hold(paperCup: false)
    }

    /// One contact again. With a zero from before, it stays: the filter restarts (the extra contact's
    /// force polluted it) and the load is judged for `holdGrace`. Without one, zero afresh.
    private mutating func resumeFromHold(at time: TimeInterval, ids: [Int]) {
        holdSince = nil
        guard baseline != nil else {
            beginTouch(at: time, contacts: 1, ids: ids)
            return
        }
        medianBuffer = []
        filtered = nil
        window = []
        windowStart = time
        lastTime = nil
        graceUntil = time + Self.holdGrace
        readySince = time
        state = .ready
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
    /// its value; Settling or Over → "Lifted too soon"; Ready → the value locked earlier in
    /// this touch, if any, else Idle.
    private func liftedState() -> ScaleState {
        if case .locked(let grams) = state { return .lifted(last: grams) }
        switch recentStates.first?.state ?? state {
        case .locked(let grams): return .lifted(last: grams)
        case .settling, .tooShaky, .over: return .lifted(last: nil)
        default: return lockedThisTouch.map { .lifted(last: $0) } ?? .idle
        }
    }

    /// True once a departure from Locked or Settling has lasted `liftGuard`.
    private mutating func departed(at time: TimeInterval) -> Bool {
        let since = departureSince ?? time
        departureSince = since
        return time - since >= Self.liftGuard
    }

    private mutating func beginSettling(at time: TimeInterval, net: Double) {
        shown = net
        departureSince = nil
        settlingSince = time
        graceUntil = nil
        creepLine = nil
        state = .settling
    }

    private mutating func step(time: TimeInterval, dt: TimeInterval, value: Double) {
        if value > Self.maxRaw || (netRaw.map { model.isOver(raw: $0) } ?? false) {
            if case .over = state {} else { departureSince = nil }
            // "Over" names no more than the pad can weigh: the limit, or what the raw ceiling leaves
            // above this finger's zero (while calibrating the model has no limit, so only that applies).
            let ceiling = model.grams(forRaw: Self.maxRaw - (baseline ?? 0))
            state = .over(limit: model.limit.isFinite ? min(model.limit, ceiling) : ceiling)
            return
        }
        switch state {
        case .idle, .lifted, .hold, .liftAll:
            break
        case .over:
            guard value < Self.tooHeavyExit, !(netRaw.map { model.isOver(raw: $0, factor: Self.overExitFactor) } ?? false) else { return }
            if let netRaw {
                beginSettling(at: time, net: netRaw)
            } else {
                state = .zeroing(tooHard: false)
            }
        case .zeroing:
            stepZeroing(time: time, value: value)
        case .ready:
            stepReady(time: time, dt: dt, value: value)
        case .settling, .tooShaky:
            guard let net = netRaw else { return }
            if net < Self.readyBelow {
                if departed(at: time) {
                    departureSince = nil
                    settlingSince = nil
                    readySince = time
                    state = .ready
                }
            } else {
                departureSince = nil
                shown = net
                let elapsed = settlingSince.map { time - $0 } ?? 0
                if let line = creepLine, elapsed >= Self.stepWindow,
                   roseQuickly(by: Self.settleAbove + max(0, line.slope) * Self.stepWindow, now: time) {
                    creepLine = nil     // another step (coins one at a time): a load, never a creep
                }
                let trendStart = max(time - elapsed + Self.settleTrendSkip, time - Self.settleTrendSpan)
                let trend = time - trendStart >= Self.lockWindow ? slope(from: trendStart, to: time) : nil
                if isSteady(over: Self.lockWindow, now: time),
                   (slope(over: Self.lockWindow, now: time) ?? 0) <= Self.maxLockSlope, (trend ?? 0) <= Self.maxLockSlope {
                    if holdsZero || standsClearOfCreep(now: time) { lock(now: time) } else { creepRezero(at: time, value: value) }
                } else if !holdsZero, elapsed >= Self.settleTrendSpan, let trend, trend > Self.maxLockSlope,
                          creepLine != nil, !standsClearOfCreep(now: time, slope: trend) {
                    // Still ramping and no clear of the creep it started from: the finger, not an item.
                    creepRezero(at: time, value: value)
                } else if state == .settling, let settlingSince, time - settlingSince >= Self.settleTimeout {
                    state = .tooShaky
                }
            }
        case .locked:
            guard let net = netRaw, let lockedNet else { return }
            guard net < Self.readyBelow || abs(net - lockedNet) > max(3, 0.10 * lockedNet) else {
                departureSince = nil
                return
            }
            guard departed(at: time) else { return }
            departureSince = nil
            if net < Self.readyBelow {
                self.lockedNet = nil
                readySince = time
                state = .ready
            } else {
                beginSettling(at: time, net: net)
            }
        }
    }

    private mutating func stepReady(time: TimeInterval, dt: TimeInterval, value: Double) {
        guard let net = netRaw, let baseline else { return }
        if let graceUntil {
            if time < graceUntil {
                // Right after Hold: the load may have arrived while the extra contact was down, so
                // there was no step to see. Judge on the settled median, without drift.
                if medianBuffer.count >= 5, net >= Self.holdLoadMinimum { beginSettling(at: time, net: net) }
                return
            }
            self.graceUntil = nil
        }
        // A step is judged against the trend before it, so a creep plus noise is not a step.
        let trendEnd = time - Self.stepLookback.lowerBound
        let trend = net > Self.settleAbove ? max(0, slope(from: trendEnd - Self.trendSpan, to: trendEnd) ?? 0) : 0
        if net > Self.settleAbove, roseQuickly(by: Self.settleAbove + trend * Self.stepWindow, now: time),
           stoodClear(of: value - trend * Self.stepLookback.upperBound, now: time) {
            beginSettling(at: time, net: net)
            if let before = median(recentValues(from: time - Self.stepLookback.upperBound, to: trendEnd)) {
                creepLine = (time - Self.stepLookback.upperBound / 2 - Self.stepLookback.lowerBound / 2, before, trend)
            }
        } else if holdsZero {
            return
        } else if let readySince, time - readySince < Self.readyHoldoff {
            return
        } else if net < Self.rezeroBelow, isSteady(over: Self.lockWindow, now: time) {
            self.baseline = value
        } else {
            // A finger relaxing or firming slowly: the zero follows (τ = 2 s).
            self.baseline = baseline + (1 - exp(-dt / Self.driftTau)) * (value - baseline)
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
            let band = max(Self.zeroBandMin, Self.zeroBandFraction * value)
            let timedOut = windowStart.map { time - $0 >= Self.zeroTimeout } ?? false
            if isSteady(over: Self.zeroWindow, now: time, band: band) || timedOut,
               let zero = median(recentValues(over: Self.zeroWindow, now: time)) {
                baseline = zero
                readySince = time
                state = .ready
            }
        }
    }

    /// True unless the last `lockWindow` sits within `stepMinimum` of where the value was heading
    /// before the step out of Ready (a creeping finger whose "step" was noise): the line from the
    /// value before the step, at the slope before it or `slope` (the trend since), whichever is steeper.
    private func standsClearOfCreep(now: TimeInterval, slope trend: Double = 0) -> Bool {
        guard let creepLine, let steady = median(recentValues(over: Self.lockWindow, now: now)) else { return true }
        let expected = creepLine.value + max(creepLine.slope, trend) * (now - Self.lockWindow / 2 - creepLine.time)
        return abs(steady - expected) >= Self.stepMinimum
    }

    /// Settling that turned out to be the finger creeping: its force now is the zero, nothing weighed.
    private mutating func creepRezero(at time: TimeInterval, value: Double) {
        baseline = value
        settlingSince = nil
        creepLine = nil
        readySince = time
        state = .ready
    }

    /// The locked value is the median of the steady window, so one noisy frame cannot set it.
    private mutating func lock(now: TimeInterval) {
        guard let baseline else { return }
        let values = window.filter { $0.time >= now - Self.lockWindow - 1e-9 }.map { $0.value }.sorted()
        guard !values.isEmpty else { return }
        let raw = values[values.count / 2] - baseline
        lockedRaw = raw
        lockedNet = raw
        lockCount += 1
        let grams = model.grams(forRaw: raw)
        lockedThisTouch = grams
        departureSince = nil
        settlingSince = nil
        creepLine = nil
        state = .locked(grams: grams)
    }
}
