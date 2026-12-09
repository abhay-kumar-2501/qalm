import Foundation
import QalmCore
import Testing
@testable import QalmScale

@Suite struct CalibrationFlowTests {
    @Test func theCoinListHasTheSpecifiedMasses() {
        let byName = Dictionary(uniqueKeysWithValues: CalibrationCoin.all.map { ($0.name, $0) })
        #expect(CalibrationCoin.all.first == .usNickel)
        #expect(byName["US nickel"]?.grams == 5.000)
        #expect(byName["US quarter"]?.grams == 5.670)
        #expect(byName["€2 coin"]?.grams == 8.50)
        #expect(byName["€1 coin"]?.grams == 7.50)
        #expect(byName["UK £1 coin"]?.grams == 8.75)
        #expect(byName["AA battery"]?.grams == 23)
        #expect(byName["AA battery"]?.approximate == true)
        #expect(CalibrationCoin.all.filter(\.approximate).count == 1)
        #expect(CalibrationCoin.all.last == .custom && CalibrationCoin.custom.grams == nil)
        #expect(CalibrationCoin.usNickel.label == "US nickel · 5.000 g")
        #expect(byName["AA battery"]?.label == "AA battery · ≈ 23 g")
    }

    @Test func customGramsMustBeANumberInRange() {
        #expect(CalibrationCoin.customGrams("0.9") == nil)
        #expect(CalibrationCoin.customGrams("1") == 1)
        #expect(CalibrationCoin.customGrams("7,5 g") == 7.5)
        #expect(CalibrationCoin.customGrams("abc") == nil)
        #expect(CalibrationCoin.customGrams("101") == nil)
    }

    @Test func coinsPerStepDefaultsToAboutFiftyGramsAndStaysThreeToTwenty() {
        var flow = CalibrationFlow()
        #expect(flow.perStep == 10)
        flow.coin = CalibrationCoin.all[1]            // quarter: ceil(50 / 5.67) = 9
        #expect(flow.perStep == 9)
        flow.coin = CalibrationCoin.all[2]            // €2: ceil(50 / 8.5) = 6
        #expect(flow.perStep == 6)
        flow.coin = CalibrationCoin.all[5]            // AA: ceil(50 / 23) = 3
        #expect(flow.perStep == 3)
        flow.perStep = 1
        #expect(flow.perStep == 3)
        flow.perStep = 99
        #expect(flow.perStep == 20)
        flow.coin = .usNickel
        #expect(flow.perStep == 10)
    }

    @Test func thePreviewNamesBothSteps() {
        var flow = CalibrationFlow()
        #expect(CalibrationSheet.preview(flow) == "Step 1: 10 coins = 50 g · Step 2: 20 coins = 100 g")
        flow.coin = .custom
        #expect(!flow.canStart)
        #expect(CalibrationSheet.preview(flow) == "Enter what one weighs.")
        flow.customText = "2.5"
        flow.perStep = 8
        #expect(flow.firstMass == 20 && flow.secondMass == 40)
        #expect(CalibrationSheet.preview(flow) == "Step 1: 8 items = 20 g · Step 2: 16 items = 40 g")
    }

    @Test func aCustomFlowNeedsAValidMass() {
        var flow = CalibrationFlow()
        flow.coin = .custom
        flow.customText = "0"
        flow.start()
        #expect(flow.step == .setup)
        flow.customText = "6"
        flow.start()
        #expect(flow.step == .running(.zero))
    }

    @Test func walksZeroFirstSecondBackAndEvaluates() {
        var flow = CalibrationFlow()
        flow.start()
        #expect(flow.step == .running(.zero))
        flow.captured(rawStep: 40)                       // nothing to capture before the zero
        #expect(flow.step == .running(.zero))
        flow.zeroSet()
        #expect(flow.step == .running(.first))
        flow.captured(rawStep: 48)
        #expect(flow.step == .running(.second))
        flow.captured(rawStep: 49)                       // the same load settling again: not step 2
        #expect(flow.step == .running(.second))
        flow.captured(rawStep: 97)
        #expect(flow.step == .running(.back))
        flow.captured(rawStep: 96)                       // still the coins
        #expect(flow.step == .running(.back))
        flow.returned(rawStep: 1)
        #expect(flow.step == .result(.accepted(points: [CalibrationPoint(raw: 48, grams: 50), CalibrationPoint(raw: 97, grams: 100)])))
        #expect(flow.backRaw == 1)
        let record = flow.record(date: Date(timeIntervalSince1970: 5))
        #expect(record?.item == "US nickel" && record?.itemGrams == 5 && record?.perStep == 10)
    }

    @Test func aLowLockAfterStepTwoIsTheReturnToZero() {
        var flow = CalibrationFlow()
        flow.start()
        flow.zeroSet()
        flow.captured(rawStep: 50)
        flow.captured(rawStep: 100)
        flow.captured(rawStep: 12)                       // settled 12 above zero after the coins came out
        #expect(flow.step == .result(.failed(.fingerChanged)))
        #expect(flow.record(date: Date()) == nil)
    }

    @Test func restartingGoesBackToTheZeroWithANoteAndKeepsNothing() {
        var flow = CalibrationFlow()
        flow.start()
        flow.restart()                                   // at the zero: nothing to say
        #expect(flow.restartNote == nil)
        flow.zeroSet()
        flow.captured(rawStep: 50)
        flow.restart()
        #expect(flow.step == .running(.zero))
        #expect(flow.restartNote == "Your finger lifted. Starting over.")
        #expect(flow.firstRaw == nil)
        flow.zeroSet()
        #expect(flow.restartNote == nil)
    }

    @Test func unsteadyOnlyFailsACapture() {
        var flow = CalibrationFlow()
        flow.start()
        flow.unsteady()
        #expect(flow.step == .running(.zero))
        flow.zeroSet()
        flow.unsteady()
        #expect(flow.step == .result(.failed(.unsteady)))
        flow.start()
        #expect(flow.step == .running(.zero))
    }

    @Test func recalibrateGoesBackToSetUpKeepingTheCoin() {
        var flow = CalibrationFlow()
        flow.coin = CalibrationCoin.all[1]
        flow.start()
        flow.zeroSet()
        flow.backToSetup()
        #expect(flow.step == .setup && flow.coin == CalibrationCoin.all[1])
    }
}

@MainActor @Suite struct ScaleCalibrationStoreTests {
    private func record(grams: Double = 50, date: Double = 0) -> CalibrationRecord {
        CalibrationRecord(points: [CalibrationPoint(raw: 48, grams: grams), CalibrationPoint(raw: 97, grams: grams * 2)],
                          item: "US nickel", itemGrams: 5, perStep: 10, date: Date(timeIntervalSince1970: date))
    }

    @Test func savedPerDeviceKeyAndRoundTrips() throws {
        let settings = FakeSettings()
        let force = FakeTrackpadForce(deviceFamilyID: 110)
        let store = CalibrationStore(settings: settings, force: force, model: "Mac16,12")
        let saved = record()
        store.save(saved)
        #expect(settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == saved)
        #expect(store.record == saved)
        #expect(CalibrationStore(settings: settings, force: force, model: "Mac15,3").record == nil)
        #expect(CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 99), model: "Mac16,12").record == nil)
        // Before the device is resolved, a record for this model counts.
        #expect(CalibrationStore(settings: settings, force: FakeTrackpadForce(), model: "Mac16,12").record == saved)
        // A record round-trips through JSON as `{v: 3, points, item, itemGrams, perStep, date}`.
        let data = try JSONEncoder().encode(saved)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["v"] as? Int == 3)
        #expect(Set(object.keys) == ["v", "points", "item", "itemGrams", "perStep", "date"])
        #expect(try JSONDecoder().decode(CalibrationRecord.self, from: data) == saved)
        store.reset()
        #expect(store.record == nil)
        #expect(settings.get(ScaleSettings.calibrations).isEmpty)
    }

    @Test func aRecordSavedBeforeTheDeviceWasResolvedIsFoundOnceItIs() {
        let settings = FakeSettings()
        let early = CalibrationStore(settings: settings, force: FakeTrackpadForce(), model: "Mac16,12")
        early.save(record())
        #expect(settings.get(ScaleSettings.calibrations)["-1-Mac16,12"] != nil)
        let late = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        #expect(late.record == record())
    }

    @Test func keyUsesMinusOneWithoutAFamily() {
        #expect(CalibrationStore.key(familyID: nil, model: "Mac16,12") == "-1-Mac16,12")
        #expect(CalibrationStore.key(familyID: 110, model: "Mac16,12") == "110-Mac16,12")
        #expect(ScaleSettings.calibrations.name == "scale.calibration.v3")
    }

    @Test func aV2GainMigratesToOnePointWithTheOldCapAndTheV2TableEmpties() throws {
        let legacy = LegacyCalibration(gain: 1.25, reference: "10 US nickels", date: Date(timeIntervalSince1970: 100))
        let junk = LegacyCalibration(gain: 5, reference: "bad", date: Date(timeIntervalSince1970: 0))
        let rig = SessionRig { $0.set(ScaleSettings.legacyCalibrations, ["110-Mac16,12": legacy, "110-Mac15,3": junk]) }
        rig.session.open()
        let record = try #require(rig.session.record)
        #expect(record.points == [CalibrationPoint(raw: 40, grams: 50)])
        #expect(record.limit == 300 && rig.session.model.limit == 300)
        #expect(record.item == "10 US nickels")
        #expect(rig.session.isCalibrated)
        #expect(rig.settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == record)
        #expect(rig.settings.get(ScaleSettings.legacyCalibrations).isEmpty)
        #expect(rig.settings.get(ScaleSettings.calibrations)["110-Mac15,3"] == nil)       // the unusable v2 gain is dropped
        // It weighs with that gain: 50 g on the pad reads raw 40.
        rig.feed(trace(finger: 40, item: 40, itemAt: 2, duration: 5))
        let grams = try #require(rig.session.reading.grams)
        #expect(abs(grams - 50) <= 3)
        // A reset must not bring it back from v2.
        rig.session.resetCalibration()
        #expect(rig.session.record == nil)
        rig.session.close()
        rig.session.open()
        #expect(rig.session.record == nil)
    }

    @Test func aV3RecordWinsOverV2() {
        let legacy = LegacyCalibration(gain: 1.25, reference: "10 US nickels", date: Date(timeIntervalSince1970: 100))
        let rig = SessionRig {
            $0.set(ScaleSettings.legacyCalibrations, ["110-Mac16,12": legacy])
            $0.set(ScaleSettings.calibrations, ["110-Mac16,12": record(grams: 40)])
        }
        rig.session.open()
        #expect(rig.session.record == record(grams: 40))
    }

    @Test func anUnusableStoredRecordCountsAsNotCalibratedAndIsDroppedAlone() throws {
        var bad = record()
        bad.points = [CalibrationPoint(raw: 48, grams: 50), CalibrationPoint(raw: 30, grams: 100)]       // not increasing
        let good = record(grams: 60)
        let rig = SessionRig { $0.set(ScaleSettings.calibrations, ["110-Mac16,12": bad, "110-Mac15,3": good]) }
        rig.session.open()
        #expect(rig.session.record == nil)
        #expect(!rig.session.isCalibrated)
        #expect(rig.settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == nil)
        #expect(rig.settings.get(ScaleSettings.calibrations)["110-Mac15,3"] == good)
        rig.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let grams = try #require(rig.session.reading.grams)
        #expect(abs(grams - 50) <= 3)                                      // the default model
    }

    /// Saved or reset in Settings while the panel is open: the open session follows at once, a
    /// locked reading included.
    @Test func aCalibrationChangeReachesAnOpenSession() throws {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let before = try #require(rig.session.reading.grams)
        #expect(abs(before - 50) <= 3)
        let settingsPane = CalibrationStore(settings: rig.settings, force: rig.force, model: SessionRig.model)
        // Raw 50 now weighs 60 g.
        let saved = CalibrationRecord(points: [CalibrationPoint(raw: 50, grams: 60), CalibrationPoint(raw: 100, grams: 120)],
                                      item: "US nickel", itemGrams: 6, perStep: 10, date: Date(timeIntervalSince1970: 0))
        settingsPane.save(saved)
        #expect(rig.session.record == saved)
        #expect(rig.session.isCalibrated)
        let after = try #require(rig.session.reading.grams)
        #expect(abs(after - 60) <= 4, "\(after)")
        settingsPane.reset()
        #expect(rig.session.record == nil)
        let reset = try #require(rig.session.reading.grams)
        #expect(abs(reset - 50) <= 3)
        rig.session.close()
        settingsPane.save(saved)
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
            {"scale.calibration.v3": {
                "110-Mac16,12": {"v": 3, "points": [{"raw": 48, "grams": 50}, {"raw": 97, "grams": 100}],
                                 "item": "US nickel", "itemGrams": 5, "perStep": 10, "date": 0},
                "7-Mac15,3": {"v": 3, "points": "oops"},
                "8-Mac14,2": 42,
                "9-Mac14,3": {"gain": 1.1, "reference": "10 US nickels", "date": 0}
            }}
            """)
        let table = settings.get(ScaleSettings.calibrations)
        #expect(table.records.count == 1)
        let record = try #require(table["110-Mac16,12"])
        #expect(record.points.count == 2 && record.item == "US nickel")
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        #expect(store.record == record)
    }

    @Test func aWrongVersionIsDropped() throws {
        let (settings, _) = try temporaryStore(json: """
            {"scale.calibration.v3": {"110-Mac16,12": {"v": 4, "points": [{"raw": 48, "grams": 50}],
                                 "item": "x", "itemGrams": 5, "perStep": 10, "date": 0}}}
            """)
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        #expect(store.record == nil)
    }

    @Test func aV2RecordInTheRealStoreMigratesFromJSON() throws {
        let (settings, _) = try temporaryStore(json: """
            {"scale.calibration.v2": {"110-Mac16,12": {"gain": 1.1, "reference": "10 US nickels", "date": 0}}}
            """)
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        let record = try #require(store.record)
        #expect(abs(record.points[0].raw - 50 / 1.1) < 1e-9)
        #expect(settings.get(ScaleSettings.legacyCalibrations).isEmpty)
    }

    @Test func retiredKeysAreRemovedAndTheNewOnesKept() throws {
        let (settings, file) = try temporaryStore()
        let saved = record()
        settings.set(SettingKey<[String: Double]>("scale.calibration", default: [:]), ["gain": 1.3])
        settings.set(SettingKey<Double>("scale.maxRaw", default: 0), 420)
        settings.set(SettingKey<[String]>("scale.history", default: []), ["Letter", "Ring"])
        settings.set(ScaleSettings.calibrations, ["110-Mac16,12": saved])
        settings.set(ScaleSettings.unit, .ounces)
        _ = ScaleSession(force: FakeTrackpadForce(), settings: settings)
        settings.flush()
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(written["scale.calibration"] == nil)
        #expect(written["scale.maxRaw"] == nil)
        #expect(written["scale.history"] == nil)
        #expect(written["scale.calibration.v3"] != nil)
        #expect(settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == saved)
        #expect(settings.get(ScaleSettings.unit) == .ounces)
    }

    @Test func cancelLeavesTheSavedCalibrationAlone() {
        let saved = record()
        let rig = SessionRig { $0.set(ScaleSettings.calibrations, ["110-Mac16,12": saved]) }
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        #expect(rig.session.escape())
        #expect(rig.session.calibration == nil)
        #expect(rig.session.record == saved)
        #expect(!rig.session.escape())                       // nothing left to cancel: the panel closes
        rig.session.resetCalibration()
        #expect(rig.session.record == nil)
        #expect(!rig.session.isCalibrated)
    }

    @Test func theFooterSaysCalibratedWithDateAndRangeOrNot() {
        #expect(ScaleCopy.calibrationLine(nil) == "Not calibrated")
        let line = ScaleCopy.calibrationLine(record())
        #expect(line.hasPrefix("Calibrated · ") && line.hasSuffix(" · up to 150 g"))
        let day = CalibrationRecord(points: record().points, item: "x", itemGrams: 5, perStep: 10,
                                    date: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(ScaleCopy.calibrationLine(day).contains("2026"))
        #expect(ScaleCopy.date(Date(timeIntervalSince1970: 1_796_000_000)).split(separator: " ").count == 3)
    }
}
