import QalmCore
import SwiftUI

/// The in-window calibration sheet: pick a reference, weigh it twice, see the result. Cancel (or
/// Esc) leaves at any step without changing the saved calibration.
struct CalibrationSheet: View {
    @Bindable var session: ScaleSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Calibrate").font(.headline)
            if let flow = session.calibration {
                switch flow.step {
                case .pick: pick(flow)
                case .weigh(let steps): weigh(steps)
                case .result(let outcome): result(outcome)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }

    // MARK: Step 1

    private func pick(_ flow: CalibrationFlow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick something whose weight you know. Heavier gives a better result.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Reference", selection: binding(\.reference)) {
                ForEach(ScaleReference.all) { reference in
                    Text(reference.grams.map { "\(reference.name) (\(Self.grams($0)))" } ?? reference.name)
                        .tag(reference)
                }
            }
            .labelsHidden()
            if flow.reference == .custom {
                TextField("Grams, at least \(Int(ScaleReference.minimumCustom))", text: binding(\.customText))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .onSubmit { session.calibration?.start() }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { session.cancelCalibration() }
                Spacer()
                Button("Next") { session.calibration?.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!flow.canStart)
            }
        }
    }

    // MARK: Step 2

    private func weigh(_ steps: [Double]) -> some View {
        let reading = session.reading
        return VStack(alignment: .leading, spacing: 10) {
            Text("Placement \(steps.count + 1) of 2").font(.subheadline.weight(.semibold))
            Text(steps.isEmpty
                 ? "Rest a finger on the empty trackpad and wait for Ready. Then set the reference down near the middle, next to your finger, until it says Stable."
                 : "Got it. Lift the reference off, then set it down again near the middle, next to your finger.")
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                let number = reading.grams.map { session.unit.format($0) }
                Text(number ?? "—")
                    .font(.title.monospacedDigit())
                    .opacity(reading.isDimmed ? 0.6 : 1)
                    .accessibilityLabel("Reference reading")
                    .accessibilityValue(number ?? "none")
                Text(ScaleCopy.status(reading.state))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { session.cancelCalibration() }
                Spacer()
            }
        }
    }

    // MARK: Result

    private func result(_ outcome: ScaleCalibrationMath.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch outcome {
            case .accepted(let gain):
                Label("Saved for this Mac.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(String(format: "Readings are now multiplied by %.2f.", gain))
                    .foregroundStyle(.secondary)
            default:
                Label(Self.reason(outcome), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                if case .accepted = outcome {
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

    static func reason(_ outcome: ScaleCalibrationMath.Outcome) -> String {
        switch outcome {
        case .accepted: "Saved for this Mac."
        case .tooSmall: "The reading barely moved. Use a heavier reference and set it near the middle."
        case .inconsistent: "The two readings didn't match. Rest your wrist, touch lightly and try again."
        case .outOfRange: "That's too far from the expected weight. Check the reference and try again."
        }
    }

    static func grams(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value)) g" : String(format: "%.2f g", value)
    }

    private func binding<V>(_ path: WritableKeyPath<CalibrationFlow, V>) -> Binding<V> {
        Binding(get: { session.calibration?[keyPath: path] ?? CalibrationFlow()[keyPath: path] },
                set: { session.calibration?[keyPath: path] = $0 })
    }
}
