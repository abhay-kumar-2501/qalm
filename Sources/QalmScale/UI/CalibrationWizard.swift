import QalmCore
import SwiftUI

/// The wizard's step header, in place of the hero row: five dots (Zero, Place, Repeat, Review,
/// Done) with the current one in accent, and the step title.
struct CalibrationStepHeader: View {
    @Bindable var model: CalibrationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "ruler").foregroundStyle(.secondary)
                Text("Calibrate").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(model.stepTitle).font(.title3.weight(.semibold))
            HStack(spacing: 14) {
                ForEach(Array(CalibrationModel.stepTitles.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(dotStyle(index))
                            .frame(width: 8, height: 8)
                        Text(title)
                            .font(.caption)
                            .foregroundStyle(index == model.stepIndex ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Calibration, step \(model.stepIndex + 1) of 5")
        .accessibilityValue(model.stepTitle)
    }

    private func dotStyle(_ index: Int) -> AnyShapeStyle {
        if index == model.stepIndex {
            if case .rejected = model.flow.step { return AnyShapeStyle(Color.orange) }
            return AnyShapeStyle(Color.accentColor)
        }
        return index < model.stepIndex ? AnyShapeStyle(Color.accentColor.opacity(0.4)) : AnyShapeStyle(.quaternary)
    }
}

/// The wizard's right column (212 × 195).
struct CalibrationWizardColumn: View {
    @Bindable var model: CalibrationModel
    var stableCount: Int
    var close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScaleModeCard {
            ScaleModeHeader(title: "Calibrate", close: close)
            switch model.flow.step {
            case .tare: tare
            case .placeMass: capture(repeat: false)
            case .repeatMass: capture(repeat: true)
            case .review: review
            case .finished(let calibration): finished(calibration)
            case .rejected(let reason): rejected(reason)
            }
        }
    }

    private var prompt: some View {
        Text(model.prompt)
            .font(.callout)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Steps

    private var tare: some View {
        VStack(alignment: .leading, spacing: 6) {
            prompt
            HStack {
                Spacer()
                StabilityDial(noise: model.session.reading.noise, limit: model.session.reading.noiseLimit,
                              settleProgress: model.session.reading.settleProgress,
                              isStable: model.session.reading.phase == .tared, stableCount: 0, diameter: 64)
                Spacer()
            }
            Spacer(minLength: 0)
            Button("Continue") { model.continueFromTare() }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canContinueFromTare)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func capture(repeat isRepeat: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            prompt
            if isRepeat {
                Label(model.removalSeen ? "Removal seen" : "Lift it off first",
                      systemImage: model.removalSeen ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.caption)
                    .foregroundStyle(model.removalSeen ? AnyShapeStyle(Color.green) : AnyShapeStyle(.secondary))
            } else {
                ScaleMassPicker(selected: $model.selected, custom: $model.customText)
            }
            LabeledContent("Net") {
                Text(netText).font(.body.monospacedDigit())
            }
            .font(.caption)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text(captureHint).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                CaptureButton(progress: model.captureProgress, enabled: model.canCapture, reduceMotion: reduceMotion) {
                    model.capture()
                }
            }
        }
    }

    private var netText: String {
        guard let tare = model.session.reading.tare else { return "--" }
        return String(format: "%.1f raw", model.session.reading.filtered - tare)
    }

    private var captureHint: String {
        if model.knownGrams == nil { return "Type the mass in grams." }
        if !model.removalSeen { return "Remove the mass first." }
        if model.canCapture { return "Hold still: capturing." }
        return "Waiting for Stable."
    }

    private var review: some View {
        let gain = ScaleFit.gain(model.flow.points)
        let residuals = gain.map { ScaleFit.residuals(model.flow.points, gain: $0) } ?? []
        return VStack(alignment: .leading, spacing: 4) {
            FitPlot(points: model.flow.points, gain: gain)
                .frame(width: 192, height: 46)
            ScrollView {
                Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 1) {
                    GridRow {
                        Text("Known"); Text("Read"); Text("Residual")
                    }
                    .foregroundStyle(.secondary)
                    ForEach(Array(model.flow.points.enumerated()), id: \.offset) { index, point in
                        GridRow {
                            Text(String(format: "%.2f g", point.known))
                            Text(String(format: "%.1f", point.raw))
                            Text(index < residuals.count
                                 ? String(format: "%+.2f g", (residuals[index] * 100).rounded() / 100 + 0.0) : "--")
                        }
                    }
                }
                .font(.caption2.monospacedDigit())
            }
            .frame(maxHeight: 64)
            if let gain {
                Text(summary(gain: gain, residuals: residuals))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Add a mass") { model.addAnother() }
                    .disabled(!model.flow.canAddPoint)
                Spacer(minLength: 0)
                Button("Finish") { model.finish() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
    }

    private func summary(gain: Double, residuals: [Double]) -> String {
        let worst = residuals.map(abs).max() ?? 0
        let knowns = model.flow.points.map(\.known)
        let range = (knowns.min() ?? 0, knowns.max() ?? 0)
        return String(format: "Gain %.3f · ± %.1f g over %.3g to %.3g g", gain, worst, range.0, range.1)
    }

    private func finished(_ calibration: ScaleCalibration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title)
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : 1)
                VStack(alignment: .leading) {
                    Text(String(format: "Gain %.3f", calibration.gain)).font(.body.monospacedDigit())
                    Text(String(format: "± %.1f g worst residual", calibration.worstResidual))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if let range = calibration.range {
                Text(String(format: "Range %.3g to %.3g g", range.lowerBound, range.upperBound))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            prompt
            Text("Check it against a mass you did not calibrate with.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Done", action: close)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func rejected(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(reason).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.callout)
            .foregroundStyle(.orange)
            Text("Tare with the finger alone, check the mass you chose, and keep the finger still.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Start again") { model.restart() }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Capture, with the auto-capture dwell drawn as a ring filling around it.
private struct CaptureButton: View {
    var progress: Double
    var enabled: Bool
    var reduceMotion: Bool
    var action: () -> Void

    var body: some View {
        Button("Capture", action: action)
            .buttonStyle(.borderedProminent)
            .disabled(!enabled)
            .padding(3)
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .animation(reduceMotion ? nil : .linear(duration: 0.1), value: progress)
            }
            .accessibilityValue(progress > 0 ? String(format: "Capturing, %.0f percent", progress * 100) : "")
    }
}

/// The fit: x = raw, y = known; one dot per point, the line through the origin and residual
/// whiskers from each point to the line.
struct FitPlot: View {
    var points: [CalibrationPoint]
    var gain: Double?

    var body: some View {
        Canvas { context, size in
            let extent = FitPlotMath.extent(points, gain: gain)
            let inset: CGFloat = 4
            func map(raw: Double, known: Double) -> CGPoint {
                CGPoint(x: inset + CGFloat(raw / extent.raw) * (size.width - 2 * inset),
                        y: size.height - inset - CGFloat(known / extent.known) * (size.height - 2 * inset))
            }
            var axes = Path()
            axes.move(to: CGPoint(x: inset, y: inset))
            axes.addLine(to: CGPoint(x: inset, y: size.height - inset))
            axes.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset))
            context.stroke(axes, with: .color(Color(nsColor: .separatorColor)), lineWidth: 1)
            if let gain {
                var line = Path()
                line.move(to: map(raw: 0, known: 0))
                line.addLine(to: map(raw: extent.raw, known: gain * extent.raw))
                context.stroke(line, with: .color(.accentColor), lineWidth: 1.5)
            }
            for point in points {
                let p = map(raw: point.raw, known: point.known)
                if let gain {
                    var whisker = Path()
                    whisker.move(to: p)
                    whisker.addLine(to: map(raw: point.raw, known: gain * point.raw))
                    context.stroke(whisker, with: .color(.indigo), lineWidth: 1)
                }
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(.accentColor))
            }
            context.draw(Text("raw").font(.caption2).foregroundStyle(.tertiary),
                         at: CGPoint(x: size.width - inset, y: size.height - inset - 6), anchor: .trailing)
            context.draw(Text("g").font(.caption2).foregroundStyle(.tertiary),
                         at: CGPoint(x: inset + 4, y: inset + 4), anchor: .leading)
        }
        .accessibilityElement()
        .accessibilityLabel("Calibration fit")
        .accessibilityValue(gain.map { String(format: "Gain %.3f over %d points", $0, points.count) } ?? "No fit yet")
    }
}
