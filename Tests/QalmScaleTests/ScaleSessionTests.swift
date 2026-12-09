import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmScale

@MainActor @Suite struct ScaleSessionTests {
    @Test func theDeviceRunsOnlyWhileOpen() {
        let rig = SessionRig()
        #expect(rig.force.subscriberCount == 0)
        rig.session.open()
        #expect(rig.force.subscriberCount == 1)
        #expect(rig.session.subscriptionCount == 1)
        rig.session.open()                                   // idempotent
        #expect(rig.force.subscriberCount == 1)
        rig.session.close()
        #expect(rig.force.subscriberCount == 0)
        #expect(rig.session.subscriptionCount == 0)
        #expect(rig.clock.pendingCount == 0)                 // no timer left behind
    }

    @Test func framesBecomeALockedReadingWithOneHaptic() throws {
        let rig = SessionRig()
        rig.session.open()
        #expect(rig.session.reading.grams == nil)            // "—", never a fake 0 g
        rig.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        #expect(rig.session.reading.isStable)
        let grams = try #require(rig.session.reading.grams)
        #expect(abs(grams - 50) <= 3)
        #expect(rig.haptics.count == 1)
        #expect(rig.announcements.texts == ["about \(Int(grams.rounded())) g, stable"])   // VoiceOver, once per lock, "about" until calibrated
        #expect(rig.session.copyText == "≈ \(Int(grams.rounded())) g")
        #expect(rig.session.numberText == "≈ \(Int(grams.rounded())) g")
    }

    // MARK: Display

    @Test func ouncesFormatTheSameReading() {
        #expect(ScaleUnit.ounces.format(28.35) == "1.0 oz")
        #expect(ScaleUnit.grams.format(49.6) == "50 g")
        #expect(ScaleUnit.ounces.format(100) == "3.5 oz")
    }

    @Test func aNegativeValueIsNeverShown() throws {
        #expect(ScaleUnit.grams.format(-3) == "0 g")
        #expect(ScaleUnit.ounces.format(-3) == "0.0 oz")
        // A finger that relaxes 10 below its zero shows 0, never a negative.
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, duration: 2))
        rig.feed(trace(finger: 30, from: 2, duration: 0.4))
        #expect(rig.session.reading.grams == 0)
        #expect(rig.session.numberText == "≈ 0 g")
    }

    @Test func theNumberCarriesTheUnitTheApproximationAndTheLimit() throws {
        let rig = SessionRig()
        rig.session.open()
        #expect(rig.session.numberText == "—")
        rig.feed(trace(finger: 40, item: 100, itemAt: 2, duration: 5))
        #expect(rig.session.numberText == "≈ \(Int(try #require(rig.session.reading.grams).rounded())) g")
        rig.session.unit = .ounces
        #expect(rig.session.numberText.hasPrefix("≈ ") && rig.session.numberText.hasSuffix(" oz"))
        // Out of range: no number, the limit in the user's unit.
        rig.feed(trace(finger: 40, item: 350, itemAt: 0, from: 5, duration: 2))
        #expect(rig.session.reading.state == .over(limit: 300))
        #expect(rig.session.numberText == "Over 10.6 oz")
        #expect(rig.session.copyText == nil)
        rig.session.unit = .grams
        #expect(rig.session.numberText == "Over 300 g")
        // Calibrated: no ≈.
        let record = CalibrationRecord(points: [CalibrationPoint(raw: 50, grams: 50), CalibrationPoint(raw: 100, grams: 100)],
                                       item: "US nickel", itemGrams: 5, perStep: 10, date: Date(timeIntervalSince1970: 0))
        rig.session.close()
        rig.settings.set(ScaleSettings.calibrations, ["110-Mac16,12": record])
        rig.session.open()
        rig.feed(trace(finger: 40, item: 100, itemAt: 2, from: 10, duration: 5))
        #expect(rig.session.numberText == "100 g")
        #expect(rig.session.copyText == "100 g")
        // Past 1.5 × the heaviest calibration load (100 g) the reading is extrapolated: ≈ again.
        rig.feed(trace(finger: 40, item: 200, itemAt: 0, from: 15, duration: 3))
        _ = try #require(rig.session.reading.grams)
        #expect(rig.session.numberText.hasPrefix("≈ "), "\(rig.session.numberText)")
        rig.feed(trace(finger: 40, item: 350, itemAt: 0, from: 18, duration: 2))     // the range never shrinks below 300 g
        #expect(rig.session.numberText == "Over 300 g")
    }

    @Test func liftOffKeepsTheValueDimmedAndANewTouchStartsOver() throws {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let locked = try #require(rig.session.reading.grams)
        rig.lift(at: 5)
        #expect(rig.session.reading.state == .lifted(last: locked))
        #expect(rig.session.reading.isDimmed)
        #expect(ScaleCopy.status(rig.session.reading.state).hasPrefix("Finger lifted"))
        rig.feed(trace(finger: 30, from: 6, duration: 1.5))
        #expect(rig.session.reading.state == .ready)
        #expect(rig.session.reading.grams == 0)
    }

    @Test func framesStoppingCountsAsALift() throws {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, item: 50, itemAt: 2, duration: 5))
        let locked = try #require(rig.session.reading.grams)
        rig.clock.advance(by: 0.2)
        #expect(rig.session.reading.isStable)
        rig.clock.advance(by: 0.2)
        #expect(rig.session.reading.state == .lifted(last: locked))
    }

    @Test func sensorsOffShowsWhyAndStartsNothing() {
        let rig = SessionRig { $0.set(.sensorsUndocumented, false) }
        rig.session.open()
        #expect(rig.session.availability == .sensorsOff)
        #expect(rig.force.subscriberCount == 0)
        let disabled = SessionRig { $0.set(SettingKey<Bool>.featureEnabled(.sensors), false) }
        disabled.session.open()
        #expect(disabled.session.availability == .sensorsOff)
        #expect(ScaleCopy.sensorsOff.contains("Settings > Sensors"))
    }

    @Test func noForceDeviceSaysSo() {
        let rig = SessionRig(available: false)
        rig.session.open()
        #expect(rig.session.availability == .unavailable)
        #expect(rig.force.subscriberCount == 0)
        rig.session.beginCalibration()
        #expect(rig.session.calibration == nil)
    }

    /// A failed start shows the reason for that opening only; the next opening tries again
    /// without touching any setting.
    @Test func anUnavailableOpenRetriesOnTheNextOpen() {
        let rig = SessionRig(available: false)
        rig.session.open()
        #expect(rig.session.availability == .unavailable)
        #expect(ScaleCopy.unavailable == "This Mac's built-in Force Touch trackpad isn't reporting force right now.")
        rig.force.isAvailable = true
        rig.session.close()
        rig.session.open()
        #expect(rig.session.availability == .ok)
        #expect(rig.force.subscriberCount == 1)
    }

    @Test func aSecondContactShowsNoNumberAndSaysWhy() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, duration: 2))
        rig.feed(trace(finger: 90, from: 2, duration: 1).map { Frame(time: $0.time, raw: $0.raw, contacts: 2) })
        #expect(rig.session.reading.state == .hold(paperCup: false))
        #expect(rig.session.reading.grams == nil)
        #expect(ScaleCopy.status(.hold(paperCup: false)) == "Hand off the pad — waiting…")
        #expect(rig.haptics.count == 0)
        rig.feed(trace(finger: 90, from: 3, duration: 3).map { Frame(time: $0.time, raw: $0.raw, contacts: 2) })
        #expect(rig.session.reading.state == .hold(paperCup: true))
        #expect(ScaleCopy.status(rig.session.reading.state).contains("paper cup"))
    }

    @Test func aPathWithoutGramsCannotWeigh() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, duration: 0.5), grams: false)
        #expect(rig.session.availability == .unavailable)
        #expect(rig.force.subscriberCount == 0)
        #expect(rig.session.reading.grams == nil)
    }

    @Test func noFrameWithinTenSecondsShowsAHint() {
        let rig = SessionRig()
        rig.session.open()
        rig.clock.advance(by: 9)
        #expect(!rig.session.showsNoTouchHint)
        rig.clock.advance(by: 1.5)
        #expect(rig.session.showsNoTouchHint)
        rig.feed(trace(finger: 40, from: 20, duration: 0.2))
        #expect(!rig.session.showsNoTouchHint)
    }

    @Test func pausesAfterThreeMinutesWithoutContactAndTareResumes() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, duration: 1))
        rig.lift(at: 1)
        rig.clock.advance(by: 179)
        #expect(!rig.session.isPaused)
        rig.clock.advance(by: 2)
        #expect(rig.session.isPaused)
        #expect(rig.force.subscriberCount == 0)
        rig.session.tare()
        #expect(!rig.session.isPaused)
        #expect(rig.force.subscriberCount == 1)
        rig.session.close()
        #expect(rig.force.subscriberCount == 0)
    }

    @Test func publishesAtMostThirtyTimesASecond() {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(trace(finger: 40, duration: 2))
        #expect(rig.session.reading.state == .ready)
        // A load rising every frame for 1 s: 125 different values, at most ~30 published.
        var published = 0
        var last = rig.session.reading
        for i in 0..<125 {
            let t = 2 + Double(i) / 125
            rig.clock.advance(by: 1.0 / 125)
            rig.force.emit(ForceFrame(grams: 40 + Double(i), normalized: 0, contacts: 1, timestamp: t))
            if rig.session.reading != last {
                published += 1
                last = rig.session.reading
            }
        }
        #expect(published >= 20 && published <= 32, "\(published)")
    }

    /// The panel the scale uses, wired like `ScalePanelController` does it. Invisible and click-through,
    /// so a test never puts a window on the owner's screen.
    private func testPanel(_ rig: SessionRig) -> FloatingPanel {
        _ = NSApplication.shared
        let panel = FloatingPanel(size: NSSize(width: 100, height: 100))
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.onEscape = { rig.session.escape() }
        panel.onClose = { rig.session.close() }
        return panel
    }

    @Test func escCancelsCalibrationFirst() {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        let panel = testPanel(rig)
        panel.cancelOperation(nil)
        #expect(rig.session.calibration == nil)
        #expect(rig.session.isOpen)
    }

    @Test(.enabled(if: !NSScreen.screens.isEmpty)) func escThenClosesThePanelAndStopsTheDevice() throws {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        let panel = testPanel(rig)
        panel.orderFrontRegardless()
        try #require(panel.isVisible)
        panel.cancelOperation(nil)
        #expect(rig.session.calibration == nil)
        #expect(panel.isVisible)
        panel.cancelOperation(nil)
        #expect(!panel.isVisible)
        #expect(!rig.session.isOpen)
        #expect(rig.force.subscriberCount == 0)
    }

    // MARK: Settings changed while the panel is open

    /// Turning a sensor switch off stops every sensor stream: the panel must say why at once, and
    /// weigh again when it comes back on, without being reopened.
    @Test func aSensorSwitchChangedWhileOpenIsFollowed() {
        for key in [SettingKey<Bool>.sensorsUndocumented, SettingKey<Bool>.featureEnabled(.sensors)] {
            let rig = SessionRig()
            rig.session.open()
            rig.feed(trace(finger: 40, duration: 2))
            #expect(rig.session.reading.state == .ready)
            rig.settings.set(key, false)
            #expect(rig.session.availability == .sensorsOff, "\(key.name)")
            #expect(rig.force.subscriberCount == 0)
            #expect(rig.session.reading == .idle)
            rig.settings.set(key, true)
            #expect(rig.session.availability == .ok, "\(key.name)")
            #expect(rig.force.subscriberCount == 1)
            rig.feed(trace(finger: 40, from: 3, duration: 2))
            #expect(rig.session.reading.state == .ready)
            rig.session.close()
            rig.settings.set(key, false)                     // a closed panel no longer listens
            #expect(rig.force.subscriberCount == 0)
            #expect(rig.session.availability == .ok)
        }
    }

    @Test func aUnitChangedInSettingsShowsInTheOpenPanel() {
        let rig = SessionRig()
        rig.session.open()
        #expect(rig.session.unit == .grams)
        rig.settings.set(ScaleSettings.unit, .ounces)
        #expect(rig.session.unit == .ounces)
        rig.session.unit = .grams                            // the panel's own change is saved
        #expect(rig.settings.get(ScaleSettings.unit) == .grams)
    }

    /// While calibrating the engine reads raw units: VoiceOver hears the steps, never raw units as grams.
    @Test func calibrationAnnouncesStepsNotRawUnitsAsGrams() {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        rig.session.calibration?.start()
        rig.feed(synth(duration: 13, seed: 5, finger: { t in 40 + min(t, 2.5) }, load: steps([(3.5, 50), (8.5, 100)])))
        #expect(rig.session.calibration?.stage == .back)
        #expect(rig.haptics.count >= 2)
        #expect(!rig.announcements.texts.contains { $0.contains("stable") }, "\(rig.announcements.texts)")
        #expect(rig.announcements.texts.prefix(3) == ["Zero set. Pour in 10 coins.", "10 coins measured. Pour in 10 more.",
                                                       "20 coins measured. Take them all out."])
    }
}

@Suite struct ScalePlacementTests {
    @Test func centresThePanelUnderThePointerAndKeepsItOnScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let size = CGSize(width: 360, height: 300)
        let centre = CGPoint(x: 180, y: 150)
        #expect(ScalePlacement.origin(pointer: CGPoint(x: 700, y: 400), zoneCenter: centre, panelSize: size, visible: visible)
            == CGPoint(x: 520, y: 250))
        #expect(ScalePlacement.origin(pointer: CGPoint(x: 10, y: 5), zoneCenter: centre, panelSize: size, visible: visible)
            == CGPoint(x: 0, y: 0))
        #expect(ScalePlacement.origin(pointer: CGPoint(x: 1460, y: 915), zoneCenter: centre, panelSize: size, visible: visible)
            == CGPoint(x: 1110, y: 620))
    }
}

/// Nothing but QalmScale starts the force stream, and QalmScale does so in exactly one place.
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
