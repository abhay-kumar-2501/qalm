import Foundation
import Testing
@testable import QalmScale

/// Spec 9.7 item 7: recorded frame files for tare, a step to 20 g, drift, contact loss and
/// saturation produce the expected state sequence and values.
@Suite struct ScaleSignalTests {
    @Test func tareFileSettlesThenTaresWithinTwoSeconds() throws {
        let readings = try Frames.replay("tare.csv")
        #expect(readings.phaseSequence == [.settling, .tared])
        let tared = try #require(readings.first { $0.phase == .tared })
        #expect(tared.time <= 2.0)
        // Stays at zero (within ±1 g) for the rest of the finger-only trace.
        for reading in readings where reading.phase == .tared { #expect(abs(reading.net) < 1.0) }
        // The finger's force became the zero.
        #expect(abs((readings.last?.tare ?? 0) - 35) < 1.0)
    }

    @Test func stepToTwentyGramsReadsTwentyAndIsStable() throws {
        let readings = try Frames.replay("step20.csv")
        #expect(readings.phaseSequence == [.settling, .tared, .weighing, .stable])
        let last = try #require(readings.last)
        #expect(last.isStable)
        #expect(abs(last.net - 20) < 0.5)
        // The overshoot never makes it stable on the wrong value.
        for reading in readings where reading.isStable { #expect(abs(reading.net - 20) < 1.0) }
    }

    @Test func slowDriftNeverReadsAsWeight() throws {
        let readings = try Frames.replay("drift.csv")
        #expect(readings.phaseSequence == [.settling, .tared])
        for reading in readings where reading.phase == .tared { #expect(abs(reading.net) < 0.8) }
        // The tare followed the finger down from 40 towards 38.
        let tare = try #require(readings.last?.tare)
        #expect(tare < 39)
    }

    @Test func contactLossReturnsToNoContactAndForgetsTheTare() throws {
        var processor = ScaleProcessor()
        let readings = try Frames.load("contactloss.csv").map { processor.ingest($0.sample) }
        // After a lift-off the finger coming back is not zeroed by itself: the item may still be
        // on the pad, and zeroing it away is what made the scale read 0 g for good.
        #expect(readings.phaseSequence == [.settling, .tared, .weighing, .stable, .noContact, .settling])
        let lost = try #require(readings.first { $0.phase == .noContact })
        #expect(lost.tare == nil)
        #expect(lost.net == 0)
        #expect(processor.needsTare)
        #expect(readings.last?.tare == nil)
        // Tare with the finger alone makes the new finger force the new zero.
        processor.retare()
        #expect(!processor.needsTare)
        #expect(abs((processor.tare ?? 0) - 30) < 1.0)
    }

    /// The user's bug: the finger rests (auto-zero), lifts to place the item, comes back. Before
    /// the fix the processor zeroed finger + item and read 0 g; now it waits for Tare.
    @Test func fingerReturningWithTheItemOnThePadIsNeverZeroedAway() {
        var p = ScaleProcessor()
        for sample in syntheticTrace(finger: 35, step: 0, duration: 2) { p.ingest(sample) }
        #expect(p.phase == .tared)
        p.ingest(ScaleSample(time: 2.0, raw: 0, contacts: 0))          // lift-off
        #expect(p.phase == .noContact && p.needsTare)
        // Finger back with a 20 g item already on the pad, steady for 3 s.
        for sample in syntheticTrace(finger: 55, step: 0, duration: 3) {
            p.ingest(ScaleSample(time: 2.1 + sample.time, raw: sample.raw, contacts: 1))
        }
        #expect(p.phase == .settling)
        #expect(p.tare == nil)
        #expect(p.last.settleProgress == 0)
    }

    @Test func tareAfterLiftOffThenItemReadsItsWeight() {
        var p = ScaleProcessor()
        for sample in syntheticTrace(finger: 35, step: 0, duration: 2) { p.ingest(sample) }
        p.ingest(ScaleSample(time: 2.0, raw: 0, contacts: 0))
        for sample in syntheticTrace(finger: 38, step: 0, duration: 1) {
            p.ingest(ScaleSample(time: 2.1 + sample.time, raw: sample.raw, contacts: 1))
        }
        p.retare()
        #expect(p.phase == .tared)
        for sample in syntheticTrace(finger: 38, step: 20, stepAt: 0.2, duration: 3) {
            p.ingest(ScaleSample(time: 3.2 + sample.time, raw: sample.raw, contacts: 1))
        }
        #expect(p.phase == .stable)
        #expect(abs(p.last.net - 20) < 0.6)
    }

    @Test func aContactlessFrameBeforeAnyTouchNeedsNoTare() {
        var p = ScaleProcessor()
        p.ingest(ScaleSample(time: 0, raw: 0, contacts: 0))
        #expect(!p.needsTare)
        for sample in syntheticTrace(finger: 35, step: 0, duration: 2) { p.ingest(sample) }
        #expect(p.phase == .tared)
    }

    /// Live grams within about 100 ms: at the trackpad's 125 Hz, an instant 20 g step shows at
    /// least three quarters of its weight 100 ms later.
    @Test func aStepShowsWithinAHundredMilliseconds() {
        var p = ScaleProcessor()
        let hz = 125.0
        var t = 0.0
        while t < 2 { p.ingest(ScaleSample(time: t, raw: 35, contacts: 1)); t += 1 / hz }
        #expect(p.phase == .tared)
        let stepAt = t
        var reading = p.last
        while t <= stepAt + 0.1 + 1e-9 { reading = p.ingest(ScaleSample(time: t, raw: 55, contacts: 1)); t += 1 / hz }
        #expect(reading.net >= 15, "net \(reading.net) g 100 ms after a 20 g step")
    }

    @Test func saturationShowsOverRangeWithNoNumberAndRecovers() throws {
        let readings = try Frames.replay("saturation.csv")
        let sequence = readings.phaseSequence
        #expect(sequence.contains(.overRange))
        let over = readings.filter { $0.phase == .overRange }
        #expect(!over.isEmpty)
        #expect(over.allSatisfy { $0.net == 0 && !$0.isStable })
        #expect(sequence.last != .overRange)
        #expect(readings.last?.phase == .stable)
        // 90 raw with a 35 tare reads 55.
        #expect(abs((readings.last?.net ?? 0) - 55) < 1.0)
    }

    @Test func overRangeHasHysteresis() {
        var config = ScaleConfig()
        config.maxRaw = 100
        var p = ScaleProcessor(config: config)
        var t = 0.0
        func feed(_ raw: Double, _ seconds: Double) {
            for _ in 0..<Int(seconds * 100) { p.ingest(ScaleSample(time: t, raw: raw, contacts: 1)); t += 0.01 }
        }
        feed(40, 2)
        feed(150, 1)
        #expect(p.phase == .overRange)
        feed(98, 1)                      // under the limit, over 95% of it: still over range
        #expect(p.phase == .overRange)
        feed(60, 2)
        #expect(p.phase != .overRange)
    }

    @Test func medianOfNineRejectsASingleSpike() {
        var p = ScaleProcessor()
        var t = 0.0
        var maxSeen = 0.0
        for i in 0..<300 {
            let raw = i == 150 ? 250.0 : 35.0
            let reading = p.ingest(ScaleSample(time: t, raw: raw, contacts: 1))
            maxSeen = max(maxSeen, reading.filtered)
            t += 0.01
        }
        #expect(maxSeen < 36)
        #expect(p.phase != .overRange)
    }

    @Test func exponentialAverageFollowsAStepWithAlphaPointTwo() {
        var p = ScaleProcessor()
        // Fill the median window with 0 then jump to 100: after the median flips, the EMA moves 20% per frame.
        for i in 0..<20 { p.ingest(ScaleSample(time: Double(i) * 0.01, raw: 0, contacts: 1)) }
        var values: [Double] = []
        for i in 0..<12 { values.append(p.ingest(ScaleSample(time: 0.2 + Double(i) * 0.01, raw: 100, contacts: 1)).filtered) }
        // The 9-frame median needs 5 new frames to flip, so the first four stay at 0.
        #expect(values[0..<4].allSatisfy { $0 == 0 })
        #expect(abs(values[4] - 20) < 1e-9)
        #expect(abs(values[5] - 36) < 1e-9)
    }

    @Test func stabilityNeedsAFullWindowAndSmallDeviation() {
        let flat = (0..<60).map { Stability.Point(time: Double($0) * 0.01, value: 50) }
        #expect(Stability.isStable(flat, window: 0.6, gain: 1, reading: 50, floorGrams: 0.4, fraction: 0.02))
        // Too short a span.
        #expect(!Stability.isStable(Array(flat.prefix(20)), window: 0.6, gain: 1, reading: 50, floorGrams: 0.4, fraction: 0.02))
        // A wobble of ±2 g on 20 g fails: the limit is max(0.4, 0.4) = 0.4.
        let wobble = (0..<60).map { Stability.Point(time: Double($0) * 0.01, value: 20 + ($0 % 2 == 0 ? 2 : -2)) }
        #expect(!Stability.isStable(wobble, window: 0.6, gain: 1, reading: 20, floorGrams: 0.4, fraction: 0.02))
        // The same wobble on 400 g passes: 2% of 400 is 8.
        let heavy = (0..<60).map { Stability.Point(time: Double($0) * 0.01, value: 400 + ($0 % 2 == 0 ? 2 : -2)) }
        #expect(Stability.isStable(heavy, window: 0.6, gain: 1, reading: 400, floorGrams: 0.4, fraction: 0.02))
    }

    @Test func retareMakesTheCurrentLoadZero() {
        var p = ScaleProcessor()
        for sample in syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 6) { p.ingest(sample) }
        #expect(p.phase == .stable)
        p.retare()
        #expect(p.phase == .tared)
        let reading = p.ingest(ScaleSample(time: 6.01, raw: 55, contacts: 1))
        #expect(abs(reading.net) < 1)
    }

    @Test func gainScalesTheNetReading() {
        var config = ScaleConfig()
        config.gain = 0.8
        var p = ScaleProcessor(config: config)
        for sample in syntheticTrace(finger: 35, step: 25, stepAt: 3, duration: 7) { p.ingest(sample) }
        #expect(p.phase == .stable)
        #expect(abs(p.last.net - 20) < 0.5)
    }

    @Test func objectRemovedReturnsToTared() {
        var p = ScaleProcessor()
        var t = 0.0
        func feed(_ raw: Double, _ seconds: Double) {
            for _ in 0..<Int(seconds * 100) { p.ingest(ScaleSample(time: t, raw: raw, contacts: 1)); t += 0.01 }
        }
        feed(35, 2); feed(55, 2)
        #expect(p.phase == .stable)
        feed(35.3, 1)
        #expect(p.phase == .tared)
        #expect(abs(p.last.net) < 1)
    }
}

@Suite struct ScaleFormatTests {
    @Test func resolutionIsTenthsUnderOneHundredGramsAndWholeAbove() {
        #expect(ScaleDigits.format(grams: 23.44, unit: .grams).text == "23.4")
        #expect(ScaleDigits.format(grams: 99.96, unit: .grams).text == "100.0")
        #expect(ScaleDigits.format(grams: 150.4, unit: .grams).text == "150")
        #expect(ScaleDigits.format(grams: 0, unit: .grams).text == "0.0")
    }

    @Test func lastDigitIsSplitOffForDimming() {
        let digits = ScaleDigits.format(grams: 23.4, unit: .grams)
        #expect(digits.lead == "23.")
        #expect(digits.last == "4")
        #expect(digits.unit == "g")
    }

    @Test func negativeZeroIsNeverShown() {
        #expect(ScaleDigits.format(grams: -0.04, unit: .grams).text == "0.0")
    }

    @Test func ouncesUseTwoDecimals() {
        let digits = ScaleDigits.format(grams: 28.349523125, unit: .ounces)
        #expect(digits.text == "1.00")
        #expect(digits.unit == "oz")
    }

    @Test func copyText() {
        #expect(ScaleText.reading(grams: 23.4, unit: .grams) == "23.4 g")
    }

    @Test func csvQuotesNamesAndKeepsGramsAndTime() {
        let entries = [ScaleText.LogEntry(name: "Tea, loose", grams: 12.34, date: Date(timeIntervalSince1970: 0)),
                       ScaleText.LogEntry(name: "He said \"hi\"", grams: 5, date: Date(timeIntervalSince1970: 60))]
        let csv = ScaleText.csv(entries, dateFormatter: { String(Int($0.timeIntervalSince1970)) })
        #expect(csv == "name,grams,time,plus_minus,calibrated\n\"Tea, loose\",12.3,0,,no\n\"He said \"\"hi\"\"\",5.0,60,,no\n")
    }

    @Test func unitToggleCycles() {
        #expect(ScaleUnit.grams.next == .ounces)
        #expect(ScaleUnit.ounces.next == .carats)
        #expect(ScaleUnit.carats.next == .grams)
    }
}

@Suite struct ScalePlacementTests {
    let visible = CGRect(x: 0, y: 0, width: 1470, height: 923)

    @Test func landingZoneSitsUnderThePointer() {
        let origin = ScalePlacement.origin(pointer: CGPoint(x: 700, y: 400), zoneCenter: CGPoint(x: 220, y: 104),
                                           panelSize: CGSize(width: 440, height: 380), visible: visible)
        #expect(origin == CGPoint(x: 480, y: 296))
    }

    @Test func clampsToTheVisibleFrame() {
        let corner = ScalePlacement.origin(pointer: CGPoint(x: 10, y: 5), zoneCenter: CGPoint(x: 220, y: 104),
                                           panelSize: CGSize(width: 440, height: 380), visible: visible)
        #expect(corner == CGPoint(x: 0, y: 0))
        let top = ScalePlacement.origin(pointer: CGPoint(x: 1460, y: 920), zoneCenter: CGPoint(x: 220, y: 104),
                                        panelSize: CGSize(width: 440, height: 380), visible: visible)
        #expect(top == CGPoint(x: 1030, y: 543))
    }
}

@MainActor @Suite struct ScaleTapeTests {
    @Test func ticksCoverTheSpanWithMajorsEveryTenGrams() {
        let ticks = ScaleTape.ticks(around: 23.4, halfSpan: 20)
        #expect(ticks.first?.grams == 4)
        #expect(ticks.last?.grams == 42)
        #expect(ticks.filter(\.major).map(\.grams) == [10, 20, 30, 40])
    }
}
