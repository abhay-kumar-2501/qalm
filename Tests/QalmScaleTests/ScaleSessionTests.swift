import Foundation
import QalmCore
import Testing
@testable import QalmScale

@MainActor @Suite struct ScaleSessionTests {
    // MARK: 9.4: the stream lives and dies with the panel

    @Test func streamStartsWhenOpenedAndStopsWhenClosed() {
        let rig = SessionRig()
        #expect(rig.force.subscriberCount == 0)
        rig.session.open()
        #expect(rig.force.subscriberCount == 1)
        #expect(rig.session.subscriptionCount == 1)
        rig.session.close()
        #expect(rig.force.subscriberCount == 0)
        #expect(rig.session.subscriptionCount == 0)
        // Closing twice, or opening twice, never leaks a second subscription.
        rig.session.open(); rig.session.open()
        #expect(rig.force.subscriberCount == 1)
        rig.session.close(); rig.session.close()
        #expect(rig.force.subscriberCount == 0)
    }

    @Test func framesAfterCloseAreIgnoredAndLeaveNothingBehind() {
        let rig = SessionRig()
        rig.session.open()
        rig.session.close()
        rig.force.emit(ForceFrame(grams: 40, normalized: 0.4, contacts: 1, timestamp: 1))
        #expect(rig.session.reading == .empty)
        #expect(rig.clock.pendingCount == 0)       // no timer outlives the panel
    }

    @Test func threeMinutesWithoutContactPausesTheStreamAndAClickResumes() {
        let rig = SessionRig()
        rig.session.open()
        #expect(rig.clock.pendingCount == 1)
        rig.clock.advance(by: ScaleSession.idleTimeout - 1)
        #expect(!rig.session.isPaused)
        #expect(rig.force.subscriberCount == 1)
        rig.clock.advance(by: 2)
        #expect(rig.session.isPaused)
        #expect(rig.force.subscriberCount == 0)
        #expect(rig.clock.pendingCount == 0)
        rig.session.resume()
        #expect(!rig.session.isPaused)
        #expect(rig.force.subscriberCount == 1)
    }

    @Test func contactKeepsThePanelAwake() {
        let rig = SessionRig()
        rig.session.open()
        // A finger rests for 5 minutes; the idle clock keeps restarting.
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 120))
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 120).map {
            ScaleSample(time: $0.time + 120, raw: $0.raw, contacts: 1)
        })
        #expect(!rig.session.isPaused)
        #expect(rig.force.subscriberCount == 1)
    }

    @Test func lostFramesDropToNoContactWithinHalfASecond() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 3))
        #expect(rig.session.reading.phase == .tared)
        rig.clock.advance(by: 1)
        #expect(rig.session.reading.phase == .noContact)
        #expect(rig.session.heroGrams == nil)       // the rest-finger prompt, not a number
        #expect(rig.session.reading.tare == nil)
    }

    // MARK: Modes

    @Test func unavailableForceStreamOpensTheRelativeMeterWithoutSubscribing() {
        let rig = SessionRig(available: false)
        rig.session.open()
        #expect(rig.session.mode == .pressureEvent)
        #expect(rig.force.subscriberCount == 0)
        #expect(rig.session.isRelative)
        #expect(rig.session.relativeCaption?.contains("undocumented") == true || rig.session.relativeCaption?.contains("not available") == true)
        #expect(rig.session.plusMinus == nil)
        #expect(rig.session.copyText == nil)
    }

    @Test func relativeCaptionNamesTheSettingWhenUndocumentedReadsAreOff() {
        let rig = SessionRig(available: false)
        rig.settings.set(SettingKey<Bool>.sensorsUndocumented, false)
        rig.session.open()
        #expect(rig.session.relativeCaption == "Relative only. Weighing needs undocumented sensors.")
    }

    @Test func pressureEventsDriveTheRelativeLevel() {
        let rig = SessionRig(available: false)
        rig.session.open()
        for i in 0..<60 {
            rig.clock.advance(by: 0.01)
            rig.session.ingestPressure(stage: i < 30 ? 1 : 2, pressure: 0.5)
        }
        #expect(rig.session.reading.contacts == 1)
        #expect(rig.session.relativeLevel > 0.3)
        #expect(rig.session.relativeLevel <= 1)
    }

    @Test func normalisedOnlyFramesAreRelativeUntilCalibrated() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 2), grams: false)
        #expect(rig.session.isRelative)
        #expect(rig.session.relativeCaption?.contains("no grams") == true)
    }

    // MARK: Flow

    @Test func fingerTaresThenTwentyGramsReadsStableWithOneHaptic() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7))
        #expect(rig.session.reading.phase == .stable)
        #expect(abs((rig.session.heroGrams ?? 0) - 20) < 0.6)
        #expect(rig.session.copyText?.hasSuffix(" g") == true)
        #expect(rig.haptics.count == 1)
        #expect(rig.session.logCurrent() != nil)
    }

    @Test func overRangeShowsNoNumber() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 400, stepAt: 3, duration: 6))
        #expect(rig.session.reading.phase == .overRange)
        #expect(rig.session.heroGrams == nil)
        #expect(rig.session.copyText == nil)
    }

    @Test func holdFreezesTheDigitsAndLogNeedsAStableReading() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 3))
        #expect(rig.session.logCurrent() == nil)              // tared, nothing on the pad
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7).map {
            ScaleSample(time: $0.time + 3, raw: $0.raw, contacts: 1)
        })
        rig.session.toggleHold()
        let held = rig.session.held
        #expect(held != nil)
        rig.feed([ScaleSample(time: 12, raw: 70, contacts: 1)])
        #expect(rig.session.heroGrams == held)                // frozen
        rig.session.toggleHold()
        #expect(rig.session.held == nil)
    }

    @Test func tareKeyZeroesWhateverIsOnThePad() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7))
        #expect(rig.session.reading.phase == .stable)
        rig.session.tare()
        #expect(rig.session.reading.phase == .tared)
        #expect(rig.session.heroGrams == 0)
    }

    @Test func logRenamesAndExportsCSV() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7))
        let entry = rig.session.logCurrent(name: "Coin")
        #expect(entry?.name == "Coin")
        rig.session.rename(entry!.id, to: "Two coins")
        #expect(rig.session.log.first?.name == "Two coins")
        let csv = ScaleText.csv(rig.session.log, dateFormatter: { _ in "t" })
        #expect(csv.hasPrefix("name,grams,time,plus_minus,calibrated\nTwo coins,"))
        rig.session.clearLog()
        #expect(rig.session.log.isEmpty)
    }

    @Test func unitChoiceIsPersisted() {
        let rig = SessionRig()
        rig.session.toggleUnit()
        #expect(rig.session.unit == .ounces)
        #expect(rig.settings.get(ScaleSettings.unit) == .ounces)
    }

    @Test func pointerOutsideLampFollowsTheTracker() {
        let rig = SessionRig()
        rig.session.setPointerOutside(true)
        #expect(rig.session.pointerOutside)
        rig.session.setPointerOutside(false)
        #expect(!rig.session.pointerOutside)
    }

    // MARK: Calibration

    @Test func applyingACalibrationPersistsItAndScalesTheReading() {
        let rig = SessionRig()
        rig.session.open()
        let calibration = ScaleCalibration(engine: .contactForce, gain: 0.5,
                                           points: [CalibrationPoint(known: 5, raw: 10)], date: Date(), osBuild: "25F84")
        rig.session.applyCalibration(calibration)
        #expect(rig.settings.get(ScaleSettings.calibration) == calibration)
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7))
        #expect(abs((rig.session.heroGrams ?? 0) - 10) < 0.5)        // 20 raw at gain 0.5
        #expect(!rig.session.isRelative)
        #expect(rig.session.plusMinus != nil)
    }

    @Test func aNewCalibrationIsStampedWithTheForceDevice() {
        let rig = SessionRig()
        rig.force.deviceFamilyID = 110
        rig.force.surface = TrackpadSurface(isBuiltIn: true, widthMillimeters: 121.94, heightMillimeters: 74.08)
        let calibration = ScaleCalibration(engine: .contactForce, gain: 0.5,
                                           points: [CalibrationPoint(known: 5, raw: 10)], date: Date(), osBuild: "25F84")
        rig.session.applyCalibration(calibration)
        let stored = rig.settings.get(ScaleSettings.calibration)
        #expect(stored?.deviceFamilyID == 110)
        #expect(stored?.surface == "built-in trackpad, 121.9 × 74.1 mm")
        rig.session.applyCalibration(nil)
        #expect(rig.settings.get(ScaleSettings.calibration) == nil)
    }

    @Test func aCalibrationFromAnotherEngineIsNotApplied() {
        let rig = SessionRig()
        rig.settings.set(ScaleSettings.calibration, ScaleCalibration(
            engine: .pressureEvent, gain: 0.5, points: [], date: Date(), osBuild: "25F84"))
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 3, duration: 7))
        #expect(abs((rig.session.heroGrams ?? 0) - 20) < 0.6)
    }

    @Test func calibrationFromAnotherOSBuildAsksForARecheck() {
        let rig = SessionRig(osBuild: "25F90")
        rig.settings.set(ScaleSettings.calibration, ScaleCalibration(
            engine: .contactForce, gain: 1, points: [], date: Date(), osBuild: "25F84"))
        rig.session.open()
        #expect(rig.session.needsRecheck)
    }

    @Test func calibrationModelWalksTheSheetAndStoresTheResult() {
        let rig = SessionRig()
        rig.session.open()
        let model = CalibrationModel(session: rig.session)
        #expect(!model.canContinueFromTare)
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 3))
        #expect(model.canContinueFromTare)
        model.continueFromTare()
        #expect(model.flow.step == .placeMass)
        // One nickel (raw +4 on a 0.8 sensor), stable.
        func placeNickel(start: Double) {
            rig.feed(syntheticTrace(finger: 35, step: 4, stepAt: 0.2, duration: 2.5).map {
                ScaleSample(time: start + $0.time, raw: $0.raw, contacts: 1)
            })
        }
        #expect(!model.canCapture)                       // mass not chosen as a number? nickel is the default
        model.selected = ReferenceMass.all[1]
        placeNickel(start: 3.01)
        #expect(rig.session.reading.phase == .stable)
        model.phaseChanged(.tared)
        #expect(model.canCapture)
        model.capture()
        #expect(model.flow.step == .repeatMass(known: 5))
        #expect(!model.canCapture)                       // must be removed first
        // Remove, then place again.
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 1.5).map { ScaleSample(time: 6.0 + $0.time, raw: $0.raw, contacts: 1) })
        model.phaseChanged(rig.session.reading.phase)
        placeNickel(start: 7.6)
        model.capture()
        #expect(model.flow.step == .review)
        model.finish()
        if case .finished(let calibration) = model.flow.step {
            #expect(abs(calibration.gain - 1.25) < 0.1)
            #expect(rig.settings.get(ScaleSettings.calibration)?.gain == calibration.gain)
        } else {
            Issue.record("calibration did not finish: \(model.flow.step)")
        }
    }

    @Test func customMassMustBeANumberInGrams() {
        #expect(MassInput.grams("5,67") == 5.67)
        #expect(MassInput.grams(" 12 ") == 12)
        #expect(MassInput.grams("abc") == nil)
        #expect(MassInput.grams("-3") == nil)
        #expect(MassInput.grams("5000") == nil)
    }

    @Test func checkModelMeasuresOnlyStableCalibratedReadings() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 10, stepAt: 3, duration: 7))
        let model = CheckModel(session: rig.session)
        model.selected = ReferenceMass(name: "Custom", grams: nil)
        model.customText = "10"
        #expect(model.canMeasure)
        model.measure()
        #expect(model.result?.passes == true)
        model.customText = "20"
        model.measure()
        #expect(model.result?.passes == false)            // a 10 g reading against a 20 g mass
    }
}

/// The user's bug (P1): the window opened but the weight stayed at 0 g. The force stream itself
/// works on the target Mac; what read 0 g was the lift-off path (the finger left, came back with
/// the item on the pad, and the auto-zero swallowed the item) and the "no finger" state, which
/// drew a 0 g tape. These pin the fix with a mocked force source.
@MainActor @Suite struct ScaleLiftOffAndAvailabilityTests {
    /// Frames from the mocked source turn into grams after an explicit Tare.
    @Test func framesTurnIntoGramsAfterTare() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 1.2))
        rig.session.tare()
        #expect(rig.session.reading.phase == .tared)
        #expect(rig.session.heroGrams == 0)
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 0.2, duration: 3).map {
            ScaleSample(time: 1.2 + $0.time, raw: $0.raw, contacts: 1)
        })
        #expect(abs((rig.session.heroGrams ?? 0) - 20) < 0.6)
        #expect(rig.session.guidance == nil)
    }

    @Test func liftOffShowsLiftOffDetectedInsteadOfZero() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 20, stepAt: 2, duration: 5))
        #expect((rig.session.heroGrams ?? 0) > 15)
        rig.clock.advance(by: 0.01)
        rig.force.emit(ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: 5.01))
        #expect(rig.session.liftOffDetected)
        #expect(rig.session.heroGrams == nil)
        #expect(rig.session.copyText == nil)
        #expect(rig.session.guidance?.title == "Lift-off detected")
    }

    @Test func framesStoppingAlsoReadsAsLiftOff() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 2))
        rig.clock.advance(by: 1)                        // no frames: the watchdog lifts
        #expect(rig.session.liftOffDetected)
        #expect(rig.session.heroGrams == nil)
    }

    /// Before the fix this read "0.0 g, Ready" for good.
    @Test func fingerBackWithTheItemAlreadyOnThePadAsksForTareNotZero() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 2))
        #expect(rig.session.reading.phase == .tared)
        rig.clock.advance(by: 0.01)
        rig.force.emit(ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: 2.01))
        rig.feed(syntheticTrace(finger: 55, step: 0, duration: 3).map {
            ScaleSample(time: 2.5 + $0.time, raw: $0.raw, contacts: 1)
        })
        #expect(rig.session.reading.phase != .tared)
        #expect(rig.session.heroGrams == nil)
        #expect(rig.session.awaitingTare)
        #expect(rig.session.guidance?.title == "Press Tare")
    }

    @Test func theFirstPromptSaysToKeepTheFingerOnTheItem() {
        let rig = SessionRig()
        rig.session.open()
        #expect(!rig.session.liftOffDetected)
        #expect(rig.session.heroGrams == nil)
        #expect(rig.session.guidance?.text == ScaleSession.restGuidance)
        #expect(ScaleSession.restGuidance.contains("press Tare"))
        #expect(ScaleSession.restGuidance.contains("keeping your finger on it"))
    }

    /// A start that fails says so plainly instead of waiting on a stream that never delivers.
    @Test func aFailedStartSaysWeighingIsUnavailable() {
        let force = FailingForce()
        let settings = FakeSettings()
        let clock = ManualClock()
        let session = ScaleSession(force: force, settings: settings, scheduler: clock, uptime: { clock.now })
        session.open()
        #expect(force.startCalls == 1)
        #expect(session.mode == .pressureEvent)
        #expect(session.subscriptionCount == 0)
        #expect(session.guidance?.title == "Weighing unavailable")
        #expect(session.unavailableMessage?.contains("can't read the trackpad's force sensor") == true)
        #expect(session.heroGrams == nil)
    }

    @Test func undocumentedSensorsOffSaysWhichSettingToTurnOn() {
        let rig = SessionRig(available: false)
        rig.settings.set(SettingKey<Bool>.sensorsUndocumented, false)
        rig.session.open()
        #expect(rig.session.guidance?.text.contains("Settings > Sensors") == true)
    }

    /// The force path can turn available after the panel was first opened (the hub is installed
    /// or "Undocumented sensors" is switched on): every open checks again and subscribes.
    @Test func availabilityIsCheckedOnEveryOpen() {
        let rig = SessionRig(available: false)
        rig.session.open()
        #expect(rig.force.subscriberCount == 0)
        rig.session.close()
        rig.force.isAvailable = true
        rig.session.open()
        #expect(rig.session.mode == .contactForce)
        #expect(rig.force.subscriberCount == 1)
        rig.feed(syntheticTrace(finger: 35, step: 12, stepAt: 2, duration: 5))
        #expect(abs((rig.session.heroGrams ?? 0) - 12) < 0.6)
    }

    /// Closing the window stops the stream (the device stops with its last subscriber) and
    /// leaves no timer behind; nothing polls while it is closed.
    @Test func closeStopsTheStreamAndLeavesNoTimer() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(syntheticTrace(finger: 35, step: 0, duration: 1))
        rig.session.close()
        #expect(rig.force.subscriberCount == 0)
        #expect(rig.clock.pendingCount == 0)
        #expect(rig.session.guidance == nil)
    }
}

/// A force path that looks available until `start` fails, as `LiveTrackpadForce` does when the
/// device cannot be started.
@MainActor private final class FailingForce: TrackpadForceProviding {
    private(set) var isAvailable = true
    private(set) var startCalls = 0
    func start(_ onFrame: @escaping @MainActor (ForceFrame) -> Void) -> ObservationToken {
        startCalls += 1
        isAvailable = false
        return ObservationToken {}
    }
}

/// Spec 9.4: "a unit test and a grep enforce it". Nothing but QalmScale starts the force stream,
/// and QalmScale does so in exactly one place.
@Suite struct ForceStreamOwnershipTests {
    private static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
    }

    private static func swiftFiles(under directory: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    private static func codeLines(_ url: URL) -> [String] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") && !$0.hasPrefix("*") && !$0.hasPrefix("/*") }
    }

    @Test func noOtherTargetCallsForceStart() {
        let scaleDir = Self.sources.appendingPathComponent("QalmScale").path
        var offenders: [String] = []
        for file in Self.swiftFiles(under: Self.sources) where !file.path.hasPrefix(scaleDir) {
            if Self.codeLines(file).contains(where: { $0.contains("force.start") }) { offenders.append(file.lastPathComponent) }
        }
        #expect(offenders.isEmpty, "force.start outside QalmScale: \(offenders)")
    }

    @Test func scaleStartsTheStreamInExactlyOnePlace() {
        let scaleDir = Self.sources.appendingPathComponent("QalmScale")
        let calls = Self.swiftFiles(under: scaleDir).flatMap { file in
            Self.codeLines(file).filter { $0.contains("force.start") }
        }
        #expect(calls.count == 1)
    }
}
