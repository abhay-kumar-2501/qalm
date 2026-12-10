import QalmCore
import SwiftUI

/// Keep awake: the switch, how long ("15 min", "1 h", "Until off", "Until…" a time), "Screen on
/// too" and what is left.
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
            Picker("How long", selection: Binding(get: { model.durationIndex }, set: { model.pickDuration($0) })) {
                ForEach(Array(ControlPanelModel.durationOptions.enumerated()), id: \.offset) { index, title in
                    Text(title).tag(index)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlFocus(model.focus == .duration)
            if model.durationIndex == ControlPanelModel.atTimeIndex {
                DatePicker("Until", selection: Binding(get: { model.untilTime }, set: { model.setUntilTime($0) }),
                           displayedComponents: .hourAndMinute)
                    .datePickerStyle(.field)
                    .controlSize(.small)
                    .controlFocus(model.focus == .untilTime)
            }
            HStack(spacing: 8) {
                Toggle("Screen on too", isOn: Binding(get: { model.displayToo }, set: { model.setDisplayToo($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .controlFocus(model.focus == .displayToo, cornerRadius: 10)
                Spacer(minLength: 8)
                remaining
            }
        }
        .nativeCard()
    }

    /// The range the countdown text counts down. One clock read, and never inverted: a second
    /// `Date()` can land after `until` (the instant the hold ends), and an inverted range traps.
    nonisolated static func countdown(until: Date, now: Date = Date()) -> ClosedRange<Date> {
        now...max(until, now)
    }

    @ViewBuilder private var remaining: some View {
        switch model.keepAwake {
        case .on(_, let until?) where until > Date():
            HStack(spacing: 0) {
                Text("\(model.endText(until)) · ")
                Text(timerInterval: Self.countdown(until: until), countsDown: true)
                Text(" left")
            }
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        case .on:
            Text("On until you turn it off")
                .foregroundStyle(.secondary)
        case .off:
            Text("Off")
                .foregroundStyle(.secondary)
        }
    }
}
