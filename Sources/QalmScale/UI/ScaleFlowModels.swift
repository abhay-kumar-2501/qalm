import Foundation
import Observation
import QalmCore

/// Parses a mass typed by the user ("5", "5.67", "5,67") into grams.
enum MassInput {
    static func grams(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned), value.isFinite, value > 0, value <= 1000 else { return nil }
        return value
    }
}

/// The calibration wizard (9.5, design spec 1.4): tare with the finger, place a known mass, place
/// it again, add points if wanted, finish. The state machine is `CalibrationFlow`; this adds the
/// choice of mass, the "was it removed in between" rule and the auto-capture dwell.
@MainActor @Observable final class CalibrationModel {
    /// `canCapture` must hold this long, in reading time, before the wizard captures by itself.
    static let autoCaptureDwell: TimeInterval = 1.5
    static let stepTitles = ["Zero", "Place", "Repeat", "Review", "Done"]

    private(set) var flow: CalibrationFlow
    var selected: ReferenceMass = ReferenceMass.all[1]       // US nickel, the 9.7 reference
    var customText = ""
    /// The mass must leave the pad between two captures.
    private(set) var removalSeen = true
    /// 0…1 of the auto-capture dwell, for the ring around the Capture button.
    private(set) var captureProgress: Double = 0
    @ObservationIgnored private var captureSince: TimeInterval?
    @ObservationIgnored let session: ScaleSession

    init(session: ScaleSession) {
        self.session = session
        self.flow = CalibrationFlow(engine: session.mode.engine, osBuild: session.osBuild)
    }

    var knownGrams: Double? { selected.grams ?? MassInput.grams(customText) }

    var canContinueFromTare: Bool { session.reading.phase == .tared || session.reading.phase == .weighing }

    var canCapture: Bool {
        guard removalSeen, knownGrams != nil else { return false }
        return session.stableRawNet != nil
    }

    /// True on the steps that capture a mass.
    var isCaptureStep: Bool {
        switch flow.step {
        case .placeMass, .repeatMass: true
        default: false
        }
    }

    /// The mass the current step asks for (the repeat step asks for the first one again).
    var currentMass: ReferenceMass? {
        if case .repeatMass(let known) = flow.step {
            return ReferenceMass.all.first { $0.grams == known } ?? ReferenceMass(name: "Custom", grams: known)
        }
        return isCaptureStep ? selected : nil
    }

    /// The five-dot index: Zero, Place, Repeat, Review, Done.
    var stepIndex: Int {
        switch flow.step {
        case .tare: 0
        case .placeMass: flow.points.isEmpty ? 1 : 3
        case .repeatMass: 2
        case .review: 3
        case .finished, .rejected: 4
        }
    }

    var stepTitle: String {
        switch flow.step {
        case .tare: "Zero with your finger"
        case .placeMass: flow.points.isEmpty ? "Place a known mass" : "Add another mass"
        case .repeatMass: "Place it again"
        case .review: "Review the fit"
        case .finished: "Calibrated"
        case .rejected: "Calibration rejected"
        }
    }

    /// Fed from the panel as the phase changes.
    func phaseChanged(_ phase: ScalePhase) {
        if phase == .tared { removalSeen = true }
    }

    /// Fed from the panel with every published reading: captures once `canCapture` has held for
    /// `autoCaptureDwell` seconds of reading time. Uses the readings' own timestamps; no timer.
    func readingChanged(_ reading: ScaleReading) {
        guard isCaptureStep, canCapture else {
            captureSince = nil
            if captureProgress != 0 { captureProgress = 0 }
            return
        }
        let since = captureSince ?? reading.time
        captureSince = since
        let held = max(0, reading.time - since)
        captureProgress = min(1, held / Self.autoCaptureDwell)
        if held >= Self.autoCaptureDwell { capture() }
    }

    func continueFromTare() {
        guard canContinueFromTare else { return }
        flow.tareConfirmed()
    }

    func capture() {
        guard canCapture, let raw = session.stableRawNet, let known = knownGrams else { return }
        flow.capture(known: known, raw: raw)
        removalSeen = false
        captureSince = nil
        captureProgress = 0
    }

    func addAnother() { flow.addAnother() }

    func finish() {
        flow.finish()
        if case .finished(let calibration) = flow.step { session.applyCalibration(calibration) }
    }

    func restart() {
        flow.restart()
        removalSeen = true
        captureSince = nil
        captureProgress = 0
    }

    /// What the right column says on each step.
    var prompt: String {
        switch flow.step {
        case .tare: return "Rest one fingertip on a corner. Wait for Ready, or press Tare (Space)."
        case .placeMass:
            return flow.points.isEmpty
                ? "Choose the mass, place it in the middle and keep your finger still."
                : "Add another mass (up to \(ScaleFit.maxPoints) points), or finish."
        case .repeatMass(let known):
            return String(format: "Lift it off, then place the same %.3g g again.", known)
        case .review: return "\(flow.points.count) points. Add another mass, or finish."
        case .finished: return "Saved for this trackpad and macOS build."
        case .rejected(let reason): return reason
        }
    }
}

/// "Check with a known mass": weigh it and see how far off the scale is (9.7 item 3).
@MainActor @Observable final class CheckModel {
    var selected: ReferenceMass = ReferenceMass.all[1]
    var customText = ""
    private(set) var result: ScaleCheck.Result?
    @ObservationIgnored let session: ScaleSession

    init(session: ScaleSession) { self.session = session }

    var knownGrams: Double? { selected.grams ?? MassInput.grams(customText) }

    /// A number is meaningful only on a stable, non-relative reading.
    var canMeasure: Bool {
        knownGrams != nil && session.reading.phase == .stable && !session.isRelative
    }

    func measure() {
        guard canMeasure, let known = knownGrams, let measured = session.heroGrams else { return }
        result = ScaleCheck.evaluate(expected: known, measured: measured)
    }

    func clear() { result = nil }
}
