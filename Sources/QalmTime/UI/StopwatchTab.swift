import SwiftUI

/// Stopwatch: the analog face, a system-driven digital readout and the two round buttons on
/// the left; the laps on the right (design spec 2.5).
struct StopwatchTab: View {
    let model: TimePanelModel

    var body: some View {
        let stopwatch = model.book.stopwatch
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                StopwatchFace(model: model)
                readout(stopwatch)
                buttons(stopwatch)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .frame(width: TimePanelView.instrumentWidth)
            Divider()
            LapList(model: model)
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onKeyPress(.space) {
            model.toggleStopwatch()
            return .handled
        }
    }

    @ViewBuilder private func readout(_ stopwatch: Stopwatch?) -> some View {
        Group {
            if let stopwatch, !stopwatch.isPaused {
                // The system drives this text; no app timer.
                Text(.currentDate, format: .stopwatch(startingAt: stopwatch.started, showsHours: false,
                                                      maxPrecision: model.stopwatchPrecision))
            } else {
                Text(TimeText.hundredths(stopwatch?.elapsed(at: model.now()) ?? 0))
            }
        }
        .font(.system(size: 44, weight: .light))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityLabel("Elapsed")
    }

    private func buttons(_ stopwatch: Stopwatch?) -> some View {
        let running = stopwatch?.isPaused == false
        return HStack(spacing: 48) {
            RoundButton(title: running ? "Lap" : "Reset", prominent: false) { model.lapOrReset() }
                .disabled(stopwatch == nil)
                .keyboardShortcut(running ? KeyboardShortcut("l", modifiers: []) : KeyboardShortcut(.delete, modifiers: .command))
            RoundButton(title: running ? "Stop" : "Start", prominent: true) { model.toggleStopwatch() }
        }
    }
}

/// A 56 pt round button: glass styles on macOS 26, bordered before.
private struct RoundButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Text(title)
                .font(.callout.weight(.medium))
                .frame(width: 48, height: 48)
        }
        .buttonBorderShape(.circle)
        .controlSize(.extraLarge)
        if #available(macOS 26.0, *) {
            if prominent {
                button.buttonStyle(.glassProminent)
            } else {
                button.buttonStyle(.glass)
            }
        } else if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}
