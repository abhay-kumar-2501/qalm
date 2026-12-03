import Foundation
import QalmCore
import Testing
@testable import QalmScale

@Suite struct ScaleCalibrationMathTests {
    @Test func acceptsTwoConsistentSteps() throws {
        guard case .accepted(let gain) = ScaleCalibrationMath.solve(mass: 50, first: 41, second: 42) else {
            Issue.record("expected accepted")
            return
        }
        #expect(abs(gain - 50 / 41.5) < 1e-9)
    }

    @Test func rejectsStepsThatDisagree() {
        #expect(ScaleCalibrationMath.solve(mass: 50, first: 40, second: 50) == .inconsistent)   // 20 %
        if case .accepted = ScaleCalibrationMath.solve(mass: 50, first: 44, second: 50) {} else {
            Issue.record("12 % apart should pass")
        }
    }

    @Test func rejectsTinySteps() {
        #expect(ScaleCalibrationMath.solve(mass: 50, first: 8, second: 9) == .tooSmall)
        #expect(ScaleCalibrationMath.solve(mass: 50, first: 40, second: 9.9) == .tooSmall)
    }

    @Test func rejectsAGainOutsideHalfToDouble() {
        #expect(ScaleCalibrationMath.solve(mass: 50, first: 20, second: 21) == .outOfRange)     // 2.44
        #expect(ScaleCalibrationMath.solve(mass: 50, first: 110, second: 105) == .outOfRange)   // 0.47
    }

    @Test func referencesAreHeavyAndCustomNeedsTwentyGrams() {
        #expect(ScaleReference.all.compactMap(\.grams).allSatisfy { $0 >= 20 })
        #expect(ScaleReference.all.last == .custom)
        #expect(ScaleReference.customGrams("19") == nil)
        #expect(ScaleReference.customGrams("20") == 20)
        #expect(ScaleReference.customGrams("45,5 g") == 45.5)
        #expect(ScaleReference.customGrams("abc") == nil)
        #expect(ScaleReference.customGrams("5000") == nil)
    }

    @Test func flowCountsEachPlacementOnce() {
        var flow = CalibrationFlow()
        flow.reference = ScaleReference.all[0]                 // 10 US nickels, 50 g
        flow.start()
        flow.captured(rawStep: 41)
        #expect(flow.step == .weigh(steps: [41]))
        flow.captured(rawStep: 41.5)                           // a re-lock without lifting: ignored
        #expect(flow.step == .weigh(steps: [41]))
        flow.itemRemoved()
        flow.captured(rawStep: 42)
        #expect(flow.step == .result(.accepted(gain: 50 / 41.5)))
    }

    @Test func customFlowNeedsAValidMass() {
        var flow = CalibrationFlow()
        flow.reference = .custom
        flow.customText = "12"
        #expect(!flow.canStart)
        flow.start()
        #expect(flow.step == .pick)
        flow.customText = "60"
        flow.start()
        #expect(flow.step == .weigh(steps: []))
    }
}

@MainActor @Suite struct ScaleCalibrationStoreTests {
    @Test func savedPerDeviceKey() {
        let settings = FakeSettings()
        let force = FakeTrackpadForce(deviceFamilyID: 110)
        let store = CalibrationStore(settings: settings, force: force, model: "Mac16,12")
        let record = CalibrationRecord(gain: 1.1, reference: "10 US nickels", date: Date(timeIntervalSince1970: 0))
        store.save(record)
        #expect(settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == record)
        #expect(store.record == record)
        // Another Mac model, or another trackpad family, has none.
        #expect(CalibrationStore(settings: settings, force: force, model: "Mac15,3").record == nil)
        #expect(CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 99), model: "Mac16,12").record == nil)
        // Before the device is resolved, a record for this model counts.
        #expect(CalibrationStore(settings: settings, force: FakeTrackpadForce(), model: "Mac16,12").record == record)
        store.reset()
        #expect(store.record == nil)
        #expect(settings.get(ScaleSettings.calibrations).isEmpty)
    }

    @Test func keyUsesMinusOneWithoutAFamily() {
        #expect(CalibrationStore.key(familyID: nil, model: "Mac16,12") == "-1-Mac16,12")
        #expect(CalibrationStore.key(familyID: 110, model: "Mac16,12") == "110-Mac16,12")
    }

    @Test func aFullCalibrationThroughTheSessionIsSavedAndUsed() throws {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.reference = ScaleReference.all[0]          // 50 g
        rig.session.calibration?.start()
        // Place 42 raw, take it off, place it again: the pad reads 42 for 50 g.
        rig.feed(trace(finger: 40, item: 42, itemAt: 2, itemOff: 4.5, duration: 6.5))
        guard case .weigh(let steps)? = rig.session.calibration?.step, steps.count == 1 else {
            Issue.record("expected one captured step, got \(String(describing: rig.session.calibration?.step))")
            return
        }
        #expect(abs(steps[0] - 42) <= 3)
        rig.feed(trace(finger: 40, item: 42, itemAt: 0.5, from: 6.5, duration: 3, seed: 11))
        guard case .result(.accepted(let gain))? = rig.session.calibration?.step else {
            Issue.record("expected accepted, got \(String(describing: rig.session.calibration?.step))")
            return
        }
        #expect(abs(gain - 50.0 / 42) < 0.1)
        let saved = try #require(rig.settings.get(ScaleSettings.calibrations)["110-Mac16,12"])
        #expect(saved.gain == gain)
        #expect(saved.reference == "10 US nickels")
        #expect(rig.session.isCalibrated)

        // A new session on the same Mac reads it back and weighs with it.
        rig.session.close()
        let next = SessionRig(settings: rig.settings)
        next.session.open()
        #expect(next.session.record == saved)
        next.feed(trace(finger: 40, item: 42, itemAt: 2, duration: 5))
        let grams = try #require(next.session.reading.grams)
        #expect(abs(grams - 50) <= 4)
    }

    @Test func cancelLeavesTheSavedCalibrationAlone() {
        let record = CalibrationRecord(gain: 1.05, reference: "8 US quarters", date: Date(timeIntervalSince1970: 0))
        let rig = SessionRig { $0.set(ScaleSettings.calibrations, ["110-Mac16,12": record]) }
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        #expect(rig.session.escape())
        #expect(rig.session.calibration == nil)
        #expect(rig.session.record == record)
        #expect(!rig.session.escape())                       // nothing left to cancel: the panel closes
        rig.session.resetCalibration()
        #expect(rig.session.record == nil)
        #expect(!rig.session.isCalibrated)
    }
}
