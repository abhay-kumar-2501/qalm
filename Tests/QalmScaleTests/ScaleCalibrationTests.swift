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

    @Test(arguments: [0, .nan, 5, -1, .infinity] as [Double])
    func anUnusableStoredGainCountsAsNotCalibrated(gain: Double) throws {
        let bad = CalibrationRecord(gain: gain, reference: "8 US quarters", date: Date(timeIntervalSince1970: 0))
        let other = CalibrationRecord(gain: 1.1, reference: "10 US nickels", date: Date(timeIntervalSince1970: 0))
        let rig = SessionRig { $0.set(ScaleSettings.calibrations, ["110-Mac16,12": bad, "110-Mac15,3": other]) }
        rig.session.open()
        #expect(rig.session.record == nil)
        #expect(!rig.session.isCalibrated)
        // The bad record is dropped; the other Mac's record stays.
        #expect(rig.settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == nil)
        #expect(rig.settings.get(ScaleSettings.calibrations)["110-Mac15,3"] == other)
        // And the scale weighs with the default gain.
        rig.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let grams = try #require(rig.session.reading.grams)
        #expect(abs(grams - 50) <= 3)
    }

    /// Saved or reset in Settings while the panel is open: the open session follows at once.
    @Test func aCalibrationChangeReachesAnOpenSession() throws {
        let rig = SessionRig()
        rig.session.open()
        let settingsPane = CalibrationStore(settings: rig.settings, force: rig.force, model: SessionRig.model)
        let record = CalibrationRecord(gain: 1.2, reference: "10 US nickels", date: Date(timeIntervalSince1970: 0))
        settingsPane.save(record)
        #expect(rig.session.record == record)
        rig.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let grams = try #require(rig.session.reading.grams)
        #expect(abs(grams - 60) <= 4)
        settingsPane.reset()
        #expect(rig.session.record == nil)
        rig.session.close()
        settingsPane.save(record)
        #expect(rig.session.record == nil)                 // a closed session no longer listens
    }

    private func temporaryStore(json: String? = nil) throws -> (SettingsStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scale-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("settings.json")
        if let json { try Data(json.utf8).write(to: file) }
        return (SettingsStore(fileURL: file, debounce: .seconds(3600)), file)
    }

    /// One unreadable record must not cost the others.
    @Test func aCorruptRecordDropsOnlyItself() throws {
        let (settings, _) = try temporaryStore(json: """
            {"scale.calibration.v2": {
                "110-Mac16,12": {"gain": 1.1, "reference": "10 US nickels", "date": 0},
                "7-Mac15,3": {"gain": "oops"},
                "8-Mac14,2": 42
            }}
            """)
        let table = settings.get(ScaleSettings.calibrations)
        #expect(table.records.count == 1)
        let record = try #require(table["110-Mac16,12"])
        #expect(record.gain == 1.1 && record.reference == "10 US nickels")
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        #expect(store.record == record)
    }

    @Test func retiredKeysAreRemovedAndTheNewOnesKept() throws {
        let (settings, file) = try temporaryStore()
        let record = CalibrationRecord(gain: 1.1, reference: "10 US nickels", date: Date(timeIntervalSince1970: 0))
        settings.set(SettingKey<[String: Double]>("scale.calibration", default: [:]), ["gain": 1.3])
        settings.set(SettingKey<Double>("scale.maxRaw", default: 0), 420)
        settings.set(SettingKey<[String]>("scale.history", default: []), ["Letter", "Ring"])
        settings.set(ScaleSettings.calibrations, ["110-Mac16,12": record])
        settings.set(ScaleSettings.unit, .ounces)
        _ = ScaleSession(force: FakeTrackpadForce(), settings: settings)
        settings.flush()
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(saved["scale.calibration"] == nil)
        #expect(saved["scale.maxRaw"] == nil)
        #expect(saved["scale.history"] == nil)
        #expect(saved["scale.calibration.v2"] != nil)
        #expect(settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == record)
        #expect(settings.get(ScaleSettings.unit) == .ounces)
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
