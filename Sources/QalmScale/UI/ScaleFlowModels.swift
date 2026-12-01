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

/// The in-app calibration sheet (9.5): tare with the finger, place a known mass, place it again,
/// add points if wanted, finish. The state machine is `CalibrationFlow`; this adds the choice of
/// mass and the "was it removed in between" rule.
@MainActor @Observable final class CalibrationModel {
    private(set) var flow: CalibrationFlow
    var selected: ReferenceMass = ReferenceMass.all[1]       // US nickel, the 9.7 reference
    var customText = ""
    /// The mass must leave the pad between two captures.
    private(set) var removalSeen = true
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

    /// Fed from the panel as the phase changes.
    func phaseChanged(_ phase: ScalePhase) {
        if phase == .tared { removalSeen = true }
    }

    func continueFromTare() {
        guard canContinueFromTare else { return }
        flow.tareConfirmed()
    }

    func capture() {
        guard canCapture, let raw = session.stableRawNet, let known = knownGrams else { return }
        flow.capture(known: known, raw: raw)
        removalSeen = false
    }

    func addAnother() { flow.addAnother() }

    func finish() {
        flow.finish()
        if case .finished(let calibration) = flow.step { session.applyCalibration(calibration) }
    }

    func restart() {
        flow.restart()
        removalSeen = true
    }

    /// The mass the repeat step asks for.
    var prompt: String {
        switch flow.step {
        case .tare: return "Rest one fingertip lightly on a corner of the trackpad. Wait for TARED."
        case .placeMass:
            return flow.points.isEmpty
                ? "Choose the mass, place it in the middle, keep your finger still, and capture when STABLE."
                : "Add another mass (up to \(ScaleFit.maxPoints) points), or finish."
        case .repeatMass(let known):
            return String(format: "Remove it, then place the same %.3g g again. This proves the pad repeats.", known)
        case .review: return "\(flow.points.count) points. Add another mass, or finish."
        case .finished: return "Calibrated."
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
