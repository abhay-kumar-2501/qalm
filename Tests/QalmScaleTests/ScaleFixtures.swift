import Foundation
import QalmCore
import SwiftUI
@testable import QalmScale

/// Panel states built from fake frames, shared by the smoke tests and the snapshot renders.
@MainActor enum ScaleFixtures {
    /// 14:02 on 1 Dec 2026, local time.
    static var fixtureDate: Date {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour, components.minute) = (2026, 12, 1, 14, 2)
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    static let actions = ScalePanelActions(copy: { _ in }, close: {}, zoneCenter: { _ in })

    static func rig(calibrated: Bool = true, available: Bool = true,
                    history: [ScaleText.LogEntry] = []) -> SessionRig {
        SessionRig(available: available, surface: targetSurface, date: fixtureDate) { settings in
            if calibrated { settings.set(ScaleSettings.calibration, fixtureCalibration()) }
            if !history.isEmpty { settings.set(ScaleSettings.history, history) }
        }
    }

    /// A finger on the corner and a 23.4 g object in the middle, stable for a few seconds.
    static func stableTwoContacts() -> SessionRig {
        let rig = rig()
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 23.4, stepAt: 3, duration: 7, noise: 0.12))
        return rig
    }

    static func noContact() -> SessionRig {
        let rig = rig()
        rig.session.open()
        return rig
    }

    static func overRange() -> SessionRig {
        let rig = rig()
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 320, stepAt: 3, duration: 5, noise: 0.2))
        return rig
    }

    /// The pressure-event engine: no force stream, a relative level from clicks in the zone.
    static func relative() -> SessionRig {
        let rig = rig(calibrated: false, available: false)
        rig.session.open()
        for i in 0..<40 {
            rig.clock.advance(by: 0.02)
            rig.session.ingestPressure(stage: 1, pressure: 0.24 + Double(i % 3) * 0.002)
        }
        return rig
    }

    static func paused() -> SessionRig {
        let rig = rig()
        rig.session.open()
        rig.clock.advance(by: ScaleSession.idleTimeout + 1)
        return rig
    }

    static func pointerOutside() -> SessionRig {
        let rig = stableTwoContacts()
        rig.session.setPointerOutside(true)
        return rig
    }

    /// Settling with the finger alone.
    static func settling() -> SessionRig {
        let rig = rig()
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 0, duration: 0.3, noise: 0.2))
        return rig
    }

    static func tared() -> SessionRig {
        let rig = rig()
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 0, duration: 3, noise: 0.12))
        return rig
    }

    static func weighing() -> SessionRig {
        let rig = rig()
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 23.4, stepAt: 3, duration: 3.3, noise: 0.12))
        return rig
    }

    /// Calibration wizard on the place-mass step with a nickel settling on the pad.
    static func calibrationPlaceMass() -> (SessionRig, CalibrationModel) {
        let rig = rig(calibrated: false)
        rig.session.open()
        let model = CalibrationModel(session: rig.session)
        rig.feedTouches(syntheticTrace(finger: 35, step: 0, duration: 3, noise: 0.12))
        model.continueFromTare()
        let nickel = syntheticTrace(finger: 35, step: 4, stepAt: 0.2, duration: 2.4, noise: 0.08).map {
            ScaleSample(time: 3.01 + $0.time, raw: $0.raw, contacts: 1)
        }
        // Stable after about 1.4 s; the dwell then runs for 0.9 s of the 1.5 s it needs.
        rig.feedTouches(Array(nickel.prefix(150)))
        model.phaseChanged(rig.session.reading.phase)
        model.readingChanged(rig.session.reading)
        rig.feedTouches(Array(nickel.dropFirst(150)))
        model.readingChanged(rig.session.reading)
        return (rig, model)
    }

    /// Calibration wizard on the review step: a nickel twice, then two nickels.
    static func calibrationReview() -> (SessionRig, CalibrationModel) {
        let rig = rig(calibrated: false)
        rig.session.open()
        let model = CalibrationModel(session: rig.session)
        rig.feedTouches(syntheticTrace(finger: 35, step: 0, duration: 3, noise: 0.1))
        model.continueFromTare()
        var start = 3.01
        func place(_ raw: Double) {
            rig.feedTouches(syntheticTrace(finger: 35, step: raw, stepAt: 0.2, duration: 2.5, noise: 0.08).map {
                ScaleSample(time: start + $0.time, raw: $0.raw, contacts: 1)
            })
            start += 2.51
            model.capture()
        }
        func remove() {
            rig.feedTouches(syntheticTrace(finger: 35, step: 0, duration: 1.5, noise: 0.08).map {
                ScaleSample(time: start + $0.time, raw: $0.raw, contacts: 1)
            })
            start += 1.51
            model.phaseChanged(rig.session.reading.phase)
        }
        place(4.1)
        remove()
        place(4.0)
        model.addAnother()
        model.selected = ReferenceMass(name: "Custom", grams: nil)
        model.customText = "10"
        remove()
        place(8.3)
        return (rig, model)
    }

    static let historyEntries: [ScaleText.LogEntry] = {
        let base = Date(timeIntervalSince1970: 1_796_100_000)
        return [
            ScaleText.LogEntry(name: "Nickel", grams: 5.1, date: base, plusMinus: 2.0, calibrated: true),
            ScaleText.LogEntry(name: "Two nickels", grams: 10.2, date: base.addingTimeInterval(60), plusMinus: 2.0, calibrated: true),
            ScaleText.LogEntry(name: "Tea, loose", grams: 23.4, date: base.addingTimeInterval(180), plusMinus: 2.0, calibrated: true),
            ScaleText.LogEntry(name: "Ring", grams: 3.8, date: base.addingTimeInterval(400), plusMinus: 2.0, calibrated: true),
            ScaleText.LogEntry(name: "Letter", grams: 18.6, date: base.addingTimeInterval(700), plusMinus: nil, calibrated: false),
        ]
    }()

    static func history() -> SessionRig {
        let rig = stableTwoContactsWithHistory()
        return rig
    }

    private static func stableTwoContactsWithHistory() -> SessionRig {
        let rig = rig(history: historyEntries)
        rig.session.open()
        rig.feedTouches(syntheticTrace(finger: 35, step: 23.4, stepAt: 3, duration: 7, noise: 0.12))
        return rig
    }

    static func panel(_ rig: SessionRig, mode: ScalePanelMode? = nil, calibration: CalibrationModel? = nil,
                      check: CheckModel? = nil) -> some View {
        ScalePanelView(session: rig.session, actions: actions, initialMode: mode, calibration: calibration, check: check)
    }
}
