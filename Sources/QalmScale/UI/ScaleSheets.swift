import QalmCore
import SwiftUI

// The in-panel sheets: calibration (9.5), check against a known mass, "About this scale" (9.6),
// the logged list, and the sensor check. They are overlays inside the panel rather than window
// sheets, so the panel stays one non-activating window.

private struct SheetTitle: View {
    var text: String
    var close: () -> Void
    var body: some View {
        HStack {
            Text(HUDFormat.label(text)).font(HUDFont.label).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.accent)
            Spacer()
            Button("Close", action: close).buttonStyle(HUDButtonStyle(.secondary))
        }
    }
}

private struct MassPicker: View {
    @Binding var selected: ReferenceMass
    @Binding var custom: String

    var body: some View {
        HStack(spacing: 8) {
            Picker("Mass", selection: $selected) {
                ForEach(ReferenceMass.all) { mass in
                    Text(mass.grams.map { String(format: "%@ · %.3g g", mass.name, $0) } ?? mass.name).tag(mass)
                }
            }
            .labelsHidden()
            .frame(width: 220)
            if selected.grams == nil {
                TextField("grams", text: $custom).textFieldStyle(.hud).frame(width: 80)
            }
        }
    }
}

struct CalibrationSheet: View {
    @Bindable var model: CalibrationModel
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetTitle(text: "Calibrate", close: close)
            Text(model.prompt).font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            switch model.flow.step {
            case .tare:
                Button("Continue") { model.continueFromTare() }
                    .buttonStyle(HUDButtonStyle(.primary)).disabled(!model.canContinueFromTare)
            case .placeMass, .repeatMass:
                if case .repeatMass = model.flow.step {} else { MassPicker(selected: $model.selected, custom: $model.customText) }
                HStack {
                    Button("Capture") { model.capture() }
                        .buttonStyle(HUDButtonStyle(.primary)).disabled(!model.canCapture)
                    Text(captureHint).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
                }
            case .review:
                pointsList
                HStack {
                    Button("Add a mass") { model.addAnother() }
                        .buttonStyle(HUDButtonStyle(.secondary)).disabled(!model.flow.canAddPoint)
                    Button("Finish") { model.finish() }.buttonStyle(HUDButtonStyle(.primary))
                }
            case .finished(let calibration):
                pointsList
                Text(String(format: "Gain %.3f. ± %.1f g over %@.", calibration.gain, calibration.worstResidual,
                            rangeText(calibration)))
                    .font(HUDFont.body).foregroundStyle(HUDColor.normal)
                Text("Check it against a mass you did not calibrate with.").font(HUDFont.micro)
                    .foregroundStyle(HUDColor.textTertiary)
            case .rejected:
                Button("Start again") { model.restart() }.buttonStyle(HUDButtonStyle(.primary))
            }
            Spacer(minLength: 0)
        }
    }

    private var captureHint: String {
        if model.knownGrams == nil { return "Choose or type the mass first." }
        if !model.removalSeen { return "Remove the mass first." }
        return model.canCapture ? "STABLE: ready." : "Waiting for STABLE."
    }

    private func rangeText(_ calibration: ScaleCalibration) -> String {
        calibration.range.map { String(format: "%.1f to %.1f g", $0.lowerBound, $0.upperBound) } ?? "this range"
    }

    private var pointsList: some View {
        let calibration = ScaleFit.gain(model.flow.points)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.flow.points.enumerated()), id: \.offset) { index, point in
                let residual = calibration.map { point.known - $0 * point.raw }
                Text(String(format: "%d  %.3f g  raw %.1f%@", index + 1, point.known, point.raw,
                            residual.map { String(format: "  residual %+.2f g", $0) } ?? ""))
                    .font(HUDFont.micro).monospacedDigit().foregroundStyle(HUDColor.textSecondary)
            }
        }
    }
}

struct CheckSheet: View {
    @Bindable var model: CheckModel
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetTitle(text: "Check with a known mass", close: close)
            Text("Tare with your finger, place the mass in the middle, keep still, then measure when STABLE. The result is only on screen; nothing is saved.")
                .font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            MassPicker(selected: $model.selected, custom: $model.customText)
            HStack {
                Button("Measure") { model.measure() }.buttonStyle(HUDButtonStyle(.primary)).disabled(!model.canMeasure)
                if model.session.isRelative {
                    Text("Relative only: calibrate first.").font(HUDFont.micro).foregroundStyle(HUDColor.caution)
                } else if !model.canMeasure {
                    Text("Waiting for STABLE.").font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
                }
            }
            if let result = model.result {
                Text(result.summary).font(HUDFont.body).monospacedDigit()
                    .foregroundStyle(result.passes ? HUDColor.normal : HUDColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

struct AboutSheet: View {
    var close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SheetTitle(text: "About this scale", close: close)
            Text(ScaleLimits.title).font(HUDFont.value).foregroundStyle(HUDColor.textPrimary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ScaleLimits.points, id: \.self) { point in
                        Text("· " + point).font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

struct LogSheet: View {
    @Bindable var session: ScaleSession
    var copy: (String) -> Void
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SheetTitle(text: "Logged readings", close: close)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(session.log) { entry in
                        HStack {
                            TextField("Name", text: Binding(get: { entry.name },
                                                            set: { session.rename(entry.id, to: $0) }))
                                .textFieldStyle(.hud).frame(width: 190)
                            Text(ScaleText.reading(grams: entry.grams, unit: session.unit))
                                .font(HUDFont.body).monospacedDigit().foregroundStyle(HUDColor.textPrimary)
                            Spacer()
                        }
                    }
                }
            }
            HStack {
                Button("Copy as CSV") { copy(ScaleText.csv(session.log)) }.buttonStyle(HUDButtonStyle(.primary))
                Button("Clear") { session.clearLog(); close() }.buttonStyle(HUDButtonStyle(.secondary))
            }
        }
    }
}

struct SensorSheet: View {
    @Bindable var session: ScaleSession
    var copy: (String) -> Void
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SheetTitle(text: "Sensor check", close: close)
            Text("Touch the pad with a finger, then add and remove a known mass. This shows whether frames arrive, whether they carry grams, and where the force stops rising. Counters only; no frames are kept.")
                .font(HUDFont.micro).foregroundStyle(HUDColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            let _ = session.reading.time        // refresh with every published reading
            Text(session.mode == .contactForce ? session.sensorCheck.report : "The force stream is not running (relative mode).")
                .font(HUDFont.body).monospacedDigit().foregroundStyle(HUDColor.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Copy report") { copy(session.sensorCheck.report) }.buttonStyle(HUDButtonStyle(.primary))
            Spacer(minLength: 0)
        }
    }
}
