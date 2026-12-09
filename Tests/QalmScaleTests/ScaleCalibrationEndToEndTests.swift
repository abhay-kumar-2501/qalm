import Foundation
import QalmCore
import Testing
@testable import QalmScale

/// The whole calibration through `ScaleSession` on a `FakeTrackpadForce`, with synthetic 125 Hz
/// scenarios: ±2 integer jitter, a 9 Hz tremor of 2 g, a finger that drifts 1 g/s while it settles
/// (then rests), and a load of 10 then 20 coins (50 g, then 100 g) put into a cup and taken out.
@MainActor @Suite struct ScaleCalibrationEndToEndTests {
    private static let finger: @Sendable (Double) -> Double = { t in 40 + min(t, 2.5) }
    /// 50 g at 2.5 s, 100 g at 7 s, nothing at 11.5 s, then 75 g at 15.5 s for a check weighing.
    private static let loads = steps([(2.5, 50), (7, 100), (11.5, 0), (15.5, 75)])

    private func calibrate(_ rig: SessionRig, sensor: @escaping @Sendable (Double) -> Double, seed: UInt64 = 5,
                           finger: @escaping @Sendable (Double) -> Double = ScaleCalibrationEndToEndTests.finger,
                           load: @escaping @Sendable (Double) -> Double = ScaleCalibrationEndToEndTests.loads,
                           contacts: @escaping @Sendable (Double) -> Int = { _ in 1 },
                           extra: @escaping @Sendable (Double) -> Double = { _ in 0 },
                           duration: Double = 14.5) {
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(duration: duration, seed: seed, tremor: 2, finger: finger, load: load, sensor: sensor,
                       contacts: contacts, extra: extra))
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
        rig.feed(synth(from: 14.5, duration: 6, seed: 9, tremor: 2, finger: Self.finger, load: Self.loads))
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
        // Calibrated up to 150 g: 200 g is out of range, with no number.
        let over = try weigh(200, settings: rig.settings, sensor: Sensor.saturating)
        #expect(over.state == .over(limit: 150))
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

    /// The coins fall into the cup: for about a second after each load the pad sees a second contact.
    @Test func coinsSeenAsTouchesDoNotBreakTheCalibration() throws {
        let rig = SessionRig()
        calibrate(rig, sensor: Sensor.linear,
                  contacts: { t in (t >= 2.8 && t < 3.7) || (t >= 7.3 && t < 8.2) ? 2 : 1 },
                  extra: { t in
                      if t >= 2.8 && t < 3.7 { return 30 * (1 - (t - 2.8) / 0.9) }
                      if t >= 7.3 && t < 8.2 { return 30 * (1 - (t - 7.3) / 0.9) }
                      return 0
                  })
        let points = try #require(accepted(rig), "\(String(describing: rig.session.calibration?.step))")
        #expect(abs(points[0].raw - 50) <= 3 && abs(points[1].raw - 100) <= 3)
    }

    @Test func theFingerLiftingMidFlowRestartsAndSavesNothing() throws {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(duration: 5.5, seed: 5, tremor: 2, finger: Self.finger, load: Self.loads))
        #expect(rig.session.calibration?.stage == .second)             // step 1 captured
        rig.lift(at: 5.5)
        #expect(rig.session.calibration?.step == .running(.zero))
        #expect(rig.session.calibration?.restartNote == "Your finger lifted. Starting over.")
        #expect(rig.session.calibration?.firstRaw == nil)
        rig.feed(synth(from: 6.5, duration: 6, seed: 6, finger: { _ in 35 }, load: steps([(8.5, 50)])))
        #expect(rig.session.calibration?.stage == .second)             // a fresh zero and a fresh step 1
        #expect(rig.settings.get(ScaleSettings.calibrations).isEmpty)
        #expect(!rig.session.isCalibrated)
    }

    @Test func theAnchorFingerLiftingWhileACoinStaysRestartsToo() {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(duration: 5.5, seed: 5, tremor: 2, finger: Self.finger, load: Self.loads, ids: { _ in [1] }))
        #expect(rig.session.calibration?.stage == .second)
        rig.feed(synth(from: 5.5, duration: 0.5, load: { _ in 50 }, contacts: { _ in 2 }, ids: { _ in [1, 2] }))
        #expect(rig.session.calibration?.stage == .second)             // extra contact alone: no restart
        rig.feed(synth(from: 6, duration: 0.2, finger: { _ in 20 }, ids: { _ in [2] }))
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
        calibrate(rig, sensor: Sensor.linear, finger: { t in 40 + min(t, 2.5) + (t >= 11.5 ? 10 : 0) })
        #expect(rig.session.calibration?.step == .result(.failed(.fingerChanged)))
        #expect(!rig.session.isCalibrated)
    }

    @Test func tooFewCoinsAreReportedAsBarelyNoticed() {
        let rig = SessionRig()
        calibrate(rig, sensor: { $0 * 0.2 })                           // a trackpad that barely notices
        #expect(rig.session.calibration?.step == .result(.failed(.farOff)) ||
                rig.session.calibration?.step == .result(.failed(.barelyNoticed)))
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
        rig.feed(synth(from: 30, duration: 14.5, seed: 8, tremor: 2, finger: { t in 40 + min(t - 30, 2.5) },
                       load: { t in steps([(32.5, 50), (37, 100), (41.5, 0)])(t) }, sensor: Sensor.halfGain))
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
