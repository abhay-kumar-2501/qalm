import Foundation
import Testing
@testable import QalmScale

@Suite struct ScaleEngineTests {
    private func lockedGrams(_ engine: ScaleEngine) -> Double? {
        if case .locked(let grams) = engine.state { return grams }
        return nil
    }

    // MARK: Extra contacts: a coin the pad takes for a touch (the root cause of the failed calibrations)

    /// Coins dropped into a cup: for a moment the pad sees a second contact whose pressure fades,
    /// then one contact again with the load still on the pad. The old engine dropped the zero on
    /// the second contact and re-zeroed on the way back, with the coins already on, so the
    /// capture was 0. The finger's zero must survive and the load must read as the load.
    @Test func aCoinSeenAsATouchDoesNotResetTheZero() throws {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 8, load: steps([(2.5, 50)]),
                          contacts: { $0 >= 2.8 && $0 < 3.7 ? 2 : 1 },
                          extra: { t in t >= 2.8 && t < 3.7 ? 30 * (1 - (t - 2.8) / 0.9) : 0 }))
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 50) <= 3, "locked \(grams)")
        #expect(abs((engine.lockedRaw ?? 0) - 50) <= 3)
        #expect(engine.lockCount == 1)
    }

    @Test func extraContactsHoldTheNumberAndKeepTheZero() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 2))
        #expect(engine.state == .ready)
        engine.feed(trace(finger: 90, from: 2, duration: 1.5).map { Frame(time: $0.time, raw: $0.raw, contacts: 2) })
        #expect(engine.state == .hold(paperCup: false))
        #expect(engine.reading.grams == nil)
        #expect(engine.lockCount == 0)
        engine.feed(trace(finger: 40, from: 3.5, duration: 1.5))
        #expect(engine.state == .ready)                          // the same zero: no Zeroing in between
        #expect(engine.reading.grams == 0)
        #expect(abs(engine.netRaw ?? 99) < 2.5)
    }

    @Test func overThreeSecondsOfExtraContactAsksForAPaperCup() throws {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2.5, finger: { _ in 40 }))
        engine.feed(synth(from: 2.5, duration: 2.5, load: steps([(2.5, 50)]), contacts: { _ in 2 }, extra: { _ in 10 }))
        #expect(engine.state == .hold(paperCup: false))     // 2.5 s of it
        engine.feed(synth(from: 5, duration: 1.5, load: { _ in 50 }, contacts: { _ in 2 }, extra: { _ in 10 }))
        #expect(engine.state == .hold(paperCup: true))
        #expect(engine.reading.grams == nil)
        engine.feed(synth(from: 6.5, duration: 4, load: { _ in 50 }))
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 50) <= 3)
    }

    @Test func aHoldWithoutAZeroZeroesAfreshWhenItEnds() {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 0.2, contacts: { _ in 2 }))
        #expect(engine.state == .hold(paperCup: false))
        engine.feed(synth(from: 0.2, duration: 2))
        #expect(engine.state == .ready)
    }

    @Test func theAnchorLiftingReZeroesButAnExtraContactComingAndGoingDoesNot() {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2, ids: { _ in [1] }))
        #expect(engine.state == .ready)
        // A coin (id 2) lands and goes; the finger (id 1) stays.
        engine.feed(synth(from: 2, duration: 1, contacts: { _ in 2 }, ids: { _ in [1, 2] }))
        engine.feed(synth(from: 3, duration: 1, ids: { _ in [1] }))
        #expect(engine.anchorLostCount == 0)
        #expect(engine.state == .ready)
        // The finger lifts while the coin (id 2) stays down: the zero is gone, and the coin alone is
        // not a new touch, so nothing is zeroed until everything lifts.
        engine.feed(synth(from: 4, duration: 0.5, contacts: { _ in 2 }, ids: { _ in [1, 2] }))
        engine.feed(synth(from: 4.5, duration: 2, finger: { _ in 20 }, ids: { _ in [2] }))
        #expect(engine.anchorLostCount == 1)
        #expect(engine.state == .liftAll)
        #expect(engine.reading.grams == nil)
        #expect(ScaleCopy.status(.liftAll) == "Lift everything, then rest one finger.")
        engine.ingest(raw: 0, contacts: 0, time: 6.5)
        #expect(engine.state == .idle)
        engine.feed(synth(from: 7, duration: 2, finger: { _ in 20 }, ids: { _ in [3] }))
        #expect(engine.state == .ready)
    }

    // MARK: No phantom weights

    /// A finger creeping 1.5–5 g/s on an empty pad, with ±4 jitter and a 3 g tremor, must never lock.
    /// Up to 3.7 g/s it must not say "Too shaky" either: a creep that noise made look like a step
    /// goes back to Ready. (Seeds 10, 21 and 25 were the hardest in a 50-seed sweep.)
    @Test(arguments: [1.5, 2.0, 3.0, 3.7, 5.0], [1, 2, 3, 10, 21, 25] as [UInt64])
    func aCreepingFingerNeverLocksAPhantomWeight(rate: Double, seed: UInt64) {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2))
        var sawTooShaky = false
        for frame in synth(from: 2, duration: 20, seed: seed, jitter: 4, tremor: 3, finger: { t in 40 + rate * (t - 2) }) {
            engine.ingest(raw: frame.raw, contacts: frame.contacts, time: frame.time)
            if engine.state == .tooShaky { sawTooShaky = true }
        }
        #expect(engine.lockCount == 0, "locked at rate \(rate), seed \(seed)")
        if rate <= 3.7 { #expect(!sawTooShaky, "too shaky at rate \(rate), seed \(seed)") }
    }

    /// The creep checks must not cost a real item: on a finger firming 1 g/s it still locks, near its
    /// weight plus what the finger added since the zero.
    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func anItemOnAFingerFirming1GramASecondStillLocks(seed: UInt64) throws {
        var engine = ScaleEngine()
        var first: Double?
        for frame in synth(duration: 6, seed: seed, tremor: 2, finger: { t in 40 + max(0, t - 2) }, load: steps([(2.5, 50)])) {
            engine.ingest(raw: frame.raw, contacts: frame.contacts, time: frame.time)
            if first == nil, engine.lockCount > 0 { first = engine.lockedRaw }
        }
        let raw = try #require(first)
        #expect(abs(raw - 50) <= 4, "locked \(raw)")
    }

    @Test func aFingerPressing5GramsASecondOnAnEmptyPadNeverLocks() {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2))
        engine.feed(synth(from: 2, duration: 12, finger: { t in 40 + 5 * (t - 2) }))
        #expect(engine.lockCount == 0)
    }

    @Test func aFingerFirmingDuringAHoldIsNotALoad() {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2))
        // 2 s of extra contact while the finger firms 2 g/s (4 g in all), then one contact again.
        engine.feed(synth(from: 2, duration: 2, finger: { t in 40 + 2 * (t - 2) }, contacts: { _ in 2 }, extra: { _ in 8 }))
        engine.feed(synth(from: 4, duration: 6, finger: { _ in 44 }))
        #expect(engine.lockCount == 0)
        #expect(engine.state == .ready)
    }

    @Test func aLoadUnder5GramsAfterAHoldReadsAsNoLoad() {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2))
        engine.feed(synth(from: 2, duration: 1, load: { _ in 4 }, contacts: { _ in 2 }, extra: { _ in 8 }))
        engine.feed(synth(from: 3, duration: 3, load: { _ in 4 }))
        #expect(engine.state == .ready)
    }

    /// A gentle 0.6 s placement is a step (≥ 3 within 0.25 s) and is detected, also when the load
    /// came while an extra contact held the number.
    @Test func aGentlePlacementIsDetected() throws {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 7, load: ramp([(2, 0), (2.6, 50)])))
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 50) <= 3)
    }

    @Test func aPlacementThatStartsDuringAHoldGoesStraightToSettling() throws {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2))
        engine.feed(synth(from: 2, duration: 0.8, load: ramp([(2, 0), (2.6, 50)]), contacts: { _ in 2 }, extra: { _ in 12 }))
        #expect(engine.state == .hold(paperCup: false))
        var sawSettling = false
        for frame in synth(from: 2.8, duration: 5, load: { _ in 50 }) {
            engine.ingest(raw: frame.raw, contacts: 1, time: frame.time)
            if engine.state == .settling { sawSettling = true }
        }
        #expect(sawSettling)
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 50) <= 3)
    }

    // MARK: Locking under real finger noise

    /// A finger drifting 5 g/s may lock (the band grows with the load) or not, but 15 g/s never gets
    /// steady: it must say so after 6 s instead of waiting silently, and show no number.
    @Test func aDriftingFingerAt5GramsASecondLocksOrSaysTooShaky() {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 12, finger: { t in 40 + 5 * max(0, t - 3) }, load: steps([(2.5, 50)])))
        switch engine.state {
        case .locked, .tooShaky: break
        default: Issue.record("neither locked nor too shaky: \(engine.state)")
        }
    }

    @Test func aFingerDrifting15GramsASecondEndsInTooShakyNeverAHang() {
        var engine = ScaleEngine()
        var states: [(Double, ScaleState)] = []
        for frame in synth(duration: 14, finger: { t in 40 + 15 * max(0, t - 3) }, load: steps([(2.5, 50)])) {
            engine.ingest(raw: frame.raw, contacts: 1, time: frame.time)
            states.append((frame.time, engine.state))
        }
        let settledFor6 = states.first { $0.0 >= 2.6 + ScaleEngine.settleTimeout + 0.3 }
        #expect(settledFor6?.1 != .settling, "still settling at \(String(describing: settledFor6))")
        #expect(engine.state == .tooShaky)
        #expect(engine.reading.grams == nil)
        #expect(ScaleCopy.status(.tooShaky).hasPrefix("Too shaky"))
    }

    @Test(arguments: [1, 2, 3, 4] as [UInt64])
    func heavyJitterEitherLocksOrSaysTooShakyWithinSevenSeconds(seed: UInt64) {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2.5 + 7, seed: seed, jitter: 5, tremor: 3, load: steps([(2.5, 50)])))
        if case .locked = engine.state { return }
        #expect(engine.state == .tooShaky, "\(engine.state)")
    }

    @Test func theRingFillsWhileTheValueStaysSteady() {
        var engine = ScaleEngine()
        engine.feed(synth(duration: 2, jitter: 0))
        var progress: [Double] = []
        for frame in synth(from: 2, duration: 2, jitter: 0, load: steps([(2.1, 50)])) {
            engine.ingest(raw: frame.raw, contacts: 1, time: frame.time)
            if engine.state == .settling { progress.append(engine.steadyProgress) }
        }
        #expect(progress.contains { $0 > 0.9 })
        #expect(progress.first ?? 1 < 0.3)
        #expect(engine.reading.progress == 1)
    }

    @Test func aFingerPlusAnItemLocksNearTheItemsWeight() throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 50) <= 3)
        #expect(engine.reading.isStable)
        #expect(engine.lockCount == 1)
        #expect(abs((engine.lockedRaw ?? 0) - 50) <= 3)
    }

    @Test func gainScalesTheReading() throws {
        var engine = ScaleEngine(gain: 1.2)
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 60) <= 4)
        #expect(abs((engine.lockedRaw ?? 0) - 50) <= 3)      // calibration reads the raw step
    }

    /// The original 0 g bug: integer pressure from a wobbling finger never met a 0.4 g std-dev
    /// test, so zeroing never finished. With ±2 jitter it must reach Ready quickly, every seed.
    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
    func zeroingFinishesWithRealisticIntegerJitter(seed: UInt64) {
        var engine = ScaleEngine()
        var readyAt: Double?
        for frame in trace(finger: 40, jitter: 2, duration: 2, seed: seed) {
            engine.ingest(raw: frame.raw, contacts: 1, time: frame.time)
            if readyAt == nil, engine.state == .ready { readyAt = frame.time }
        }
        #expect(readyAt != nil && readyAt! < 1.2, "ready at \(String(describing: readyAt))")
        #expect(engine.reading.grams == 0)
    }

    /// A finger far noisier than expected must still get a zero (after `zeroTimeout`), so the
    /// scale can never stall in "Hold still…" the way it stalled at 0 g before.
    @Test func aVeryShakyFingerStillGetsAZeroAfterTheTimeout() throws {
        var engine = ScaleEngine()
        var readyAt: Double?
        for frame in trace(finger: 40, jitter: 9, duration: 2.5, seed: 3) {
            engine.ingest(raw: frame.raw, contacts: 1, time: frame.time)
            if readyAt == nil, engine.state == .ready { readyAt = frame.time }
        }
        let at = try #require(readyAt)
        #expect(at <= ScaleEngine.zeroTimeout + 0.05)
    }

    /// After a hard press the timeout restarts, so the zero is not taken from the hard press.
    @Test func theZeroIsNotTakenFromAHardPress() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 180, jitter: 0, duration: 2))
        engine.feed(trace(finger: 60, jitter: 0, from: 2, duration: 0.2))
        #expect(engine.state == .zeroing(tooHard: false))
        engine.feed(trace(finger: 60, jitter: 0, from: 2.2, duration: 1))
        #expect(engine.state == .ready)
        engine.feed(trace(finger: 60, jitter: 0, from: 3.2, duration: 0.5))
        #expect(engine.reading.grams == 0)
    }

    @Test func aHardPressAsksToTouchMoreLightly() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 180, duration: 1.5))
        #expect(engine.state == .zeroing(tooHard: true))
        #expect(engine.reading.grams == nil)
        engine.feed(trace(finger: 60, from: 1.5, duration: 1.5))
        #expect(engine.state == .ready)
    }

    @Test func showsNoNumberBeforeTheZeroIsTaken() {
        var engine = ScaleEngine()
        #expect(engine.reading.grams == nil)
        engine.feed(trace(finger: 40, duration: 0.2))
        #expect(engine.state == .zeroing(tooHard: false))
        #expect(engine.reading.grams == nil)
    }

    /// The 0 g-forever bug: after a lift the zero must be retaken from the new touch, whose force
    /// differs, and the kept value must not turn into a fake reading.
    @Test func liftKeepsTheLastValueAndANewTouchZeroesFresh() throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let locked = try #require(lockedGrams(engine))
        engine.ingest(raw: 0, contacts: 0, time: 5.0)
        #expect(engine.state == .lifted(last: locked))
        #expect(engine.reading.grams == locked)
        #expect(engine.reading.isDimmed)
        #expect(engine.net == nil)                       // the baseline is gone

        // A lighter finger comes back: zeroing, then 0 g, not -20 g and not the old value.
        engine.feed(trace(finger: 25, from: 6, duration: 1.5, seed: 9))
        #expect(engine.state == .ready)
        #expect(engine.reading.grams == 0)
        // And a new item reads its own weight.
        engine.feed(trace(finger: 25, item: 20, itemAt: 0, from: 7.5, duration: 2, seed: 10))
        let second = try #require(lockedGrams(engine))
        #expect(abs(second - 20) <= 3)
    }

    @Test func liftingBeforeALockShowsNoNumber() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 2.25))
        #expect(engine.state == .settling)
        engine.ingest(raw: 0, contacts: 0, time: 2.3)
        #expect(engine.state == .lifted(last: nil))
        #expect(engine.reading.grams == nil)
    }

    @Test func liftingAnEmptyPadGoesIdle() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 2))
        engine.ingest(raw: 0, contacts: 0, time: 2)
        #expect(engine.state == .idle)
        #expect(engine.reading.grams == nil)
    }

    @Test func noFrameForAWhileCountsAsALift() throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let locked = try #require(lockedGrams(engine))
        let last = 5 - 1.0 / 125
        engine.tick(now: last + 0.2)
        #expect(engine.state == .locked(grams: locked))
        engine.tick(now: last + 0.31)
        #expect(engine.state == .lifted(last: locked))
    }

    @Test func outOfRangeHidesTheNumberUntilItComesOff() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 600, itemAt: 2, duration: 3))
        #expect(engine.state == .over(limit: 300))
        #expect(engine.reading.grams == nil)
        engine.feed(trace(finger: 40, item: 100, itemAt: 0, from: 3, duration: 2))
        if case .locked(let grams) = engine.state {
            #expect(abs(grams - 100) <= 5)
        } else {
            Issue.record("expected a lock after leaving too heavy, got \(engine.state)")
        }
    }

    @Test func theZeroFollowsAFingerRelaxingSlowly() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 2))
        #expect(engine.state == .ready)
        // 40 → 37 over 6 s, a relaxing finger.
        var generator = SplitMix(seed: 3)
        for i in 0..<(6 * 125) {
            let t = 2 + Double(i) / 125
            let raw = (40 - 3 * Double(i) / 750).rounded() + Double(generator.int(in: -1...1))
            engine.ingest(raw: raw, contacts: 1, time: t)
            #expect(engine.state == .ready, "left ready at \(t)")
        }
        #expect(engine.reading.grams == 0)
        #expect(abs(engine.net ?? 99) < 2.5)
    }

    @Test func aSteadyNegativeNetReZeroes() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 2))
        engine.feed(trace(finger: 34, from: 2, duration: 2))
        #expect(engine.state == .ready)
        #expect(abs(engine.net ?? 99) < 1.5)
    }

    /// Calibration's return-to-zero check: with `holdsZero` the zero neither follows a relaxing
    /// finger nor re-zeroes on a steady negative net, so the change stays visible.
    @Test func holdingTheZeroKeepsARelaxedFingerVisible() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 2))
        #expect(engine.state == .ready)
        engine.holdsZero = true
        engine.feed(trace(finger: 30, from: 2, duration: 4))
        #expect(engine.state == .ready)
        #expect(abs((engine.netRaw ?? 0) + 10) < 1.5, "\(String(describing: engine.netRaw))")
        engine.reset()
        #expect(engine.holdsZero)                                              // kept, like the model
    }

    /// While calibrating the model has no limit; past the raw ceiling the state must still carry a
    /// number the panel can show (formatting `.infinity` used to crash).
    @Test func calibratingPastTheRawCeilingReportsTheCeiling() {
        var engine = ScaleEngine(model: .calibrating)
        engine.feed(trace(finger: 40, item: 600, itemAt: 2, duration: 3))
        // What the raw ceiling leaves above the finger's zero of about 40.
        guard case .over(let limit) = engine.state else { Issue.record("\(engine.state)"); return }
        #expect(limit.isFinite && abs(limit - (ScaleEngine.maxRaw - 40)) <= 3, "\(limit)")
        #expect(ScaleCopy.status(engine.state).hasPrefix("Over 4"))
        #expect(ScaleCopy.status(engine.state, unit: .ounces).hasSuffix(" oz. Take it off."))
    }

    /// "Over" never names more than the pad can weigh: at gain 0.6 with a 150-raw finger the raw
    /// ceiling leaves (500 − 150) × 0.6 = 210 g, so a 220 g load is "Over 210 g", not "Over 300 g".
    @Test func overNamesNoMoreThanTheRawCeilingAllows() {
        let model = ScaleModel.linear(gain: 0.6, limit: 300)
        var engine = ScaleEngine(model: model)
        engine.feed(trace(finger: 140, jitter: 0, duration: 2))
        engine.feed(trace(finger: 140, jitter: 0, item: 220 / 0.6, itemAt: 0, from: 2, duration: 2))
        guard case .over(let limit) = engine.state else { Issue.record("\(engine.state)"); return }
        #expect(abs(limit - (ScaleEngine.maxRaw - 140) * 0.6) < 1, "\(limit)")
        #expect(model.shownLimit == (ScaleEngine.maxRaw - ScaleEngine.maxZeroRaw) * 0.6)      // "up to 210 g"
        #expect(ScaleModel.uncalibrated.shownLimit == 300)
        // A calibration at gain 0.6 says "up to 210 g", the most any zero the pad accepts leaves.
        let record = CalibrationRecord(points: [CalibrationPoint(raw: 50 / 0.6, grams: 50), CalibrationPoint(raw: 100 / 0.6, grams: 100)],
                                       item: "US nickel", itemGrams: 5, perStep: 10, date: Date(timeIntervalSince1970: 0))
        #expect(record.model.limit == 300)
        #expect(abs(record.rangeLimit - 210) < 0.01 && record.rangeLimit <= limit + 0.01, "\(record.rangeLimit)")
    }

    @Test func formattingAnyValueNeverTraps() {
        for unit in ScaleUnit.allCases {
            for value in [Double.infinity, -.infinity, .nan] { #expect(unit.format(value) == "—", "\(unit) \(value)") }
        }
        #expect(ScaleUnit.grams.format(1e20) == "1000000 g")
        #expect(ScaleUnit.grams.format(.greatestFiniteMagnitude) == "1000000 g")
    }

    @Test func aLockIgnoresSmallDriftAndFollowsRealChange() throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let locked = try #require(lockedGrams(engine))
        engine.feed(trace(finger: 42, item: 50, itemAt: -1, from: 5, duration: 2))  // finger drifts 2 g
        #expect(engine.state == .locked(grams: locked))
        engine.feed(trace(finger: 40, item: 80, itemAt: 0, from: 7, duration: 2))   // more goes on
        let more = try #require(lockedGrams(engine))
        #expect(abs(more - 80) <= 4)
        engine.feed(trace(finger: 40, from: 9, duration: 1.5))                       // all of it off
        #expect(engine.state == .ready)
    }

    @Test func uncalibratedReadingsStopAt300Grams() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 350, itemAt: 2, duration: 4))     // raw 390: under maxRaw, over the cap
        #expect(engine.state == .over(limit: 300))
        #expect(engine.reading.grams == nil)
        engine.feed(trace(finger: 40, item: 250, itemAt: 0, from: 4, duration: 3))
        if case .locked(let grams) = engine.state { #expect(abs(grams - 250) <= 8) } else {
            Issue.record("expected a lock, got \(engine.state)")
        }
    }

    @Test func tareZeroesWithAContainerOnThePad() throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 30, itemAt: 2, duration: 4))
        #expect(lockedGrams(engine) != nil)
        engine.tare()
        #expect(engine.state == .ready)
        #expect(engine.reading.grams == 0)
        engine.feed(trace(finger: 70, item: 20, itemAt: 0.5, from: 4, duration: 2.5))
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 20) <= 3)
    }

    @Test func tareDoesNothingWithoutAFinger() {
        var engine = ScaleEngine()
        engine.tare()
        #expect(engine.state == .idle)
    }

    // MARK: A firming finger (no phantom weight)

    /// A finger slowly pressing harder on an empty pad outruns a slow follower; it must never
    /// leave Ready or lock, because only a fast step counts as an item. An item afterwards still
    /// weighs.
    @Test(arguments: [1.0, 2.5])
    func aFingerSlowlyPressingHarderNeverLocksAPhantomWeight(rate: Double) throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 2))
        #expect(engine.state == .ready)
        var generator = SplitMix(seed: 5)
        var leftReady: Double?
        for i in 0..<(10 * 125) {
            let t = 2 + Double(i) / 125
            let raw = (40 + rate * Double(i) / 125).rounded() + Double(generator.int(in: -2...2))
            engine.ingest(raw: raw, contacts: 1, time: t)
            if leftReady == nil, engine.state != .ready { leftReady = t }
        }
        #expect(leftReady == nil, "left ready at \(String(describing: leftReady))")
        #expect(engine.lockCount == 0)
        let finger = 40 + rate * 10
        engine.feed(trace(finger: finger, item: 30, itemAt: 2, from: 12, duration: 5, seed: 6))
        let grams = try #require(lockedGrams(engine))
        #expect(abs(grams - 30) <= 4)
    }

    // MARK: One finger only

    private func twoContacts(_ frames: [Frame]) -> [Frame] {
        frames.map { Frame(time: $0.time, raw: $0.raw, contacts: 2) }
    }

    @Test func aSecondContactDuringZeroingBlocksTheZero() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 0.2))
        engine.feed(twoContacts(trace(finger: 60, from: 0.2, duration: 2)))
        #expect(engine.state == .hold(paperCup: false))
        #expect(engine.net == nil)
        #expect(engine.reading.grams == nil)
    }

    @Test func aSecondContactAfterALockHidesTheNumberAndALiftKeepsNothing() throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        _ = try #require(lockedGrams(engine))
        engine.feed(twoContacts(trace(finger: 130, from: 5, duration: 0.5)))
        #expect(engine.state == .hold(paperCup: false))
        #expect(engine.reading.grams == nil)
        engine.ingest(raw: 0, contacts: 0, time: 5.5)
        #expect(engine.state == .idle)
        #expect(engine.reading.grams == nil)
    }

    // MARK: Realistic lift-off

    /// A real lift: the touching pressure ramps to 0 over `ramp` frames (4 is typical, 12 a slow
    /// lift of about 0.1 s), 3 frames have a breaking contact but no force, then no contact.
    private func realisticLift(from raw: Double, at start: Double, ramp: Int = 4) -> [Frame] {
        let down = (1...ramp).map { i in
            Frame(time: start + Double(i - 1) / 125, raw: (raw * Double(ramp - i) / Double(ramp)).rounded(), contacts: 1)
        }
        let breaking = (ramp..<(ramp + 3)).map { i in Frame(time: start + Double(i) / 125, raw: 0, contacts: 1) }
        return down + breaking + [Frame(time: start + Double(ramp + 3) / 125, raw: 0, contacts: 0)]
    }

    @Test(arguments: [4, 12])
    func aRealisticLiftKeepsTheLockedValueWithoutAZeroFlash(ramp: Int) throws {
        var engine = ScaleEngine()
        let frames = trace(finger: 40, item: 50, itemAt: 2, duration: 5)
        engine.feed(frames)
        let locked = try #require(lockedGrams(engine))
        var shown: [Double?] = []
        for frame in realisticLift(from: frames.last!.raw, at: 5, ramp: ramp) {
            engine.ingest(raw: frame.raw, contacts: frame.contacts, time: frame.time)
            shown.append(engine.reading.grams)
        }
        #expect(engine.state == .lifted(last: locked))
        #expect(shown.allSatisfy { ($0 ?? 0) > 1 }, "shown: \(shown)")
    }

    @Test(arguments: [4, 12])
    func aRealisticLiftWhileSettlingIsLiftedTooSoon(ramp: Int) {
        var engine = ScaleEngine()
        let frames = trace(finger: 40, item: 50, itemAt: 2, duration: 2.3)
        engine.feed(frames)
        #expect(engine.state == .settling)
        var states: [ScaleState] = []
        for frame in realisticLift(from: frames.last!.raw, at: 2.3, ramp: ramp) {
            engine.ingest(raw: frame.raw, contacts: frame.contacts, time: frame.time)
            states.append(engine.state)
        }
        #expect(engine.state == .lifted(last: nil))
        #expect(!states.contains(.ready) && !states.contains(.idle), "states: \(states)")
    }

    @Test func aContactWithoutForceIsNotATouch() {
        var engine = ScaleEngine()
        engine.ingest(raw: 0, contacts: 1, time: 0)
        #expect(engine.state == .idle)
        #expect(engine.reading.grams == nil)
    }

    // MARK: Zeroing details

    /// The zero's steadiness band is in raw units, so a calibration gain neither loosens nor
    /// tightens it: a gain of 2 still zeroes as fast as the default.
    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
    func theZeroBandIgnoresTheGain(seed: UInt64) {
        var engine = ScaleEngine(gain: 2)
        var readyAt: Double?
        for frame in trace(finger: 40, jitter: 4, duration: 2, seed: seed) {
            engine.ingest(raw: frame.raw, contacts: 1, time: frame.time)
            if readyAt == nil, engine.state == .ready { readyAt = frame.time }
        }
        #expect(readyAt != nil && readyAt! < 1.0, "ready at \(String(describing: readyAt))")
    }

    @Test func aFingerTooLightToRegisterIsAskedToPressMore() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 3, jitter: 0, duration: 0.4))
        #expect(engine.state == .zeroing(tooHard: false))
        engine.feed(trace(finger: 3, jitter: 0, from: 0.4, duration: 0.4))
        #expect(engine.state == .zeroing(tooHard: false, tooLight: true))
        engine.feed(trace(finger: 30, from: 0.8, duration: 1.5))
        #expect(engine.state == .ready)
    }
}
