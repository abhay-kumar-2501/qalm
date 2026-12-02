import QalmCore
import SwiftUI

/// Keep awake: the switch, the duration segments, "Display too" and the countdown.
struct KeepAwakeModule: View {
    let model: ControlPanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ModuleTitle("Keep awake")
                Toggle("Keep awake", isOn: Binding(get: { model.keepAwake.isOn }, set: { model.setKeepAwake($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .controlFocus(model.focus == .keepAwake, cornerRadius: 10)
            }
            Picker("Duration", selection: Binding(get: { model.durationIndex }, set: { model.pickDuration($0) })) {
                ForEach(Array(KeepAwakeDurations.options.enumerated()), id: \.offset) { index, title in
                    Text(title).tag(index)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlFocus(model.focus == .duration)
            HStack(spacing: 8) {
                Toggle("Display too", isOn: Binding(get: { model.displayToo }, set: { model.setDisplayToo($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .controlFocus(model.focus == .displayToo, cornerRadius: 10)
                Spacer(minLength: 8)
                remaining
            }
        }
        .nativeCard()
    }

    @ViewBuilder private var remaining: some View {
        if case .on(_, let until) = model.keepAwake {
            if let until, until > Date() {
                HStack(spacing: 0) {
                    Text("Until \(until.formatted(date: .omitted, time: .shortened)) · ")
                    Text(timerInterval: Date()...until, countsDown: true)
                }
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            } else {
                Text("Until turned off")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
