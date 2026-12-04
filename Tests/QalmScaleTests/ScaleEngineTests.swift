import Foundation
import Testing
@testable import QalmScale

@Suite struct ScaleEngineTests {
    private func lockedGrams(_ engine: ScaleEngine) -> Double? {
        if case .locked(let grams) = engine.state { return grams }
        return nil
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

    @Test func tooHeavyHidesTheNumberUntilItComesOff() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 600, itemAt: 2, duration: 3))
        #expect(engine.state == .tooHeavy)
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

    @Test func aThumbLandingWhileReadyShowsNoNumberUntilOneFingerZeroesAgain() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 2))
        #expect(engine.state == .ready)
        engine.feed(twoContacts(trace(finger: 90, from: 2, duration: 1.5)))
        #expect(engine.state == .tooManyContacts)
        #expect(engine.reading.grams == nil)
        #expect(engine.lockCount == 0)
        engine.feed(trace(finger: 40, from: 3.5, duration: 0.2))
        #expect(engine.state == .zeroing(tooHard: false))
        engine.feed(trace(finger: 40, from: 3.7, duration: 1.5))
        #expect(engine.state == .ready)
        #expect(engine.reading.grams == 0)
    }

    @Test func aSecondContactDuringZeroingBlocksTheZero() {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, duration: 0.2))
        engine.feed(twoContacts(trace(finger: 60, from: 0.2, duration: 2)))
        #expect(engine.state == .tooManyContacts)
        #expect(engine.net == nil)
        #expect(engine.reading.grams == nil)
    }

    @Test func aSecondContactAfterALockKeepsNothing() throws {
        var engine = ScaleEngine()
        engine.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        _ = try #require(lockedGrams(engine))
        engine.feed(twoContacts(trace(finger: 130, from: 5, duration: 0.5)))
        #expect(engine.state == .tooManyContacts)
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
