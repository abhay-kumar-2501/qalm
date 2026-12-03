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
            ("too heavy", rig(trace(item: 600, itemAt: 2, duration: 3)), .tooHeavy),
            ("lifted early", rig(trace(item: 50, itemAt: 2, duration: 2.3), lift: 2.3), .lifted(last: nil)),
            ("two fingers", rig(trace(duration: 1).map { Frame(time: $0.time, raw: $0.raw, contacts: 2) }), .tooManyContacts),
            ("too light", rig(trace(finger: 3, jitter: 0, duration: 1)), .zeroing(tooHard: false, tooLight: true)),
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

    @Test func rendersEachCalibrationStep() {
        let rig = SessionRig()
        rig.session.open()
        rig.session.beginCalibration()
        renders(panel(rig), "pick")
        rig.session.calibration?.reference = .custom
        renders(panel(rig), "pick custom")
        rig.session.calibration?.customText = "50"
        rig.session.calibration?.start()
        renders(panel(rig), "weigh")
        rig.session.calibration?.captured(rawStep: 42)
        renders(panel(rig), "weigh again")
        rig.session.calibration?.itemRemoved()
        rig.session.calibration?.captured(rawStep: 20)
        #expect(rig.session.calibration?.step == .result(.inconsistent))
        renders(panel(rig), "rejected")
        rig.session.calibration?.step = .result(.accepted(gain: 1.1))
        renders(panel(rig), "accepted")
    }

    @Test func rendersSettings() {
        let settings = FakeSettings()
        let store = CalibrationStore(settings: settings, force: FakeTrackpadForce(deviceFamilyID: 110), model: "Mac16,12")
        renders(ScaleSettingsView(store: store, settings: settings, openScale: {}), size: CGSize(width: 520, height: 640),
                "settings, not calibrated")
        store.save(CalibrationRecord(gain: 1.08, reference: "10 US nickels", date: Date(timeIntervalSince1970: 0)))
        renders(ScaleSettingsView(store: store, settings: settings, openScale: {}), size: CGSize(width: 520, height: 640),
                "settings, calibrated")
    }

    @Test func copyMatchesTheDesign() {
        #expect(ScaleCopy.status(.idle) == "Rest one fingertip on the empty trackpad.")
        #expect(ScaleCopy.status(.ready) == "Ready. Set the item down near the middle of the trackpad, next to your finger.")
        #expect(ScaleCopy.status(.locked(grams: 12)) == "Stable")
        #expect(ScaleCopy.status(.lifted(last: nil)) == "Lifted too soon. Keep your finger down until it says Stable.")
        #expect(ScaleCopy.footer(calibrated: false).hasSuffix("· Not calibrated"))
        #expect(!ScaleCopy.footer(calibrated: true).contains("Not calibrated"))
        #expect(ScaleCopy.accuracy == "Roughly ±5 g, best between 20 and 300 g. Less accurate near the edges. Not for postage, medicine or trade.")
        #expect(ScaleCopy.status(.tooManyContacts) == "Use one finger only. Metal items can count as a touch — set them on a sheet of paper.")
        #expect(ScaleCopy.status(.zeroing(tooHard: false, tooLight: true)) == "Press a little more firmly.")
        #expect(!ScaleLimits.points.isEmpty && !ScaleLimits.title.isEmpty)
    }
}
