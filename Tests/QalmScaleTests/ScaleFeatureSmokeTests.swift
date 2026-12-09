import AppKit
import QalmCore
import SwiftUI
import Testing
@testable import QalmScale

/// The panel renders offscreen in every state; a failed or blank render has almost no colours.
@MainActor @Suite struct ScaleFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(ScaleFeature.id == .scale)
        #expect(ScaleFeature.hotkeyID == "scale.toggle")
    }

    private func panel(_ rig: SessionRig) -> ScalePanelView {
        ScalePanelView(session: rig.session, actions: ScalePanelActions(copy: { _ in }, close: {}, openSettings: {}))
    }

    private func renders<V: View>(_ view: V, size: CGSize = ScalePanelView.panelSize, dark: Bool = false,
                                  _ comment: Comment) {
        guard let rep = ScaleRender.bitmap(view, size: size, dark: dark) else {
            Issue.record("no bitmap: \(comment)")
            return
        }
        #expect(ScaleRender.distinctColours(rep) > 8, comment)
    }

    private func rig(_ frames: [Frame], lift: Double? = nil) -> SessionRig {
        let rig = SessionRig()
        rig.session.open()
        rig.feed(frames)
        if let lift { rig.lift(at: lift) }
        return rig
    }

    @Test func rendersEveryState() {
        let cases: [(String, SessionRig, ScaleState?)] = [
            ("idle", rig([]), .idle),
            ("zeroing", rig(trace(duration: 0.2)), .zeroing(tooHard: false)),
            ("too hard", rig(trace(finger: 200, duration: 1)), .zeroing(tooHard: true)),
            ("ready", rig(trace(duration: 2)), .ready),
            ("settling", rig(trace(item: 50, itemAt: 2, duration: 2.3)), .settling),
            ("too heavy", rig(trace(item: 600, itemAt: 2, duration: 3)), .over(limit: 300)),
            ("lifted early", rig(trace(item: 50, itemAt: 2, duration: 2.3), lift: 2.3), .lifted(last: nil)),
            ("two fingers", rig(trace(duration: 1).map { Frame(time: $0.time, raw: $0.raw, contacts: 2) }), .hold(paperCup: false)),
            ("too light", rig(trace(finger: 3, jitter: 0, duration: 1)), .zeroing(tooHard: false, tooLight: true)),
            ("metal item, long", rig(synth(duration: 4, contacts: { _ in 2 })), .hold(paperCup: true)),
            ("too shaky", rig(synth(duration: 10, finger: { t in 40 + 15 * max(0, t - 3) }, load: steps([(2.5, 50)]))), .tooShaky),
        ]
        for (name, rig, state) in cases {
            if let state { #expect(rig.session.reading.state == state, "\(name)") }
            renders(panel(rig), "\(name)")
        }
        let locked = rig(trace(item: 50, itemAt: 2, duration: 5))
        #expect(locked.session.reading.isStable)
        renders(panel(locked), "locked")
        renders(panel(locked), dark: true, "locked, dark")
        locked.lift(at: 5)
        renders(panel(locked), "lifted with a value")
    }

    @Test func rendersFallbacksAndPause() {
        let off = SessionRig { $0.set(.sensorsUndocumented, false) }
        off.session.open()
        renders(panel(off), "sensors off")
        let unavailable = SessionRig(available: false)
        unavailable.session.open()
        renders(panel(unavailable), "unavailable")
        let paused = SessionRig()
        paused.session.open()
        paused.clock.advance(by: 200)
        #expect(paused.session.isPaused)
        #expect(paused.session.showsNoTouchHint)
        renders(panel(paused), "paused with hint")
    }

    @Test func rendersEachCalibrationScreen() {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        renders(panel(rig), "set up")
        rig.session.calibration?.coin = .custom
        renders(panel(rig), "set up, other coin")
        rig.session.calibration?.customText = "5"
        rig.session.calibration?.start()
        for (stage, frames) in [(CalibrationFlow.Stage.zero, trace(duration: 0.3)),
                                (.first, trace(itemAt: 2, duration: 2.2)),
                                (.second, trace(item: 50, itemAt: 2, duration: 2.3)),
                                (.back, trace(item: 50, itemAt: 2, duration: 2.3))] {
            rig.session.calibration?.step = .running(stage)
            rig.feed(frames)
            renders(panel(rig), "running \(stage)")
            rig.lift(at: frames.last?.time ?? 0)
        }
        rig.session.calibration?.step = .result(.failed(.notLinear(read: 71, expected: 100)))
        renders(panel(rig), "rejected")
        rig.session.calibration?.step = .result(.accepted(points: [CalibrationPoint(raw: 48, grams: 50), CalibrationPoint(raw: 97, grams: 100)]))
        renders(panel(rig), "accepted")
        renders(panel(rig), dark: true, "accepted, dark")
    }

    @Test func rendersSettings() {
        let settings = FakeSettings()
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        renders(ScaleSettingsView(store: store, settings: settings, openScale: {}), size: CGSize(width: 520, height: 640),
                "settings, not calibrated")
        store.save(CalibrationRecord(points: [CalibrationPoint(raw: 48, grams: 50), CalibrationPoint(raw: 97, grams: 100)],
                                     item: "US nickel", itemGrams: 5, perStep: 10, date: Date(timeIntervalSince1970: 0)))
        renders(ScaleSettingsView(store: store, settings: settings, openScale: {}), size: CGSize(width: 520, height: 640),
                "settings, calibrated")
    }

    /// Settings > Scale stays current while it is open: a calibration saved in the panel, and the
    /// unit changed there, show at once; Reset removes the record.
    @Test func theSettingsPaneFollowsCalibrationAndUnitChanges() {
        let settings = FakeSettings()
        let force = FakeTrackpadForce(deviceFamilyID: 110)
        let model = ScaleSettingsModel(store: CalibrationStore(settings: settings, force: force, model: "Mac16,12"), settings: settings)
        #expect(model.record == nil && model.unit == .grams)
        let saved = CalibrationRecord(points: [CalibrationPoint(raw: 48, grams: 50), CalibrationPoint(raw: 97, grams: 100)],
                                      item: "US nickel", itemGrams: 5, perStep: 10, date: Date(timeIntervalSince1970: 0))
        CalibrationStore(settings: settings, force: force, model: "Mac16,12").save(saved)       // the panel saves
        #expect(model.record == saved)
        settings.set(ScaleSettings.unit, .ounces)                                                // the panel's unit
        #expect(model.unit == .ounces)
        model.unit = .grams
        #expect(settings.get(ScaleSettings.unit) == .grams)
        model.reset()
        #expect(model.record == nil)
        #expect(settings.get(ScaleSettings.calibrations).isEmpty)
    }

    @Test func copyMatchesTheDesign() {
        #expect(ScaleCopy.status(.idle) == "Rest one fingertip on the empty trackpad.")
        #expect(ScaleCopy.status(.ready) == "Ready. Set the item down near the middle of the trackpad, next to your finger.")
        #expect(ScaleCopy.status(.locked(grams: 12)) == "Stable")
        #expect(ScaleCopy.status(.lifted(last: nil)) == "Lifted too soon. Keep your finger down until it says Stable.")
        #expect(ScaleCopy.calibrationLine(nil) == "Not calibrated")
        #expect(ScaleCopy.accuracy == "Roughly ±5 g, best between 20 and 300 g. Less accurate near the edges. Not for postage, medicine or trade.")
        #expect(ScaleCopy.status(.hold(paperCup: false)) == "Hand off the pad — waiting…")
        #expect(ScaleCopy.status(.hold(paperCup: true)) == "A metal item counts as a touch. Put it in a paper cup.")
        #expect(ScaleCopy.status(.tooShaky) == "Too shaky. Rest your wrist and touch lightly.")
        #expect(ScaleCopy.status(.over(limit: 150)) == "Over 150 g. Take it off.")
        #expect(ScaleCopy.status(.zeroing(tooHard: false, tooLight: true)) == "Press a little more firmly.")
        #expect(!ScaleLimits.points.isEmpty && !ScaleLimits.title.isEmpty)
    }
}
