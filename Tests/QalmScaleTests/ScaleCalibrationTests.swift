import Foundation
import Testing
@testable import QalmScale

@Suite struct ScaleCalibrationTests {
    @Test func gainIsLeastSquaresThroughTheOrigin() throws {
        // known = 0.8 x raw exactly.
        let exact = [CalibrationPoint(known: 5, raw: 6.25), CalibrationPoint(known: 10, raw: 12.5)]
        #expect(abs(try #require(ScaleFit.gain(exact)) - 0.8) < 1e-12)
        // sum(known x raw) / sum(raw squared) for a noisy pair, by hand: (5x6 + 10x13) / (36 + 169) = 160/205.
        let noisy = [CalibrationPoint(known: 5, raw: 6), CalibrationPoint(known: 10, raw: 13)]
        #expect(abs(try #require(ScaleFit.gain(noisy)) - 160.0 / 205.0) < 1e-12)
    }

    @Test func residualsAndWorstCase() {
        let points = [CalibrationPoint(known: 5, raw: 6), CalibrationPoint(known: 10, raw: 13)]
        let gain = 160.0 / 205.0
        let residuals = ScaleFit.residuals(points, gain: gain)
        #expect(abs(residuals[0] - (5 - gain * 6)) < 1e-12)
        let calibration = ScaleCalibration(engine: .contactForce, gain: gain, points: points, date: Date(), osBuild: "x")
        #expect(abs(calibration.worstResidual - residuals.map(abs).max()!) < 1e-12)
        #expect(calibration.range == 5...10)
    }

    @Test func nonsenseGainIsRefused() {
        #expect(ScaleFit.gain([]) == nil)
        #expect(ScaleFit.gain([CalibrationPoint(known: 5, raw: 0)]) == nil)
        #expect(ScaleFit.gain([CalibrationPoint(known: 500, raw: 1)]) == nil)        // gain 500
        #expect(ScaleFit.gain([CalibrationPoint(known: 0.1, raw: 50)]) == nil)       // gain 0.002
    }

    @Test func repeatabilityLimitsAreTenAndTwentyFivePercent() {
        if case .ok(let difference) = ScaleFit.repeatability(10, 9.1, engine: .contactForce) {
            #expect(abs(difference - 0.09) < 1e-9)
        } else {
            Issue.record("9% apart must pass on the contact engine")
        }
        if case .rejected(let reason) = ScaleFit.repeatability(10, 8.9, engine: .contactForce) {
            #expect(reason.contains("11%"))
            #expect(reason.contains("10%"))
        } else {
            Issue.record("11% apart must be rejected on the contact engine")
        }
        // The same pair passes on the fallback engine.
        if case .ok = ScaleFit.repeatability(10, 8.9, engine: .pressureEvent) {} else { Issue.record("25% limit expected") }
        if case .rejected = ScaleFit.repeatability(10, 7.0, engine: .pressureEvent) {} else { Issue.record("30% must fail") }
    }

    @Test func aMassThatBarelyRegisteredIsRejectedNotFitted() {
        if case .rejected = ScaleFit.repeatability(0.1, 0.2, engine: .contactForce) {} else { Issue.record("expected rejection") }
    }

    @Test func staleCalibrationAsksForARecheck() {
        let c = ScaleCalibration(engine: .contactForce, gain: 1, points: [], date: Date(), osBuild: "25F84")
        #expect(!c.needsRecheck(currentBuild: "25F84"))
        #expect(c.needsRecheck(currentBuild: "25F90"))
    }

    @Test func calibrationRoundTripsThroughJSON() throws {
        let c = ScaleCalibration(engine: .pressureEvent, deviceFamilyID: 110, gain: 0.82,
                                 points: [CalibrationPoint(known: 5, raw: 6.1)], date: Date(timeIntervalSince1970: 1_700_000_000),
                                 osBuild: "25F84")
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(ScaleCalibration.self, from: data) == c)
    }

    @Test func referenceMassesAreTheOfficialWeights() {
        let byName = Dictionary(uniqueKeysWithValues: ReferenceMass.all.map { ($0.name, $0.grams) })
        #expect(byName["US nickel"] == 5.000)
        #expect(byName["US quarter"] == 5.670)
        #expect(byName["US dime"] == 2.268)
        #expect(byName["Euro 2"] == 8.50)
        #expect(byName["UK £1 (2017 on)"] == 8.75)
        #expect(byName["Custom"] == .some(nil))
        #expect(ReferenceMass.all.count == 9)
    }
}

@Suite struct CalibrationFlowTests {
    private func flow(_ engine: ScaleEngine = .contactForce) -> CalibrationFlow {
        CalibrationFlow(engine: engine, osBuild: "25F84")
    }

    @Test func fullPathTareMassRepeatReviewFinish() {
        var f = flow()
        #expect(f.step == .tare)
        f.tareConfirmed()
        #expect(f.step == .placeMass)
        f.capture(known: 5, raw: 6.2)
        #expect(f.step == .repeatMass(known: 5))
        f.capture(known: 5, raw: 6.3)
        #expect(f.step == .review)
        f.finish()
        guard case .finished(let calibration) = f.step else { Issue.record("expected finished, got \(f.step)"); return }
        #expect(calibration.points.count == 2)
        #expect(abs(calibration.gain - (5 * 6.2 + 5 * 6.3) / (6.2 * 6.2 + 6.3 * 6.3)) < 1e-12)
        #expect(calibration.osBuild == "25F84")
    }

    @Test func aMassThatDoesNotRepeatRejectsTheWholeCalibration() {
        var f = flow()
        f.tareConfirmed()
        f.capture(known: 5, raw: 6.0)
        f.capture(known: 5, raw: 4.0)
        guard case .rejected(let reason) = f.step else { Issue.record("expected rejection"); return }
        #expect(reason.contains("apart"))
        #expect(f.points.isEmpty)
    }

    @Test func upToFivePointsMayBeAdded() {
        var f = flow()
        f.tareConfirmed()
        f.capture(known: 5, raw: 6)
        f.capture(known: 5, raw: 6)
        for k in 1...3 {
            #expect(f.canAddPoint)
            f.addAnother()
            #expect(f.step == .placeMass)
            f.capture(known: Double(5 * (k + 1)), raw: Double(6 * (k + 1)))
            #expect(f.step == .review)
        }
        #expect(f.points.count == 5)
        #expect(!f.canAddPoint)
        f.addAnother()
        #expect(f.step == .review)
    }

    @Test func stepsOnlyAdvanceInOrder() {
        var f = flow()
        f.capture(known: 5, raw: 6)                  // still at the tare step
        #expect(f.step == .tare)
        f.finish()
        #expect(f.step == .tare)
    }

    @Test func zeroMassOrZeroForceIsRejected() {
        var f = flow()
        f.tareConfirmed()
        f.capture(known: 0, raw: 6)
        #expect(f.step == .rejected("Enter the mass in grams first."))
        var g = flow()
        g.tareConfirmed()
        g.capture(known: 5, raw: 0.1)
        if case .rejected = g.step {} else { Issue.record("expected rejection") }
    }

    @Test func fallbackEngineAllowsTwentyFivePercent() {
        var f = flow(.pressureEvent)
        f.tareConfirmed()
        f.capture(known: 5, raw: 1.0)
        f.capture(known: 5, raw: 0.8)
        #expect(f.step == .review)
    }

    @Test func restartForgetsEverything() {
        var f = flow()
        f.tareConfirmed()
        f.capture(known: 5, raw: 6)
        f.restart()
        #expect(f.step == .tare)
        #expect(f.points.isEmpty)
    }

    /// Spec 9.7 item 3, on a simulated sensor: a one-nickel calibration, then two and four nickels.
    @Test func nickelCalibrationThenTwoAndFourNickels() throws {
        let rawPerGram = 0.8                    // a sensor that reads 20% light: one nickel is 4 raw units
        func stableNetRaw(nickels: Double) -> Double {
            var p = ScaleProcessor()
            for s in syntheticTrace(finger: 35, step: 5 * nickels * rawPerGram,
                                    stepAt: 3, duration: 7, seed: UInt64(nickels * 10)) { p.ingest(s) }
            #expect(p.phase == .stable)
            return p.last.filtered - (p.tare ?? 0)
        }
        // Calibrate on one nickel, twice.
        var f = flow()
        f.tareConfirmed()
        let one = stableNetRaw(nickels: 1)
        f.capture(known: 5, raw: one)
        f.capture(known: 5, raw: stableNetRaw(nickels: 1))
        f.finish()
        guard case .finished(let calibration) = f.step else { Issue.record("no calibration"); return }
        #expect(abs(calibration.gain - 1 / rawPerGram) < 0.05)

        for (nickels, tolerance) in [(2.0, 1.5), (4.0, 2.5)] {
            var config = ScaleConfig()
            config.gain = calibration.gain
            var p = ScaleProcessor(config: config)
            let step = 5 * nickels * rawPerGram
            for s in syntheticTrace(finger: 35, step: step, stepAt: 3, duration: 7, seed: 99) { p.ingest(s) }
            #expect(p.phase == .stable)
            #expect(abs(p.last.net - 5 * nickels) <= tolerance)
        }
    }
}

@Suite struct ScaleCheckTests {
    @Test func toleranceFollowsTheAcceptanceNumbers() {
        #expect(abs(ScaleCheck.tolerance(for: 10) - 1.5) < 1e-9)
        #expect(abs(ScaleCheck.tolerance(for: 20) - 2.5) < 1e-9)
        #expect(abs(ScaleCheck.tolerance(for: 200) - 10) < 1e-9)       // 5% of a heavy mass
    }

    @Test func evaluateReportsErrorAndVerdict() {
        let good = ScaleCheck.evaluate(expected: 10, measured: 11.2)
        #expect(good.passes)
        #expect(abs(good.error - 1.2) < 1e-9)
        #expect(good.summary.contains("PASS"))
        let bad = ScaleCheck.evaluate(expected: 10, measured: 12.0)
        #expect(!bad.passes)
        #expect(bad.summary.contains("FAIL"))
    }

    @Test func plusMinusUsesResidualsWhenCalibrated() {
        #expect(ScaleAccuracy.plusMinus(grams: 20, calibration: nil) == 5)
        #expect(ScaleAccuracy.plusMinus(grams: 200, calibration: nil) == 20)
        let c = ScaleCalibration(engine: .contactForce, gain: 1,
                                 points: [CalibrationPoint(known: 10, raw: 13)], date: Date(), osBuild: "x")
        #expect(ScaleAccuracy.plusMinus(grams: 10, calibration: c) == 3)           // residual 3 g beats the 2 g floor
        let tight = ScaleCalibration(engine: .contactForce, gain: 1,
                                     points: [CalibrationPoint(known: 10, raw: 10.2)], date: Date(), osBuild: "x")
        #expect(ScaleAccuracy.plusMinus(grams: 10, calibration: tight) == 2)
        #expect(ScaleAccuracy.plusMinus(grams: 200, calibration: tight) == 10)
    }
}

@Suite struct SensorCheckTests {
    @Test func reportsRateGramsAndRange() {
        var check = SensorCheck()
        for i in 0..<200 { check.record(time: Double(i) * 0.01, raw: 30 + Double(i % 5), contacts: 1, hasGrams: true) }
        let rate = check.frameRate ?? 0
        #expect(abs(rate - 100) < 1)
        #expect(check.reportsGrams)
        #expect(check.report.contains("reports grams: yes"))
        #expect(check.report.contains("30.0 to 34.0"))
        #expect(!check.maybeSaturated || check.report.contains("saturation"))
    }

    @Test func normalisedOnlyFramesAreCalledOut() {
        var check = SensorCheck()
        check.record(time: 0, raw: 20, contacts: 1, hasGrams: false)
        #expect(!check.reportsGrams)
        #expect(check.report.contains("no (normalised only)"))
    }

    @Test func aLongFlatTopIsFlaggedAsPossibleSaturation() {
        var check = SensorCheck()
        for i in 0..<100 { check.record(time: Double(i) * 0.01, raw: Double(i) * 3, contacts: 1, hasGrams: true) }   // rising to 297
        for i in 100..<400 { check.record(time: Double(i) * 0.01, raw: 297 + Double(i % 2) * 0.2, contacts: 1, hasGrams: true) }
        #expect(check.maybeSaturated)
        #expect(check.report.contains("possible saturation"))
    }

    @Test func noFramesSaysSo() {
        #expect(SensorCheck().report.hasPrefix("No frames"))
    }
}
