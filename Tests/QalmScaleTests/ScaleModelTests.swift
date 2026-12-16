import Foundation
import Testing
@testable import QalmScale

/// Sensors the model must cope with, as raw units for a load in grams.
enum Sensor {
    static let linear: @Sendable (Double) -> Double = { $0 }
    static let halfGain: @Sendable (Double) -> Double = { $0 / 2 }              // like a Magic Trackpad
    static let saturating: @Sendable (Double) -> Double = { 300 * (1 - exp(-$0 / 300)) }
    static let superlinear: @Sendable (Double) -> Double = { $0 + $0 * $0 / 400 }
}

@Suite struct ScaleModelTests {
    private func fit(_ sensor: (Double) -> Double, m1: Double = 50, m2: Double = 100, back: Double = 0) -> ScaleCalibrationMath.Outcome {
        ScaleCalibrationMath.evaluate(m1: m1, m2: m2, r1: sensor(m1), r2: sensor(m2), back: back)
    }

    private func model(_ sensor: (Double) -> Double) throws -> ScaleModel {
        guard case .accepted(let points) = fit(sensor) else {
            Issue.record("expected accepted")
            throw CancellationError()
        }
        return ScaleModel(points: points)
    }

    // MARK: Fixtures

    @Test func aLinearSensorIsAcceptedAndReadsExactlyAtTheKnots() throws {
        let model = try model(Sensor.linear)
        #expect(model.points == [CalibrationPoint(raw: 50, grams: 50), CalibrationPoint(raw: 100, grams: 100)])
        #expect(abs(model.grams(forRaw: 75) - 75) < 1e-9)
        #expect(model.limit == 300)                       // 1.5 × 100 g, but never under the uncalibrated 300 g
    }

    @Test func aHalfGainSensorIsAcceptedWithASlopeOfTwo() throws {
        let model = try model(Sensor.halfGain)
        #expect(abs(model.grams(forRaw: 25) - 50) < 1e-9)
        #expect(abs(model.grams(forRaw: 50) - 100) < 1e-9)
        #expect(abs(model.grams(forRaw: 37.5) - 75) < 1e-9)
        #expect(abs(model.extrapolationSlope - 2) < 1e-9)
    }

    @Test func aSaturatingSensorIsAcceptedAndInterpolatesWithinThreeGrams() throws {
        let model = try model(Sensor.saturating)
        for grams in [10.0, 25, 40, 60, 75, 90] {
            #expect(abs(model.grams(forRaw: Sensor.saturating(grams)) - grams) <= 3, "\(grams) g")
        }
        // The range is the uncalibrated 300 g at least; past it, no number.
        #expect(model.isOver(raw: Sensor.saturating(600)))
        #expect(!model.isOver(raw: Sensor.saturating(200)))
        #expect(!model.isOver(raw: Sensor.saturating(120)))
    }

    /// Calibrating must never shorten the range: 45 g of coins used to cap readings at 67 g.
    @Test func aCalibratedRangeIsNeverShorterThanTheUncalibratedOne() {
        let light = ScaleModel(points: [CalibrationPoint(raw: 22, grams: 22.5), CalibrationPoint(raw: 44, grams: 45)])
        #expect(light.limit == ScaleModel.defaultLimit)
        #expect(!light.isOver(raw: 200))
        let heavy = ScaleModel(points: [CalibrationPoint(raw: 120, grams: 125), CalibrationPoint(raw: 240, grams: 250)])
        #expect(heavy.limit == 375)                                          // 1.5 × 250 g
        let record = CalibrationRecord(points: light.points, item: "US nickel", itemGrams: 5, perStep: 3,
                                       date: Date(timeIntervalSince1970: 0))
        #expect(record.rangeLimit >= 300)
    }

    @Test func aSuperlinearSensorIsAccepted() throws {
        let model = try model(Sensor.superlinear)
        for grams in [25.0, 75] { #expect(abs(model.grams(forRaw: Sensor.superlinear(grams)) - grams) <= 3, "\(grams) g") }
        let s1 = 50 / Sensor.superlinear(50)
        let s2 = 50 / (Sensor.superlinear(100) - Sensor.superlinear(50))
        #expect((0.67...1.5).contains(s2 / s1))
    }

    // MARK: The model

    @Test func isMonotoneThroughTheOriginAndNeverNegative() throws {
        let model = try model(Sensor.saturating)
        #expect(model.grams(forRaw: 0) == 0)
        #expect(model.grams(forRaw: -12) == 0)
        #expect(model.grams(forRaw: .nan) == 0)
        var previous = -1.0
        for raw in stride(from: 0.0, through: 400, by: 0.5) {
            let grams = model.grams(forRaw: raw)
            #expect(grams >= previous)
            previous = grams
        }
    }

    @Test func extrapolatesWithTheLastSlopeClampedAroundTheOverallSlope() {
        // Last segment slope 3 against an overall slope of 1.4: clamped to 1.25 × 1.4.
        let steep = ScaleModel(points: [CalibrationPoint(raw: 40, grams: 40), CalibrationPoint(raw: 60, grams: 100)])
        #expect(abs(steep.extrapolationSlope - 1.25 * (100.0 / 60)) < 1e-9)
        // A last slope of 0.1: clamped up to 0.8 × overall.
        let flat = ScaleModel(points: [CalibrationPoint(raw: 40, grams: 40), CalibrationPoint(raw: 60, grams: 42)])
        #expect(abs(flat.extrapolationSlope - 0.8 * (42.0 / 60)) < 1e-9)
    }

    @Test func theUncalibratedModelIsRawEqualsGramsCappedAt300() {
        let model = ScaleModel.uncalibrated
        #expect(abs(model.grams(forRaw: 52) - 52) < 1e-9)
        #expect(abs(model.grams(forRaw: 250) - 250) < 1e-9)
        #expect(model.limit == 300)
        #expect(!model.isOver(raw: 300))
        #expect(model.isOver(raw: 301))
    }

    @Test func aMigratedGainIsOnePointAt50GramsWithTheOldCap() {
        let record = CalibrationRecord(migrating: LegacyCalibration(gain: 1.25, reference: "10 US nickels", date: Date(timeIntervalSince1970: 0)))
        #expect(record.isUsable)
        #expect(record.points == [CalibrationPoint(raw: 40, grams: 50)])
        #expect(record.model.limit == 300)
        #expect(abs(record.model.grams(forRaw: 80) - 100) < 1e-9)       // gain 1.25 all the way
    }

    // MARK: Acceptance rules, each with its own message

    @Test func rejectsASecondStepBelowTheFirst() {
        let outcome = ScaleCalibrationMath.evaluate(m1: 50, m2: 100, r1: 50, r2: 40, back: 0)
        guard case .failed(.notLinear(let read, let expected)) = outcome else { Issue.record("\(outcome)"); return }
        #expect(abs(read - 40) < 1e-9 && expected == 100)
    }

    @Test func rejectsASecondStepThatAddsTwiceAsMuch() {
        // s1 = 1, s2 = 2.
        let outcome = ScaleCalibrationMath.evaluate(m1: 50, m2: 100, r1: 50, r2: 75, back: 0)
        #expect(outcome == .failed(.notLinear(read: 75, expected: 100)))
        #expect(CalibrationFailure.notLinear(read: 71, expected: 100).message ==
                "The second step read 71 g, expected about 100 g. Keep your finger pressure the same and try again.")
    }

    @Test func rejectsAReturnToZeroOffByTen() {
        #expect(fit(Sensor.linear, back: 10) == .failed(.fingerChanged))
        #expect(fit(Sensor.linear, back: -10) == .failed(.fingerChanged))
        #expect(fit(Sensor.linear, back: 4) != .failed(.fingerChanged))          // inside max(4, 6 % of r2)
        #expect(fit(Sensor.linear, back: -5.9) != .failed(.fingerChanged))
        #expect(fit(Sensor.linear, back: 6.5) == .failed(.fingerChanged))
    }

    @Test func rejectsGainsOutsidePointFourToTwoPointFive() {
        #expect(ScaleCalibrationMath.evaluate(m1: 50, m2: 100, r1: 50 / 3, r2: 100 / 3, back: 0) == .failed(.farOff))   // gain 3
        #expect(ScaleCalibrationMath.evaluate(m1: 50, m2: 100, r1: 150, r2: 300, back: 0) == .failed(.farOff))          // gain 0.33
        if case .accepted = ScaleCalibrationMath.evaluate(m1: 50, m2: 100, r1: 125, r2: 250, back: 0) {} else {
            Issue.record("gain 0.4 is inside the range")
        }
    }

    @Test func rejectsStepsThePadBarelyNoticed() {
        #expect(ScaleCalibrationMath.evaluate(m1: 6, m2: 12, r1: 6, r2: 12, back: 0) == .failed(.barelyNoticed))     // 6 apart
        #expect(ScaleCalibrationMath.evaluate(m1: 8, m2: 16, r1: 8, r2: 16, back: 0) == .failed(.barelyNoticed))     // top under 20 g
        #expect(ScaleCalibrationMath.evaluate(m1: 50, m2: 100, r1: 0, r2: 0, back: 0) == .failed(.barelyNoticed))
        #expect(ScaleCalibrationMath.evaluate(m1: 10, m2: 20, r1: 10, r2: 20, back: 0) != .failed(.barelyNoticed))    // 8+ apart, top 20
    }

    @Test func everyFailureHasItsOwnPlainMessage() {
        let all: [CalibrationFailure] = [.unsteady, .barelyNoticed, .notLinear(read: 71, expected: 100), .fingerChanged, .farOff,
                                         .extraContact]
        #expect(Set(all.map(\.message)).count == all.count)
        #expect(CalibrationFailure.unsteady.message == "Couldn't get a steady reading. Rest your wrist and touch lightly.")
        #expect(CalibrationFailure.barelyNoticed.message == "The trackpad barely noticed the coins. Use more coins.")
        #expect(CalibrationFailure.fingerChanged.message == "Your finger pressure changed during calibration. Rest your wrist and try again.")
        #expect(CalibrationFailure.farOff.message == "Readings are far from the coin weight. Check the coin type and count.")
        #expect(CalibrationFailure.extraContact.message.contains("paper cup"))
    }

    @Test func storedPointsMustBeIncreasingAndInRange() {
        func usable(_ points: [(Double, Double)]) -> Bool {
            CalibrationRecord(points: points.map { CalibrationPoint(raw: $0.0, grams: $0.1) }, item: "x", itemGrams: 5, perStep: 10,
                              date: Date(timeIntervalSince1970: 0)).isUsable
        }
        #expect(usable([(50, 50), (100, 100)]))
        #expect(!usable([]))
        #expect(!usable([(50, 50), (40, 100)]))
        #expect(!usable([(50, 50), (100, 40)]))
        #expect(!usable([(50, 50), (100, .nan)]))
        #expect(!usable([(10, 50)]))                          // gain 5
        #expect(!usable([(-5, 5)]))
        #expect(!usable([(10, 10), (20, 20), (30, 30), (40, 40), (50, 50)]))
    }
}
