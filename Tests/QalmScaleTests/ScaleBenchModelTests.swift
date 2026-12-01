import Foundation
import QalmCore
import Testing
@testable import QalmScale

// Model changes of the bench-instrument design (spec 1.2, D3 to D9).

@Suite struct ScaleNoiseTests {
    /// D3 on the recorded step file: the dial's inputs follow the phases.
    @Test func noiseAndSettleProgressOnTheRecordedStep() throws {
        let readings = try Frames.replay("step20.csv")
        let settling = readings.filter { $0.phase == .settling }
        let weighing = readings.filter { $0.phase == .weighing }
        let stable = readings.filter { $0.phase == .stable }
        #expect(!settling.isEmpty && !weighing.isEmpty && !stable.isEmpty)

        // Settling: progress climbs to (nearly) 1 just before the tare is taken.
        #expect(settling.allSatisfy { (0...1).contains($0.settleProgress) })
        #expect((settling.map(\.settleProgress).max() ?? 0) > 0.9)
        // Tared and stable: full. Weighing: the window filling, never past 1.
        #expect(readings.filter { $0.phase == .tared }.allSatisfy { $0.settleProgress == 1 })
        #expect(stable.allSatisfy { $0.settleProgress == 1 })
        #expect(weighing.allSatisfy { (0...1).contains($0.settleProgress) })
        #expect(weighing.first!.settleProgress < 0.2)

        // Stable means the noise is under its limit; the limit is max(0.4 g, 2% of the reading).
        for reading in stable {
            #expect(reading.noise < reading.noiseLimit)
            #expect(abs(reading.noiseLimit - max(0.4, 0.02 * abs(reading.net))) < 1e-9)
        }
        // The arrival of the object is noisy.
        #expect((weighing.map(\.noise).max() ?? 0) > (stable.map(\.noise).max() ?? 0))
        // No contact reads nothing.
        #expect(ScaleReading.empty.noise == 0 && ScaleReading.empty.settleProgress == 0)
    }

    @Test func noiseIsInDisplayUnitsAfterTheGain() throws {
        var config = ScaleConfig()
        config.gain = 2
        let one = try Frames.replay("step20.csv")
        let two = try Frames.replay("step20.csv", config: config)
        let index = one.count - 1
        #expect(abs(two[index].noise - 2 * one[index].noise) < 1e-9)
    }

    @Test func deviationIsTheScaledStandardDeviation() {
        let points = [1.0, 2, 3, 4].enumerated().map { Stability.Point(time: Double($0.offset), value: $0.element) }
        #expect(abs(Stability.deviation(points, gain: -3) - 3 * Stability.standardDeviation([1, 2, 3, 4])) < 1e-12)
    }
}

@MainActor @Suite struct ScaleUnitsAndTextTests {
    @Test func caratsAreTwoTenthsOfAGramWithOneDecimal() {
        #expect(ScaleUnit.carats.value(fromGrams: 1) == 5)
        let digits = ScaleDigits.format(grams: 23.4, unit: .carats)
        #expect(digits.text == "117.0")
        #expect(digits.unit == "ct")
        #expect(ScaleText.reading(grams: 0.25, unit: .carats) == "1.3 ct")
        #expect(ScaleUnit(rawValue: "ct") == .carats)       // stored settings stay valid
        #expect(ScaleUnit.allCases.map(\.title) == ["Grams", "Ounces", "Carats"])
    }

    @Test func logEntryRoundTripsAndOldEntriesStillDecode() throws {
        let entry = ScaleText.LogEntry(name: "Ring", grams: 3.8, date: Date(timeIntervalSince1970: 100), plusMinus: 2, calibrated: true)
        let decoded = try JSONDecoder().decode(ScaleText.LogEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        let legacy = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","grams":5,"date":0}"#
        let old = try JSONDecoder().decode(ScaleText.LogEntry.self, from: Data(legacy.utf8))
        #expect(old.plusMinus == nil && old.calibrated == false && old.name == "Old")
    }

    @Test func historyStatsAndCSVColumns() {
        let entries = ScaleFixtures.historyEntries
        let stats = ScaleText.Stats(entries)
        #expect(stats.count == 5)
        #expect(abs(stats.sum - 61.1) < 1e-9)
        #expect(abs((stats.mean ?? 0) - 12.22) < 1e-9)
        #expect(stats.text(unit: .grams) == "n 5 · Σ 61.1 g · mean 12.2 g")
        #expect(ScaleText.Stats([]).text(unit: .grams) == "n 0 · Σ 0.0 g")
        let csv = ScaleText.csv(entries, dateFormatter: { _ in "t" }).split(separator: "\n")
        #expect(csv.first == "name,grams,time,plus_minus,calibrated")
        #expect(csv[1] == "Nickel,5.1,t,2.0,yes")
        #expect(csv[3] == "\"Tea, loose\",23.4,t,2.0,yes")
        #expect(csv[5] == "Letter,18.6,t,,no")
    }
}

@Suite struct ReferenceMassDiameterTests {
    @Test func everyCoinHasItsDiameter() {
        for mass in ReferenceMass.all where mass.grams != nil {
            #expect((mass.diameterMillimeters ?? 0) > 15, "\(mass.name)")
        }
        #expect(ReferenceMass.custom.diameterMillimeters == nil)
        let byName = Dictionary(uniqueKeysWithValues: ReferenceMass.all.map { ($0.name, $0.diameterMillimeters) })
        #expect(byName["US nickel"] == 21.21)
        #expect(byName["US cent (1982 on)"] == 19.05)
        #expect(byName["US dime"] == 17.91)
        #expect(byName["US quarter"] == 24.26)
        #expect(byName["Euro 50 cent"] == 24.25)
        #expect(byName["Euro 1"] == 23.25)
        #expect(byName["Euro 2"] == 25.75)
        #expect(byName["UK £1 (2017 on)"] == 23.43)
    }
}

@MainActor @Suite struct ScaleSessionBenchTests {
    /// Feeds one sample at a time and calls `check` after each.
    private func step(_ rig: SessionRig, _ samples: [ScaleSample], touches: Bool = false,
                      _ check: (ScaleSample) -> Void = { _ in }) {
        var last = samples.first?.time ?? 0
        for sample in samples {
            rig.clock.advance(by: max(0, sample.time - last))
            last = sample.time
            if touches { rig.feedTouches([sample]) } else { rig.feed([sample]) }
            check(sample)
        }
    }

    // MARK: D5 last-stable lock

    @Test func lastStableLocksAfterOneSecondAndTareClearsIt() throws {
        let rig = SessionRig()
        rig.session.open()
        var stableSince: Double?
        var lockedAt: Double?
        step(rig, syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7, noise: 0.1)) { sample in
            if stableSince == nil, rig.session.reading.phase == .stable { stableSince = sample.time }
            if let since = stableSince, sample.time < since + 0.95 { #expect(rig.session.lastStable == nil) }
            if lockedAt == nil, rig.session.lastStable != nil { lockedAt = sample.time }
        }
        let since = try #require(stableSince)
        let locked = try #require(lockedAt)
        #expect(locked - since >= 0.99 && locked - since < 1.06)
        let lock = try #require(rig.session.lastStable)
        #expect(abs(lock.grams - 20) < 0.6)
        #expect(lock.plusMinus == ScaleAccuracy.plusMinus(grams: lock.grams, calibration: nil))
        #expect(lock.date == Date(timeIntervalSince1970: 0))
        rig.session.tare()
        #expect(rig.session.lastStable == nil)
    }

    @Test func lastStableIsClearedByCloseAndByACalibrationChange() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7, noise: 0.1))
        #expect(rig.session.lastStable != nil)
        rig.session.applyCalibration(fixtureCalibration())
        #expect(rig.session.lastStable == nil)
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7, noise: 0.1).map {
            ScaleSample(time: 10 + $0.time, raw: $0.raw, contacts: 1)
        })
        #expect(rig.session.lastStable != nil)
        rig.session.close()
        #expect(rig.session.lastStable == nil)
    }

    // MARK: D4 contacts

    @Test func contactsShowOnlyTheLatestFrameAndClearOnLift() throws {
        let rig = SessionRig(surface: targetSurface)
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 0, duration: 3, noise: 0.1))
        #expect(rig.session.surface == targetSurface)
        #expect(rig.session.contacts.count == 1)
        let finger = try #require(rig.session.contacts.first)
        #expect(finger.id == 2 && abs(finger.x - 0.12) < 1e-9 && abs(finger.y - 0.16) < 1e-9)
        #expect(abs(Double(rig.session.centerOfPressure?.x ?? 0) - 0.12) < 1e-9)
        // A new frame replaces the old one: nothing older is kept.
        rig.clock.advance(by: 0.05)
        rig.force.emit(touches: [ForceContact(id: 2, x: 0.3, y: 0.4, pressure: 35)], timestamp: 3.05)
        #expect(rig.session.contacts.map(\.x) == [0.3])
        // Lift: an empty frame clears them.
        rig.clock.advance(by: 0.05)
        rig.force.emit(ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: 3.1))
        #expect(rig.session.contacts.isEmpty)
        #expect(rig.session.centerOfPressure == nil)
    }

    @Test func contactsClearWhenFramesStopAndOnPauseAndClose() {
        let rig = SessionRig()
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 6, noise: 0.1))
        #expect(rig.session.contacts.count == 2)
        let cop = rig.session.centerOfPressure
        #expect(cop != nil)
        rig.clock.advance(by: 1)                          // frames stopped: the watchdog lifts
        #expect(rig.session.contacts.isEmpty)
        #expect(rig.session.centerOfPressure == nil)
        rig.feedTouches(syntheticTrace(finger: 35, step: 0, duration: 1).map { ScaleSample(time: 8 + $0.time, raw: $0.raw, contacts: 1) })
        #expect(!rig.session.contacts.isEmpty)
        rig.session.close()
        #expect(rig.session.contacts.isEmpty)
    }

    // MARK: D6 trace

    @Test func traceIsCappedAndMarksGaps() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 14, noise: 0.1))
        #expect(rig.session.trace.count == ScaleSession.traceCapacity)
        #expect(abs(Double(rig.session.trace.last ?? 0) - 20) < 1)
        rig.clock.advance(by: 1)                          // contact lost
        #expect(rig.session.trace.last?.isNaN == true)
        #expect(rig.session.trace.count == ScaleSession.traceCapacity)
    }

    @Test func traceIsClearedOnTareCloseAndPause() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 6, noise: 0.1))
        #expect(!rig.session.trace.isEmpty)
        rig.session.tare()
        #expect(rig.session.trace.isEmpty)
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 0.5, duration: 2, noise: 0.1).map {
            ScaleSample(time: 6.01 + $0.time, raw: $0.raw, contacts: 1)
        })
        #expect(!rig.session.trace.isEmpty)
        rig.session.close()
        #expect(rig.session.trace.isEmpty)

        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 6, noise: 0.1))
        #expect(!rig.session.trace.isEmpty)
        rig.clock.advance(by: ScaleSession.idleTimeout + 1)
        #expect(rig.session.isPaused)
        #expect(rig.session.trace.isEmpty)
        #expect(rig.session.contacts.isEmpty)
    }

    // MARK: D8 history

    @Test func historyIsPersistedAndSurvivesARelaunch() throws {
        let rig = SessionRig()
        rig.settings.set(ScaleSettings.calibration, fixtureCalibration())
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7, noise: 0.1))
        let entry = try #require(rig.session.logCurrent(name: "Coin"))
        #expect(entry.calibrated)
        #expect(entry.plusMinus != nil)
        #expect(rig.settings.get(ScaleSettings.history) == [entry])
        rig.session.rename(entry.id, to: "Two coins")
        #expect(rig.settings.get(ScaleSettings.history).first?.name == "Two coins")
        let locked = try #require(rig.session.logLastStable())
        #expect(locked.grams == rig.session.lastStable?.grams)
        #expect(rig.settings.get(ScaleSettings.history).count == 2)

        // A new session (a relaunch) reads it back.
        let relaunched = ScaleSession(force: FakeTrackpadForce(), settings: rig.settings, scheduler: ManualClock())
        #expect(relaunched.log.map(\.name) == ["Two coins", locked.name])

        rig.session.delete(entry.id)
        #expect(rig.settings.get(ScaleSettings.history).map(\.id) == [locked.id])
        rig.session.clearLog()
        #expect(rig.settings.get(ScaleSettings.history).isEmpty)
    }

    @Test func historyKeepsTheNewestTwoHundred() {
        let old = (0..<199).map { ScaleText.LogEntry(name: "Old \($0)", grams: 1, date: Date(timeIntervalSince1970: Double($0))) }
        let rig = SessionRig { $0.set(ScaleSettings.history, old) }
        #expect(rig.session.log.count == 199)
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7, noise: 0.1))
        rig.session.logCurrent(name: "New 1")
        rig.session.logCurrent(name: "New 2")
        rig.session.logCurrent(name: "New 3")
        let stored = rig.settings.get(ScaleSettings.history)
        #expect(stored.count == ScaleSession.historyLimit)
        #expect(stored.first?.name == "Old 2")
        #expect(stored.last?.name == "New 3")
        // More than the limit stored (an older build, a hand edit) is cut when loaded.
        let rig2 = SessionRig { $0.set(ScaleSettings.history, old + old) }
        #expect(rig2.session.log.count == ScaleSession.historyLimit)
    }

    @Test func historyIsNotWrittenWithoutAUserAction() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7, noise: 0.1))
        rig.session.close()
        #expect(rig.settings.values[ScaleSettings.history.name] == nil)
    }

    @Test func unitCyclesThroughCarats() {
        let rig = SessionRig()
        rig.session.toggleUnit()
        rig.session.toggleUnit()
        #expect(rig.session.unit == .carats)
        #expect(rig.settings.get(ScaleSettings.unit) == .carats)
        rig.session.toggleUnit()
        #expect(rig.session.unit == .grams)
    }

    // MARK: Auto-capture (1.4)

    @Test func autoCaptureFiresAfterOneAndAHalfSecondsOfCanCapture() throws {
        let rig = SessionRig()
        rig.session.open()
        let model = CalibrationModel(session: rig.session)
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 3, noise: 0.1))
        model.continueFromTare()
        #expect(model.flow.step == .placeMass)
        var canSince: Double?
        var capturedAt: Double?
        var lastTime = rig.session.reading.time
        step(rig, syntheticTrace(finger: 35, step: 4, stepAt: 0.2, duration: 4, noise: 0.08).map {
            ScaleSample(time: 3.01 + $0.time, raw: $0.raw, contacts: 1)
        }) { sample in
            guard rig.session.reading.time != lastTime else { return }       // only published readings
            lastTime = rig.session.reading.time
            if canSince == nil, model.canCapture { canSince = rig.session.reading.time }
            model.readingChanged(rig.session.reading)
            if capturedAt == nil, model.flow.step != .placeMass { capturedAt = rig.session.reading.time }
            if let since = canSince, capturedAt == nil {
                #expect(rig.session.reading.time - since < CalibrationModel.autoCaptureDwell)
            }
        }
        let since = try #require(canSince)
        let captured = try #require(capturedAt)
        #expect(captured - since >= CalibrationModel.autoCaptureDwell)
        #expect(captured - since < CalibrationModel.autoCaptureDwell + 0.05)
        #expect(model.flow.step == .repeatMass(known: 5))
        #expect(model.captureProgress == 0)
    }

    @Test func autoCaptureDwellRestartsWhenCaptureBecomesImpossible() {
        let rig = SessionRig()
        rig.session.open()
        let model = CalibrationModel(session: rig.session)
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 3, noise: 0.1))
        model.continueFromTare()
        rig.feed(syntheticTrace(finger: 35, step: 4, stepAt: 0.2, duration: 2.5, noise: 0.08).map {
            ScaleSample(time: 3.01 + $0.time, raw: $0.raw, contacts: 1)
        })
        #expect(model.canCapture)
        var reading = rig.session.reading
        model.readingChanged(reading)
        reading.time += 1.0
        model.readingChanged(reading)
        #expect(abs(model.captureProgress - 1.0 / 1.5) < 1e-9)
        model.customText = ""
        model.selected = ReferenceMass.custom                       // no mass: cannot capture
        reading.time += 0.4
        model.readingChanged(reading)
        #expect(model.captureProgress == 0)
        model.selected = ReferenceMass.all[1]
        reading.time += 0.1
        model.readingChanged(reading)                              // the dwell starts again
        reading.time += 1.4
        model.readingChanged(reading)
        #expect(model.flow.step == .placeMass)
        reading.time += 0.1
        model.readingChanged(reading)
        #expect(model.flow.step == .repeatMass(known: 5))
    }

    @Test func autoCaptureNeverRunsOutsideTheCaptureSteps() {
        let rig = SessionRig()
        rig.session.open()
        let model = CalibrationModel(session: rig.session)
        rig.feed(syntheticTrace(finger: 35, step: 4, stepAt: 3, duration: 6, noise: 0.08))
        var reading = rig.session.reading
        for _ in 0..<5 {
            model.readingChanged(reading)
            reading.time += 1
        }
        #expect(model.flow.step == .tare)
        #expect(model.captureProgress == 0)
    }
}
