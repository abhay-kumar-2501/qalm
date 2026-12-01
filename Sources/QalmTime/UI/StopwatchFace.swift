import SwiftUI

/// Hand states for the stopwatch face.
enum StopwatchSweep {
    /// Primary hand: sweeping from `started` once a minute while running, fixed when paused, at
    /// 12 when reset. The lap hand (secondary) does the same from the current lap's start and is
    /// hidden with no laps.
    static func state(for stopwatch: Stopwatch?, at now: Date) -> SweepState {
        guard let stopwatch else { return SweepState(hand: .fixed(angle: 0)) }
        if stopwatch.isPaused {
            let elapsed = stopwatch.elapsed(at: now)
            let lap = elapsed - (stopwatch.laps.last ?? 0)
            return SweepState(hand: .fixed(angle: SweepMath.unit(elapsed / 60) * 2 * .pi),
                              secondaryHand: stopwatch.laps.isEmpty ? .hidden : .fixed(angle: SweepMath.unit(lap / 60) * 2 * .pi))
        }
        return SweepState(hand: .sweeping(anchor: stopwatch.started, period: 60),
                          secondaryHand: stopwatch.laps.isEmpty ? .hidden : .sweeping(anchor: stopwatch.currentLapStart, period: 60))
    }

    /// The subdial's minute hand (one turn per 30 minutes).
    static func minuteAngle(for stopwatch: Stopwatch?, at now: Date) -> Double {
        guard let stopwatch else { return 0 }
        return SweepMath.unit(stopwatch.elapsed(at: now) / 1800) * 2 * .pi
    }
}

/// The analog stopwatch: a 60-second scale, a 30-minute subdial above the centre, the
/// primary hand and the indigo lap hand on Core Animation layers.
struct StopwatchFace: View {
    let model: TimePanelModel
    var side: CGFloat = 280

    var body: some View {
        let stopwatch = model.book.stopwatch
        let r = side / 2
        let subdial: CGFloat = 76
        ZStack {
            Circle()
                .fill(.quaternary.opacity(0.6))
                .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            DialFace(numerals: Array(stride(from: 5, through: 60, by: 5)))
                .padding(1)
            SubDial(model: model, stopwatch: stopwatch)
                .frame(width: subdial, height: subdial)
                .offset(y: -0.42 * r)
            SweepLayerView(state: StopwatchSweep.state(for: stopwatch, at: model.now()),
                           style: SweepStyle(trackColor: nil))
        }
        .frame(width: side, height: side)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stopwatch")
        .accessibilityValue(stopwatch.map { (TimeText.spoken($0.elapsed(at: model.now()))) + ($0.isPaused ? ", paused" : ", running") }
                            ?? "Reset")
    }
}

/// The 30-minute subdial. Its hand is a fixed pose, updated on the minute by
/// `TimelineView(.everyMinute)` only while the stopwatch runs.
private struct SubDial: View {
    let model: TimePanelModel
    let stopwatch: Stopwatch?

    var body: some View {
        ZStack {
            Circle().fill(.background.opacity(0.35))
            DialFace(tickCount: 30, majorEvery: 5, numerals: [5, 10, 15, 20, 25, 30], numeralScale: 1.6)
            if let stopwatch, !stopwatch.isPaused {
                TimelineView(.everyMinute) { context in
                    hand(StopwatchSweep.minuteAngle(for: stopwatch, at: context.date))
                }
            } else {
                hand(StopwatchSweep.minuteAngle(for: stopwatch, at: model.now()))
            }
        }
    }

    private func hand(_ angle: Double) -> some View {
        GeometryReader { proxy in
            let r = min(proxy.size.width, proxy.size.height) / 2
            Path { path in
                path.move(to: CGPoint(x: r, y: r + 0.12 * r))
                path.addLine(to: CGPoint(x: r, y: r - 0.78 * r))
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, lineCap: .round))
            .rotationEffect(.radians(angle), anchor: .center)
            Circle().fill(Color.accentColor).frame(width: 4, height: 4).position(x: r, y: r)
        }
    }
}
