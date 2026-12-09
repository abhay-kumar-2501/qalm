import Foundation
import QalmCore
import Testing
@testable import QalmScale

/// The whole calibration through `ScaleSession` on a `FakeTrackpadForce`, with synthetic 125 Hz
/// scenarios: ±2 integer jitter, a 9 Hz tremor of 2 g, a finger that drifts 1 g/s while it settles
/// (then rests), and a load of 10 then 20 coins (50 g, then 100 g) put into a cup and taken out.
@MainActor @Suite struct ScaleCalibrationEndToEndTests {
    private static let finger: @Sendable (Double) -> Double = { t in 40 + min(t, 2.5) }
    /// 50 g at 3.5 s, 100 g at 8.5 s, nothing at 13 s, then 75 g at 17.5 s for a check weighing.
    private static let loads = steps([(3.5, 50), (8.5, 100), (13, 0), (17.5, 75)])

    private func calibrate(_ rig: SessionRig, sensor: @escaping @Sendable (Double) -> Double, seed: UInt64 = 5,
                           finger: @escaping @Sendable (Double) -> Double = ScaleCalibrationEndToEndTests.finger,
                           load: @escaping @Sendable (Double) -> Double = ScaleCalibrationEndToEndTests.loads,
                           contacts: @escaping @Sendable (Double) -> Int = { _ in 1 },
                           extra: @escaping @Sendable (Double) -> Double = { _ in 0 },
                           ids: @escaping @Sendable (Double) -> [Int] = { _ in [1] },
                           duration: Double = 17) {
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(duration: duration, seed: seed, tremor: 2, finger: finger, load: load, sensor: sensor,
                       contacts: contacts, extra: extra, ids: ids))
    }

    private func accepted(_ rig: SessionRig) -> [CalibrationPoint]? {
        if case .result(.accepted(let points))? = rig.session.calibration?.step { return points }
        return nil
    }

    /// Weighs `grams` on a rig with a saved calibration: a fresh session, a resting finger, the load.
    private func weigh(_ grams: Double, settings: FakeSettings, sensor: @escaping @Sendable (Double) -> Double) throws -> ScaleReading {
        let rig = SessionRig(settings: settings)
        rig.session.open()
        rig.feed(synth(duration: 7, seed: 21, tremor: 2, load: steps([(2.5, grams)]), sensor: sensor))
        return rig.session.reading
    }

    // MARK: Sensors

    @Test func aLinearSensorIsCalibratedAndReadsRight() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear)
        let points = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        #expect(abs(points[0].raw - 50) <= 3 && abs(points[1].raw - 100) <= 3)
        #expect(rig.session.isCalibrated)
        #expect(rig.session.calibration?.backRaw.map { abs($0) < 4 } == true)
        // Applied at once to the open panel: a 75 g check weighing on the same session.
        rig.feed(synth(from: 17, duration: 6, seed: 9, tremor: 2, finger: Self.finger, load: Self.loads))
        let check = try #require(rig.session.reading.grams)
        #expect(abs(check - 75) <= 3, "\(check)")
        // Closed and reopened: the same readings.
        rig.session.close()
        for grams in [50.0, 100] {
            let reading = try weigh(grams, settings: rig.settings, sensor: Sensor.linear)
            #expect(abs(try #require(reading.grams) - grams) <= 3, "\(grams) g")
        }
        let reading = try weigh(75, settings: rig.settings, sensor: Sensor.linear)
        #expect(abs(try #require(reading.grams) - 75) <= 3)
    }

    @Test func aHalfGainSensorIsCalibratedWithASlopeOfTwo() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.halfGain)
        let points = try #require(accepted(rig))
        #expect(abs(points[0].raw - 25) <= 3 && abs(points[1].raw - 50) <= 3)
        #expect(abs(rig.session.model.extrapolationSlope - 2) < 0.5)
        let reading = try weigh(75, settings: rig.settings, sensor: Sensor.halfGain)
        #expect(abs(try #require(reading.grams) - 75) <= 4)
    }

    @Test func aSaturatingSensorIsCalibratedAndStopsAtItsRange() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.saturating)
        _ = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        let reading = try weigh(75, settings: rig.settings, sensor: Sensor.saturating)
        #expect(abs(try #require(reading.grams) - 75) <= 3)
        // Calibrated up to 300 g (never less than uncalibrated): 600 g is out of range, with no number.
        let over = try weigh(600, settings: rig.settings, sensor: Sensor.saturating)
        #expect(over.state == .over(limit: 300))
        #expect(over.grams == nil)
    }

    @Test func aSuperlinearSensorIsCalibrated() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.superlinear)
        _ = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        let reading = try weigh(75, settings: rig.settings, sensor: Sensor.superlinear)
        #expect(abs(try #require(reading.grams) - 75) <= 3)
    }

    // MARK: Coins seen as touches, a lifted finger, a shaky one

    /// The coins fall into the cup: the load lands with a second contact (a new touch id) that the
    /// pad sees for about a second after each load. The load arrives while the engine is in Hold.
    @Test func coinsSeenAsTouchesDoNotBreakTheCalibration() throws {
        let rig = SessionRig()
        let window: @Sendable (Double) -> Bool = { t in (t >= 3.45 && t < 4.4) || (t >= 8.45 && t < 9.4) }
        calibrate(rig, sensor: Sensor.linear,
                  contacts: { t in window(t) ? 2 : 1 },
                  extra: { t in
                      if t >= 3.45 && t < 4.4 { return 30 * (1 - (t - 3.45) / 0.95) }
                      if t >= 8.45 && t < 9.4 { return 30 * (1 - (t - 8.45) / 0.95) }
                      return 0
                  }, ids: { t in window(t) ? [1, 7] : [1] })
        let points = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        #expect(abs(points[0].raw - 50) <= 3 && abs(points[1].raw - 100) <= 3)
    }

    /// The finger keeps creeping 0.5 g/s through every capture (spec 5.1): still accepted, and the
    /// points stay near the truth.
    @Test func driftContinuingThroughTheCapturesStillCalibrates() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear, finger: { t in 40 + 0.5 * t })
        let points = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        #expect(abs(points[0].raw - 50) <= 6 && abs(points[1].raw - 100) <= 6)
    }

    /// Coins dropped one at a time with short pauses: the calibration must wait for the whole load.
    @Test func coinsDroppedOneAtATimeAreCapturedWholeNeverPartially() throws {
        let rig = SessionRig()
        var knots: [(Double, Double)] = []
        for i in 0..<5 { knots.append((3.5 + 0.6 * Double(i), 10.0 * Double(i + 1))) }
        for i in 0..<5 { knots.append((9.0 + 0.6 * Double(i), 50.0 + 10.0 * Double(i + 1))) }
        knots.append((14.5, 0))
        calibrate(rig, sensor: Sensor.linear, load: steps(knots), duration: 18)
        let points = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        #expect(abs(points[0].raw - 50) <= 3 && abs(points[1].raw - 100) <= 3)
    }

    /// An older calibration whose limit is below the new second step must not hang or reject it.
    @Test func recalibratingHeavierThanTheOldLimitWorks() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear)
        _ = try #require(accepted(rig))
        #expect(rig.session.model.limit == 300)
        rig.session.close()
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.perStep = 20                          // 100 g, then 200 g
        rig.session.calibration?.start()
        rig.feed(synth(from: 30, duration: 18, seed: 8, tremor: 2, finger: { t in 40 + min(t - 30, 2.5) },
                       load: { t in steps([(33.5, 100), (38.5, 200), (43, 0)])(t) }))
        let points = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        #expect(abs(points[1].raw - 200) <= 6)
        #expect(rig.session.model.limit == 300)
    }

    /// The finger starts shaking after the coins come out: a message, never a hang.
    @Test func aShakyFingerAfterTheCoinsComeOutEndsWithAMessage() {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear, finger: { t in 40 + min(t, 2.5) + 15 * max(0, t - 13.3) }, duration: 25)
        if case .result(.failed) = rig.session.calibration?.step {} else {
            Issue.record("still \(String(describing: rig.session.calibration?.step))")
        }
        #expect(!rig.session.isCalibrated)
    }

    @Test func theFingerLiftingMidFlowRestartsAndSavesNothing() throws {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(duration: 7, seed: 5, tremor: 2, finger: Self.finger, load: Self.loads))
        #expect(rig.session.calibration?.stage == .second)             // step 1 captured
        rig.lift(at: 7)
        #expect(rig.session.calibration?.step == .running(.zero))
        #expect(rig.session.calibration?.restartNote == "Your finger lifted. Starting over.")
        #expect(rig.session.calibration?.firstRaw == nil)
        rig.feed(synth(from: 8, duration: 9, seed: 6, finger: { _ in 35 }, load: steps([(11, 50)])))
        #expect(rig.session.calibration?.stage == .second)             // a fresh zero and a fresh step 1
        #expect(rig.settings.get(ScaleSettings.calibrations).isEmpty)
        #expect(!rig.session.isCalibrated)
    }

    @Test func theAnchorFingerLiftingWhileACoinStaysRestartsToo() {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(duration: 7, seed: 5, tremor: 2, finger: Self.finger, load: Self.loads, ids: { _ in [1] }))
        #expect(rig.session.calibration?.stage == .second)
        rig.feed(synth(from: 7, duration: 0.5, load: { _ in 50 }, contacts: { _ in 2 }, ids: { _ in [1, 2] }))
        #expect(rig.session.calibration?.stage == .second)             // extra contact alone: no restart
        rig.feed(synth(from: 7.5, duration: 0.2, finger: { _ in 20 }, ids: { _ in [2] }))
        #expect(rig.session.calibration?.step == .running(.zero))
        #expect(rig.session.calibration?.restartNote != nil)
        #expect(rig.settings.get(ScaleSettings.calibrations).isEmpty)
    }

    @Test func aDriftingFingerFailsWithASteadyReadingMessageNeverAHang() {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear, finger: { t in 40 + min(t, 2.5) + 15 * max(0, t - 3) }, duration: 11)
        #expect(rig.session.calibration?.step == .result(.failed(.unsteady)))
        #expect(rig.settings.get(ScaleSettings.calibrations).isEmpty)
        #expect(CalibrationFailure.unsteady.message.hasPrefix("Couldn't get a steady reading"))
    }

    @Test func aFingerThatPressedHarderLeavesTheReturnToZeroOff() {
        let rig = SessionRig()
        // Coins out, but the finger now presses 10 harder than at the zero.
        calibrate(rig, sensor: Sensor.linear, finger: { t in 40 + min(t, 2.5) + (t >= 13 ? 10 : 0) }, duration: 25)
        #expect(rig.session.calibration?.step == .result(.failed(.fingerChanged)))
        #expect(!rig.session.isCalibrated)
    }

    /// The mirror case: the finger relaxes 10 as the coins come out. The zero used to follow it (and
    /// re-zero on the steady negative), so the check passed and a gain from a changed finger was saved.
    @Test func aFingerThatRelaxedFailsTheReturnToZero() {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear, finger: { t in 40 + min(t, 2.5) - (t >= 13 ? 10 : 0) }, duration: 25)
        #expect(rig.session.calibration?.step == .result(.failed(.fingerChanged)))
        #expect(!rig.session.isCalibrated)
        #expect(rig.settings.get(ScaleSettings.calibrations).isEmpty)
    }

    /// The coins keep touching the pad (a second contact) until step 1 gives up: the advice is the
    /// paper cup, not "use more coins".
    @Test func coinsThatKeepTouchingThePadAskForAPaperCup() {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear, contacts: { t in t >= 3.45 ? 2 : 1 }, extra: { t in t >= 3.45 ? 20 : 0 },
                  ids: { t in t >= 3.45 ? [1, 7] : [1] }, duration: 30)
        #expect(rig.session.calibration?.step == .result(.failed(.extraContact)))
        #expect(!rig.session.isCalibrated)
    }

    @Test func tooFewCoinsAreReportedAsBarelyNoticed() {
        let rig = SessionRig()
        calibrate(rig, sensor: { $0 * 0.2 }, duration: 40)             // a trackpad that barely notices
        #expect(rig.session.calibration?.step == .result(.failed(.barelyNoticed)))
        #expect(!rig.session.isCalibrated)
    }

    @Test func aSecondFlowOnTheSameMacReplacesTheRecord() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear)
        let first = try #require(rig.session.record)
        rig.session.close()
        rig.session.open()
        #expect(rig.session.record == first)
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(from: 30, duration: 17, seed: 8, tremor: 2, finger: { t in 40 + min(t - 30, 2.5) },
                       load: { t in steps([(33.5, 50), (38.5, 100), (43, 0)])(t) }, sensor: Sensor.halfGain))
        let second = try #require(rig.session.record)
        #expect(second != first)
        #expect(abs(second.points[0].raw - 25) <= 3)
    }

    // MARK: No Force Touch trackpad

    @Test func withoutAForceDeviceThereIsNoNumberNoCalibrationAndTheSavedRecordStillShows() {
        let saved = CalibrationRecord(points: [CalibrationPoint(raw: 48, grams: 50), CalibrationPoint(raw: 97, grams: 100)],
                                      item: "US nickel", itemGrams: 5, perStep: 10, date: Date(timeIntervalSince1970: 0))
        let rig = SessionRig(available: false) { $0.set(ScaleSettings.calibrations, ["110-Mac16,12": saved]) }
        rig.session.open()
        #expect(rig.session.availability == .unavailable)
        #expect(rig.force.subscriberCount == 0)
        #expect(rig.session.numberText == "—")
        #expect(rig.session.copyText == nil)
        rig.session.beginCalibration()
        #expect(rig.session.calibration == nil)
        #expect(ScaleCopy.calibrationLine(rig.session.record).hasPrefix("Calibrated"))
        rig.session.resetCalibration()
        #expect(rig.session.record == nil)
        #expect(ScaleCopy.calibrationLine(rig.session.record) == "Not calibrated")
    }
}
