import AppKit
import QalmCore
import SwiftUI
import Testing
@testable import QalmScale

/// Every state and mode of the bench-instrument panel renders offscreen (spec 1.3, 1.4). A failed
/// or blank render has almost no distinct colours; a real panel has many.
@MainActor @Suite struct ScaleFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(ScaleFeature.id == .scale)
    }

    private func renders<V: View>(_ view: V, size: CGSize = ScalePanelView.panelSize, dark: Bool = false,
                                  _ comment: Comment) {
        guard let rep = ScaleRender.bitmap(view, size: size, dark: dark) else {
            Issue.record("no bitmap: \(comment)")
            return
        }
        #expect(rep.pixelsWide == Int(size.width))
        #expect(ScaleRender.distinctColours(rep) > 20, comment)
    }

    @Test func rendersInEveryPhase() {
        let cases: [(String, SessionRig, ScalePhase?)] = [
            ("no contact", ScaleFixtures.noContact(), .noContact),
            ("settling", ScaleFixtures.settling(), .settling),
            ("tared", ScaleFixtures.tared(), .tared),
            ("weighing", ScaleFixtures.weighing(), .weighing),
            ("stable", ScaleFixtures.stableTwoContacts(), .stable),
            ("over range", ScaleFixtures.overRange(), .overRange),
        ]
        for (name, rig, phase) in cases {
            if let phase { #expect(rig.session.reading.phase == phase, "\(name)") }
            renders(ScaleFixtures.panel(rig), "\(name)")
        }
        renders(ScaleFixtures.panel(ScaleFixtures.stableTwoContacts()), dark: true, "stable, dark")
    }

    @Test func rendersRelativePausedAndPointerOutside() {
        let relative = ScaleFixtures.relative()
        #expect(relative.session.isRelative && relative.session.mode == .pressureEvent)
        renders(ScaleFixtures.panel(relative), "relative")
        let paused = ScaleFixtures.paused()
        #expect(paused.session.isPaused)
        renders(ScaleFixtures.panel(paused), "paused")
        let outside = ScaleFixtures.pointerOutside()
        #expect(outside.session.pointerOutside)
        renders(ScaleFixtures.panel(outside), "pointer outside")
        // Relative because the sensor reports only a normalised value, not because of the engine.
        let normalised = ScaleFixtures.rig(calibrated: false)
        normalised.session.open()
        normalised.feed(syntheticTrace(finger: 35, step: 10, stepAt: 3, duration: 6), grams: false)
        #expect(normalised.session.isRelative && normalised.session.mode == .contactForce)
        renders(ScaleFixtures.panel(normalised), "relative, normalised only")
    }

    @Test func rendersEachMode() {
        let stable = ScaleFixtures.stableTwoContacts()
        renders(ScaleFixtures.panel(stable, mode: .calibrate), "calibrate, tare step")
        let (placeRig, place) = ScaleFixtures.calibrationPlaceMass()
        #expect(place.flow.step == .placeMass)
        #expect(place.captureProgress > 0 && place.captureProgress < 1)
        renders(ScaleFixtures.panel(placeRig, mode: .calibrate, calibration: place), "calibrate, place")
        let (reviewRig, review) = ScaleFixtures.calibrationReview()
        #expect(review.flow.step == .review)
        #expect(review.flow.points.count == 3)
        renders(ScaleFixtures.panel(reviewRig, mode: .calibrate, calibration: review), "calibrate, review")
        review.finish()
        renders(ScaleFixtures.panel(reviewRig, mode: .calibrate, calibration: review), "calibrate, finished")
        let rejected = CalibrationModel(session: stable.session)
        rejected.continueFromTare()
        rejected.capture()
        renders(ScaleFixtures.panel(stable, mode: .calibrate, calibration: rejected), "calibrate, after capture")
        let check = CheckModel(session: stable.session)
        check.selected = ReferenceMass(name: "Custom", grams: nil)
        check.customText = "23"
        check.measure()
        #expect(check.result != nil)
        renders(ScaleFixtures.panel(stable, mode: .check, check: check), "check")
        renders(ScaleFixtures.panel(stable, mode: .sensor), "sensor check")
        renders(ScaleFixtures.panel(ScaleFixtures.history(), mode: .history), "history")
        renders(ScaleFixtures.panel(stable, mode: .history), "history, empty")
        renders(ScaleFixtures.panel(stable, mode: .about), "about")
    }

    @Test func rendersTheInspectorAndSettings() {
        let stable = ScaleFixtures.stableTwoContacts()
        renders(ScaleInspector(session: stable.session, maxRaw: 300, openAbout: {}),
                size: CGSize(width: ScaleInspector.width, height: ScaleInspector.height), "inspector")
        let settings = FakeSettings()
        settings.set(ScaleSettings.history, ScaleFixtures.historyEntries)
        renders(ScaleSettingsView(settings: settings, openScale: {}), size: CGSize(width: 520, height: 900), "settings")
    }
}
