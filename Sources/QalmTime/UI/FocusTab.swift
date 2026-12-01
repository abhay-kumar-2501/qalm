import QalmCore
import SwiftUI

/// Focus (Pomodoro): the cycle and phase rings with Skip, Stop and the lengths on the left,
/// focus stats on the right (design spec 2.6).
struct FocusTab: View {
    let model: TimePanelModel
    @State private var showsLengths = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                FocusRing(model: model, side: 280)
                controls
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .frame(width: TimePanelView.instrumentWidth)
            Divider()
            ScrollView {
                FocusStats(model: model)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                model.skipPhase()
            } label: {
                Label("Skip", systemImage: "forward.end")
            }
            .disabled(model.book.pomodoro == nil)
            Button {
                model.stopFocus()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .disabled(model.book.pomodoro == nil)
            Button("Lengths…") { showsLengths = true }
                .popover(isPresented: $showsLengths, arrowEdge: .bottom) {
                    LengthsPopover(model: model)
                }
        }
        .buttonStyle(.bordered)
    }
}

/// Four steppers bound to the existing Pomodoro keys, with `PomodoroConfig.clamped`'s ranges.
private struct LengthsPopover: View {
    let model: TimePanelModel

    var body: some View {
        Form {
            row("Focus", key: .pomodoroFocusMinutes, range: 1...240, unit: "min")
            row("Short break", key: .pomodoroShortBreakMinutes, range: 1...120, unit: "min")
            row("Long break", key: .pomodoroLongBreakMinutes, range: 1...240, unit: "min")
            row("Long break after", key: .pomodoroLongBreakEvery, range: 2...12, unit: "sessions")
            Text("Changes apply from the next phase.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 300)
    }

    private func row(_ title: String, key: SettingKey<Int>, range: ClosedRange<Int>, unit: String) -> some View {
        let binding = Binding<Int>(get: { model.pomodoroValue(key) }, set: { model.setPomodoroValue(key, $0) })
        return Stepper(value: binding, in: range) {
            LabeledContent(title) {
                Text("\(binding.wrappedValue) \(unit)")
                    .monospacedDigit()
            }
        }
    }
}
