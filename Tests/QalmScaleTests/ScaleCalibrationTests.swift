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

    /// Coins half out of the cup, or a finger that changed: not the return to zero. The flow waits
    /// and fails with the finger message only when it gives up.
    @Test func aLockOutsideTheReturnBandKeepsWaitingUntilTheTimeout() {
        var flow = CalibrationFlow()
        flow.start()
        flow.zeroSet()
        flow.captured(rawStep: 50)
        flow.captured(rawStep: 100)
        flow.captured(rawStep: 12)                       // 12 above zero: outside max(4, 6 %)
        flow.returned(rawStep: -9)
        #expect(flow.step == .running(.back))
        flow.captured(rawStep: 5)                        // inside the band: the return to zero
        #expect(flow.step == .result(.accepted(points: [CalibrationPoint(raw: 50, grams: 50), CalibrationPoint(raw: 100, grams: 100)])))

        var late = CalibrationFlow()
        late.start()
        late.zeroSet()
        late.captured(rawStep: 50)
        late.captured(rawStep: 100)
        late.captured(rawStep: 12)
        late.timedOut()
        #expect(late.step == .result(.failed(.fingerChanged)))
        #expect(late.record(date: Date()) == nil)
    }

    @Test func aLockThatCannotBeTheStepAskedForIsIgnored() {
        var flow = CalibrationFlow()                     // 10 nickels: 50 g, then 100 g
        flow.start()
        flow.zeroSet()
        flow.captured(rawStep: 15)                       // gain 3.3: a coin or two, not the load
        flow.captured(rawStep: 130)                      // gain 0.38
        flow.captured(rawStep: 0)
        #expect(flow.step == .running(.first))
        flow.captured(rawStep: 48)
        #expect(flow.step == .running(.second))
        flow.captured(rawStep: 52)                       // under 8 above step 1: still the same load
        flow.captured(rawStep: 40)                       // lower than step 1
        flow.captured(rawStep: 30)                       // half-way (gain 3.3 for 100 g)
        #expect(flow.step == .running(.second))
        flow.captured(rawStep: 97)
        #expect(flow.step == .running(.back))
    }

    @Test func timeoutsEndEachWaitWithTheRightMessage() {
        var flow = CalibrationFlow()
        flow.start()
        flow.timedOut()                                  // the zero waits for a finger: no timeout
        #expect(flow.step == .running(.zero))
        flow.zeroSet()
        flow.timedOut()
        #expect(flow.step == .result(.failed(.barelyNoticed)))
        flow.start()
        flow.zeroSet()
        flow.captured(rawStep: 50)
        flow.timedOut()
        #expect(flow.step == .result(.failed(.barelyNoticed)))
    }

    /// A step that gives up while the pad still sees a second contact: the coins touch the pad,
    /// so "use more coins" would be the wrong advice.
    @Test func aTimeoutDuringAnExtraContactAsksForAPaperCup() {
        var flow = CalibrationFlow()
        flow.start()
        flow.zeroSet()
        flow.timedOut(extraContact: true)
        #expect(flow.step == .result(.failed(.extraContact)))
        flow.start()
        flow.zeroSet()
        flow.captured(rawStep: 50)
        flow.captured(rawStep: 100)
        flow.timedOut(extraContact: true)                // after the coins: still the finger message
        #expect(flow.step == .result(.failed(.fingerChanged)))
    }

    /// Other saves what one item weighed, never the word "Other".
    @Test func aCustomItemIsSavedWithItsWeight() {
        var flow = CalibrationFlow()
        flow.coin = .custom
        flow.customText = "2.5"
        flow.start()
        flow.zeroSet()
        flow.captured(rawStep: 48)
        flow.captured(rawStep: 97)
        flow.returned(rawStep: 1)
        let record = flow.record(date: Date(timeIntervalSince1970: 5))
        #expect(record?.item == "2.5 g item")
        #expect(flow.itemName(grams: 6) == "6 g item")
        #expect(flow.itemName(grams: 2.25) == "2.25 g item")      // the label matches the stored grams
        #expect(flow.itemName(grams: 2.5) == "2.5 g item")
        #expect(flow.itemName(grams: 0.1 + 0.2) == "0.3 g item")
        let saved = CalibrationRecord(points: [CalibrationPoint(raw: 48, grams: 50), CalibrationPoint(raw: 97, grams: 100)],
                                      item: "2.5 g item", itemGrams: 2.5, perStep: 20, date: Date(timeIntervalSince1970: 0))
        #expect(ScaleCopy.measuredWith(saved) == "20 and 40 × 2.5 g item (50 g and 100 g)")
        #expect(ScaleCopy.measuredWith(saved, unit: .ounces) == "20 and 40 × 2.5 g item (1.8 oz and 3.5 oz)")
        let migrated = CalibrationRecord(migrating: LegacyCalibration(gain: 1, reference: "10 US nickels", date: Date(timeIntervalSince1970: 0)))
        #expect(ScaleCopy.measuredWith(migrated) == "10 US nickels (50 g)")
    }

    @Test func tooShakyEndsEveryCaptureStageButNotTheZero() {
        for stage in [CalibrationFlow.Stage.first, .second, .back] {
            var flow = CalibrationFlow()
            flow.start()
            flow.zeroSet()
            if stage != .first { flow.captured(rawStep: 50) }
            if stage == .back { flow.captured(rawStep: 100) }
            flow.unsteady()
            #expect(flow.step == .result(.failed(.unsteady)), "\(stage)")
        }
    }

    @Test func aStepOverTwoHundredFiftyGramsCannotStartAndOtherFollowsTheTypedWeight() {
        var flow = CalibrationFlow()
        flow.coin = .custom
        flow.customText = "100"                          // 3 × 100 g per step is the least: 600 g
        #expect(flow.perStep == 3 && flow.tooHeavy && !flow.canStart)
        flow.start()
        #expect(flow.step == .setup)
        #expect(CalibrationSheet.preview(flow).hasPrefix("Step 2 would weigh 600 g."))
        flow.customText = "2.5"                          // ≈ 50 g per step: 20 items
        #expect(flow.perStep == 20 && flow.canStart)
        flow.customText = "12"
        #expect(flow.perStep == 5 && flow.firstMass == 60)
        var nickels = CalibrationFlow()
        nickels.perStep = 20
        #expect(nickels.secondMass == 200 && nickels.canStart)
    }

    @Test func theResultListsRealChecksNotTheCoinCounts() {
        var flow = CalibrationFlow()
        flow.start()
        flow.zeroSet()
        flow.captured(rawStep: 48)
        flow.captured(rawStep: 97)
        flow.returned(rawStep: 1)
        guard case .result(.accepted(let points)) = flow.step else { Issue.record("\(flow.step)"); return }
        let lines = CalibrationSheet.summary(flow, points)
        #expect(lines == ["10 coins = 50 g · 20 coins = 100 g", "Back to zero ✓ (raw 1)", "Sensitivity: 1.03 g per unit", "Weighs up to 300 g"])
        #expect(CalibrationSheet.summary(flow, points, unit: .ounces).last == "Weighs up to 10.6 oz")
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
        // A save under the family ID replaces the early one.
        late.save(record(grams: 40))
        #expect(settings.get(ScaleSettings.calibrations)["-1-Mac16,12"] == nil)
        #expect(late.record == record(grams: 40))
    }

    @Test func resetAfterAnEarlySaveRemovesItWhicheverKeyItSitsUnder() {
        let settings = FakeSettings()
        CalibrationStore(settings: settings, force: FakeTrackpadForce(), model: "Mac16,12").save(record())
        let late = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        #expect(late.record != nil)
        late.reset()
        #expect(late.record == nil)
        #expect(settings.get(ScaleSettings.calibrations).isEmpty)
        // Both keys at once (an old build's leftovers): both go.
        settings.set(ScaleSettings.calibrations, ["-1-Mac16,12": record(), "110-Mac16,12": record(grams: 30), "110-Mac15,3": record()])
        late.reset()
        #expect(settings.get(ScaleSettings.calibrations).records.keys.sorted() == ["110-Mac15,3"])
    }

    @Test func withoutAFamilyTheNewestRecordForTheModelCounts() {
        let settings = FakeSettings()
        settings.set(ScaleSettings.calibrations, ["-1-Mac16,12": record(grams: 40, date: 10), "99-Mac16,12": record(grams: 60, date: 20),
                                                  "110-Mac15,3": record(grams: 80, date: 30)])
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(), model: "Mac16,12")
        #expect(store.record == record(grams: 60, date: 20))
    }

    /// Before the device is resolved, Reset removes only the record shown: the Magic Trackpad's
    /// calibration must survive a reset of the built-in one's.
    @Test func resetWithoutAFamilyRemovesOnlyTheRecordShown() {
        let settings = FakeSettings()
        settings.set(ScaleSettings.calibrations, ["110-Mac16,12": record(grams: 40, date: 10), "99-Mac16,12": record(grams: 60, date: 20),
                                                  "110-Mac15,3": record(grams: 80, date: 30)])
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(), model: "Mac16,12")
        #expect(store.record == record(grams: 60, date: 20))
        store.reset()
        #expect(settings.get(ScaleSettings.calibrations).records.keys.sorted() == ["110-Mac15,3", "110-Mac16,12"])
        #expect(store.record == record(grams: 40, date: 10))
        store.reset()
        store.reset()                                            // nothing left for this model: nothing changes
        #expect(settings.get(ScaleSettings.calibrations).records.keys.sorted() == ["110-Mac15,3"])
    }

    /// Any number can sit in the settings file: a huge or odd `v` must not crash the launch.
    @Test func aHugeVersionNumberInTheFileNeverTraps() throws {
        let (settings, _) = try temporaryStore(json: """
            {"scale.calibration.v3": {
                "110-Mac16,12": {"v": 3, "points": [{"raw": 48, "grams": 50}, {"raw": 97, "grams": 100}],
                                 "item": "US nickel", "itemGrams": 5, "perStep": 10, "date": 0},
                "7-Mac15,3": {"v": 1e20, "points": "oops"},
                "8-Mac14,2": {"v": -1e300},
                "9-Mac14,3": {"v": 4.5, "curve": []}
            }}
            """)
        let table = settings.get(ScaleSettings.calibrations)
        #expect(table.records.keys.sorted() == ["110-Mac16,12"])
        #expect(table.opaque.keys.sorted() == ["9-Mac14,3"])       // 4.5 reads as version 4: newer, kept
        #expect(JSONValue.object(["v": .number(1e20)]).version == nil)
        #expect(JSONValue.object(["v": .number(.infinity)]).version == nil)
        #expect(JSONValue.object(["v": .number(.nan)]).version == nil)
        #expect(JSONValue.object(["v": .number(4)]).version == 4)
    }

    @Test func readingNeverWritesAndCleanUpDoesItOnce() {
        let settings = FakeSettings()
        let legacy = LegacyCalibration(gain: 1.1, reference: "10 US nickels", date: Date(timeIntervalSince1970: 1))
        settings.set(ScaleSettings.legacyCalibrations, ["110-Mac16,12": legacy])
        var bad = record()
        bad.points = []
        settings.set(ScaleSettings.calibrations, ["110-Mac15,3": bad])
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        #expect(store.record?.points == [CalibrationPoint(raw: 50 / 1.1, grams: 50)])      // migrated in memory
        #expect(!settings.get(ScaleSettings.legacyCalibrations).isEmpty)                    // nothing written
        #expect(settings.get(ScaleSettings.calibrations)["110-Mac15,3"] != nil)
        store.cleanUp()
        #expect(settings.get(ScaleSettings.legacyCalibrations).isEmpty)
        #expect(settings.get(ScaleSettings.calibrations)["110-Mac15,3"] == nil)
        #expect(settings.get(ScaleSettings.calibrations)["110-Mac16,12"] == store.record)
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

    /// A newer build's record is not used, and never deleted: not by a clean-up, not by a save or a
    /// reset of another Mac's, not even when it has a shape this build cannot read.
    @Test func aNewerVersionIsNotUsedAndNeverDeleted() throws {
        let (settings, file) = try temporaryStore(json: """
            {"scale.calibration.v3": {
                "110-Mac16,12": {"v": 4, "points": [{"raw": 48, "grams": 50}], "item": "x", "itemGrams": 5, "perStep": 10, "date": 0},
                "7-Mac15,3": {"v": 5, "curve": {"a": [1, 2]}, "date": "later"},
                "8-Mac14,2": {"v": 3, "points": "oops"}
            }}
            """)
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        #expect(store.record == nil)
        store.cleanUp()
        store.save(record())                                     // a save elsewhere rewrites the table
        store.reset()
        settings.flush()
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let table = try #require(written["scale.calibration.v3"] as? [String: Any])
        #expect(table["7-Mac15,3"] != nil)                       // unreadable but newer: kept as it was
        #expect((table["7-Mac15,3"] as? [String: Any])?["v"] as? Int == 5)
        #expect(table["8-Mac14,2"] == nil)                       // corrupt v3: dropped
        #expect(table["110-Mac16,12"] == nil)                    // reset removed this Mac's key, whatever its version
    }

    @Test func aNewerVersionStaysWhenOnlyCleanedUp() throws {
        let (settings, file) = try temporaryStore(json: """
            {"scale.calibration.v3": {"110-Mac16,12": {"v": 4, "points": [{"raw": 48, "grams": 50}],
                                 "item": "x", "itemGrams": 5, "perStep": 10, "date": 0}}}
            """)
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        store.cleanUp()
        settings.flush()
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect((written["scale.calibration.v3"] as? [String: Any])?["110-Mac16,12"] != nil)
    }

    @Test func aV2RecordInTheRealStoreMigratesFromJSON() throws {
        let (settings, _) = try temporaryStore(json: """
            {"scale.calibration.v2": {"110-Mac16,12": {"gain": 1.1, "reference": "10 US nickels", "date": 0}}}
            """)
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        let record = try #require(store.record)
        #expect(abs(record.points[0].raw - 50 / 1.1) < 1e-9)
        store.cleanUp()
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
        #expect(line.hasPrefix("Calibrated · ") && line.hasSuffix(" · up to 300 g"))
        let day = CalibrationRecord(points: record().points, item: "x", itemGrams: 5, perStep: 10,
                                    date: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(ScaleCopy.calibrationLine(day).contains("2026"))
        let when = Date(timeIntervalSince1970: 1_796_000_000)
        #expect(ScaleCopy.date(when) == when.formatted(date: .abbreviated, time: .omitted))     // the user's own date style
    }
}
