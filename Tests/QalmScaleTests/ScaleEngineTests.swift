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
}
