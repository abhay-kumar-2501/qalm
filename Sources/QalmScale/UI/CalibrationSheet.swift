import QalmCore
import SwiftUI

/// The in-window calibration screens (spec 9.5): 1 pick the coin, 2 four captures on one resting
/// finger, 3 the result. Every screen has a close button; Esc backs out (and ⌘W closes the panel,
/// both handled by the panel). Backing out never changes the saved calibration.
struct CalibrationSheet: View {
    @Bindable var session: ScaleSession
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let flow = session.calibration {
                switch flow.step {
                case .setup: setup(flow)
                case .running(let stage): running(flow, stage)
                case .result(let outcome): result(flow, outcome)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }

    private var title: String {
        switch session.calibration?.step {
        case .running: "Keep one finger on the pad the whole time"
        case .result: "Calibration"
        default: "Calibrate the scale"
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Close")
            .help("Close (⌘W). Esc goes back.")
        }
    }

    // MARK: Screen 1

    private func setup(_ flow: CalibrationFlow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("You need \(flow.perStep * 2) identical \(flow.coin.plural) and a paper cup or a folded sticky note.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Coin", selection: binding(\.coin)) {
                ForEach(CalibrationCoin.all) { coin in Text(coin.label).tag(coin) }
            }
            .labelsHidden()
            if flow.coin == .custom {
                HStack {
                    Text("Each weighs")
                    TextField("grams", text: binding(\.customText))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .onSubmit { session.calibration?.start() }
                    Text("g")
                }
            }
            Stepper(value: binding(\.perStep), in: CalibrationFlow.perStepRange) {
                Text("\(flow.coin.plural.capitalized) per step: \(flow.perStep)")
            }
            Text(Self.preview(flow))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { session.cancelCalibration() }
                Spacer()
                Button("Start") { session.calibration?.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!flow.canStart)
            }
        }
    }

    /// "Step 1: 10 coins = 50 g · Step 2: 20 coins = 100 g"
    nonisolated static func preview(_ flow: CalibrationFlow) -> String {
        guard let first = flow.firstMass, let second = flow.secondMass else { return "Enter what one weighs." }
        if flow.tooHeavy { return "Step 2 would weigh \(grams(second)). Use fewer, up to \(Int(CalibrationFlow.maximumTotalGrams)) g." }
        let noun = flow.coin.plural
        return "Step 1: \(flow.perStep) \(noun) = \(grams(first)) · Step 2: \(flow.perStep * 2) \(noun) = \(grams(second))"
    }

    // MARK: Screen 2

    private func running(_ flow: CalibrationFlow, _ stage: CalibrationFlow.Stage) -> some View {
        let reading = session.reading
        let noun = flow.coin.plural
        let n = flow.perStep
        let rows: [(text: String, done: String)] = [
            ("Put the cup down first, then rest one fingertip beside it.", "Zero set ✓"),
            ("Pour all \(n) \(noun) in at once. Don't touch the cup.", "\(n) \(noun) ✓"),
            ("Pour \(n) more in at once.", "\(n * 2) \(noun) ✓"),
            ("Take all the \(noun) out of the cup. Leave the cup where it is. Keep your finger down.", "Back to zero ✓"),
        ]
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                checklistRow(index: index, stage: stage, text: row.text, done: row.done, reading: reading)
            }
            Spacer(minLength: 0)
            if let note = flow.restartNote {
                Text(note).font(.callout).foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                Text(Self.liveText(reading, model: session.model, unit: session.unit))
                    .font(.body.monospacedDigit())
                    .accessibilityLabel("Live reading")
                Spacer()
                if HoldStillRing.shows(reading.state) { HoldStillRing(progress: reading.progress) }
            }
            Text(ScaleCopy.status(reading.state, unit: session.unit))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { session.cancelCalibration() }
                Spacer()
            }
        }
    }

    private func checklistRow(index: Int, stage: CalibrationFlow.Stage, text: String, done: String,
                              reading: ScaleReading) -> some View {
        let isDone = index < stage.rawValue
        let isCurrent = index == stage.rawValue
        let holding = isCurrent && index > 0 && index < 3 && HoldStillRing.shows(reading.state)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isDone ? "checkmark.circle.fill" : (isCurrent ? "circle.inset.filled" : "circle"))
                .foregroundStyle(isDone ? Color.green : (isCurrent ? Color.accentColor : Color.secondary))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(isDone ? done : text)
                    .font(.callout.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isDone || isCurrent ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if holding { Text("Hold still…").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "raw 51 · ≈ 50 g" in the user's unit, or "raw —" without a zero.
    nonisolated static func liveText(_ reading: ScaleReading, model: ScaleModel, unit: ScaleUnit = .grams) -> String {
        guard let raw = reading.raw else { return "raw —" }
        return "raw \(raw) · ≈ \(unit.format(model.grams(forRaw: Double(raw))))"
    }

    // MARK: Screen 3

    private func result(_ flow: CalibrationFlow, _ outcome: ScaleCalibrationMath.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch outcome {
            case .accepted(let points):
                Label("Calibrated ✓", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                ForEach(Array(Self.summary(flow, points, unit: session.unit).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            case .failed(let failure):
                Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                if case .accepted = outcome {
                    Button("Recalibrate") { session.calibration?.backToSetup() }
                    Spacer()
                    Button("Done") { session.cancelCalibration() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { session.cancelCalibration() }
                    Spacer()
                    Button("Try again") { session.calibration?.start() }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    /// What the calibration measured: the coin counts as information, then checks that were really
    /// made (back to zero, the sensitivity, the range).
    nonisolated static func summary(_ flow: CalibrationFlow, _ points: [CalibrationPoint], unit: ScaleUnit = .grams) -> [String] {
        let noun = flow.coin.plural
        var lines: [String] = []
        let steps = points.enumerated().map { "\(flow.perStep * ($0.offset + 1)) \(noun) = \(unit.format($0.element.grams))" }
        lines.append(steps.joined(separator: " · "))
        if let back = flow.backRaw { lines.append("Back to zero ✓ (raw \(Int(back.rounded())))") }
        if let top = points.last { lines.append(String(format: "Sensitivity: %.2f g per unit", top.grams / top.raw)) }
        lines.append("Weighs up to \(unit.format(ScaleModel(points: points).shownLimit))")
        return lines
    }

    nonisolated static func grams(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value)) g" : String(format: "%.1f g", value)
    }

    private func binding<V>(_ path: WritableKeyPath<CalibrationFlow, V>) -> Binding<V> {
        Binding(get: { session.calibration?[keyPath: path] ?? CalibrationFlow()[keyPath: path] },
                set: { session.calibration?[keyPath: path] = $0 })
    }
}
