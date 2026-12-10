import SwiftUI

/// One phase of a Pomodoro cycle on the outer ring.
struct FocusRingSegment: Equatable, Identifiable {
    var index: Int
    var phase: PomodoroPhase
    var minutes: Int
    /// Radians clockwise from 12.
    var start: Double
    var end: Double
    var id: Int { index }
    var sweep: Double { end - start }
}

/// Geometry of the cycle ring: `longBreakEvery` focus sessions, each followed by its break
/// (the last one long), each segment's angle proportional to its minutes, with equal gaps.
enum FocusRingLayout {
    static let gapDegrees = 3.0

    static func phases(config: PomodoroConfig) -> [(PomodoroPhase, Int)] {
        let config = config.clamped
        var list: [(PomodoroPhase, Int)] = []
        for session in 0..<config.longBreakEvery {
            list.append((.focus, config.focusMinutes))
            let last = session == config.longBreakEvery - 1
            list.append(last ? (.longBreak, config.longBreakMinutes) : (.shortBreak, config.shortBreakMinutes))
        }
        return list
    }

    static func segments(config: PomodoroConfig, gapDegrees: Double = FocusRingLayout.gapDegrees) -> [FocusRingSegment] {
        let phases = phases(config: config)
        let totalMinutes = Double(phases.reduce(0) { $0 + $1.1 })
        guard totalMinutes > 0 else { return [] }
        let gap = gapDegrees * .pi / 180
        let available = 2 * Double.pi - gap * Double(phases.count)
        var cursor = gap / 2
        return phases.enumerated().map { index, item in
            let sweep = available * Double(item.1) / totalMinutes
            defer { cursor += sweep + gap }
            return FocusRingSegment(index: index, phase: item.0, minutes: item.1, start: cursor, end: cursor + sweep)
        }
    }

    /// Focus sessions finished in the current cycle (the drops under the countdown).
    static func completedInCycle(_ state: PomodoroState) -> Int {
        state.phase == .focus ? state.sessionInCycle - 1 : state.sessionInCycle
    }

    /// The segment index of a running phase: focus of session s is `2(s-1)`, its break `2(s-1)+1`.
    static func currentIndex(_ state: PomodoroState) -> Int {
        let session = max(1, state.sessionInCycle) - 1
        return state.phase == .focus ? session * 2 : session * 2 + 1
    }
}

/// The Focus tab's instrument: the cycle ring, the phase ring (Core Animation) and the centre.
struct FocusRing: View {
    let model: TimePanelModel
    let side: CGFloat

    var body: some View {
        let config = model.pomodoroConfig
        let state = model.book.pomodoro
        let segments = FocusRingLayout.segments(config: config)
        let current = state.map(FocusRingLayout.currentIndex)
        ZStack {
            Circle()
                .fill(.quaternary.opacity(0.6))
                .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            CycleRing(segments: segments, current: current, running: state != nil)
                .frame(width: side, height: side)
            if let state {
                SweepLayerView(state: SweepState(arc: .draining(until: state.end, total: state.duration)),
                               style: SweepStyle(arcRadius: 0.80, arcWidth: 12,
                                                 arcColor: state.phase.isBreak ? .indigo : .accentColor,
                                                 trackColor: Color(nsColor: .quaternaryLabelColor)))
                    .frame(width: side, height: side)
                    .accessibilityHidden(true)
            }
            centre(state: state, config: config)
                .frame(width: side * 0.62)
        }
        .frame(width: side, height: side)
        .accessibilityElement(children: state == nil ? .contain : .ignore)
        .accessibilityLabel(state.map { "\($0.phase.title), session \($0.sessionInCycle) of \($0.cycleLength)" } ?? "Focus")
        .accessibilityValue(state.map { TimeText.spoken($0.remaining(at: model.now())) + " left" } ?? "Not running")
    }

    @ViewBuilder private func centre(state: PomodoroState?, config: PomodoroConfig) -> some View {
        if let state {
            let now = model.now()
            VStack(spacing: 4) {
                Text(state.phase.title)
                    .font(.headline)
                Text(timerInterval: now...max(now, state.end), countsDown: true)
                    .font(.system(size: 44, weight: .light))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
                Text("Session \(state.sessionInCycle) of \(max(state.cycleLength, 1))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                let done = FocusRingLayout.completedInCycle(state)
                HStack(spacing: 3) {
                    ForEach(0..<max(state.cycleLength, 1), id: \.self) { index in
                        Image(systemName: index < done ? "drop.fill" : "drop")
                            .font(.caption2)
                            .foregroundStyle(index < done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    }
                }
                .accessibilityHidden(true)
            }
        } else {
            VStack(spacing: 10) {
                Text("\(config.focusMinutes) min focus")
                    .font(.title3)
                    .monospacedDigit()
                Button("Start focus") { model.startFocus() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
            }
        }
    }
}

/// The outer ring: one arc per phase, focus in accent and breaks in indigo; finished phases
/// solid, the rest at 0.2 (the current phase is drawn by the phase ring instead).
private struct CycleRing: View {
    let segments: [FocusRingSegment]
    let current: Int?
    let running: Bool

    var body: some View {
        Canvas { context, size in
            let r = min(size.width, size.height) / 2 * 0.93
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for segment in segments {
                var path = Path()
                path.addArc(center: center, radius: r, startAngle: .radians(segment.start - .pi / 2),
                            endAngle: .radians(segment.end - .pi / 2), clockwise: false)
                let colour: Color = segment.phase.isBreak ? .indigo : .accentColor
                let opacity: Double
                if let current, running {
                    opacity = segment.index < current ? 1 : (segment.index == current ? 0 : 0.2)
                } else {
                    opacity = 0.2
                }
                guard opacity > 0 else { continue }
                context.stroke(path, with: .color(colour.opacity(opacity)), style: StrokeStyle(lineWidth: 6, lineCap: .butt))
            }
        }
        .accessibilityHidden(true)
    }
}
