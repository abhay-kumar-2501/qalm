import QalmCore
import SwiftUI

/// The sweep state of a countdown on a dial: a draining arc and a hand that turns once a
/// minute and lands on 12 when the timer ends; both fixed (the arc at half opacity) when paused.
enum CountdownSweep {
    static func state(for timer: CountdownTimer, at now: Date) -> SweepState {
        if let left = timer.pausedRemaining {
            return SweepState(arc: .fixed(timer.fractionLeft(at: now)),
                              hand: .fixed(angle: SweepMath.unit(-left / 60) * 2 * .pi))
        }
        return SweepState(arc: .draining(until: timer.end, total: timer.total),
                          hand: .sweeping(anchor: timer.end, period: 60))
    }

    /// The mini ring in a timer row: the arc alone.
    static func ring(for timer: CountdownTimer, at now: Date) -> SweepState {
        timer.isPaused ? SweepState(arc: .fixed(timer.fractionLeft(at: now)))
                       : SweepState(arc: .draining(until: timer.end, total: timer.total))
    }
}

/// The Timers tab's 280 pt instrument: the selected timer's countdown, or the dial setter when
/// no timer exists.
struct CountdownDial: View {
    let model: TimePanelModel
    var side: CGFloat = 280

    var body: some View {
        let now = model.now()
        let timer = model.selectedTimer
        let setter = model.book.timers.isEmpty
        let showsNumerals = timer.map { $0.total <= 3600 } ?? (model.setterMinutes <= 60)
        ZStack {
            Circle()
                .fill(.quaternary.opacity(0.6))
                .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            DialFace(numerals: showsNumerals ? Array(stride(from: 5, through: 60, by: 5)) : [])
                .padding(1)
            SweepLayerView(state: sweep(timer: timer, now: now),
                           style: SweepStyle(arcOpacity: timer?.isPaused == true ? 0.5 : 1))
                .accessibilityHidden(true)
            if setter { knob }
            centre(timer: timer, now: now)
                .frame(width: side * 0.6)
                .allowsHitTesting(false)
        }
        .frame(width: side, height: side)
        .modifier(DialAccessibility(model: model, timer: timer, setter: setter, side: side))
    }

    private func sweep(timer: CountdownTimer?, now: Date) -> SweepState {
        if let timer { return CountdownSweep.state(for: timer, at: now) }
        return SweepState(arc: .fixed(DialSetterMath.arcFraction(minutes: model.setterMinutes)))
    }

    /// The setter's drag handle at the end of the pending arc.
    private var knob: some View {
        let geometry = DialGeometry(side: side)
        let angle = DialGeometry.angle(forFraction: DialSetterMath.arcFraction(minutes: model.setterMinutes))
        let point = geometry.point(angle: angle, distance: DialGeometry.arcRadius * geometry.radius)
        return Circle()
            .fill(Color.accentColor)
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2))
            .frame(width: 18, height: 18)
            .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
            .position(point)
            .opacity(model.setterMinutes > 0 ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func centre(timer: CountdownTimer?, now: Date) -> some View {
        VStack(spacing: 4) {
            if let timer {
                Text(timer.displayName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let left = timer.pausedRemaining {
                    Text(DurationFormat.clock(left))
                        .font(.system(size: 44, weight: .light))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("Paused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(timerInterval: now...max(now, timer.end), countsDown: true)
                        .font(.system(size: 44, weight: .light))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .multilineTextAlignment(.center)
                    Label(ScheduleList.timeText(timer.end, calendar: model.calendar), systemImage: "bell")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if timer.total > 3600 {
                    Text("of \(TimeText.length(timer.total))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            } else {
                Text("Drag to set")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                RollingNumber(model.setterMinutes == 0 ? "0:00" : DurationFormat.clock(Double(model.setterMinutes) * 60),
                              value: Double(model.setterMinutes))
                    .font(.system(size: 44, weight: .light))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(model.setterMinutes > 0 ? "Return to start" : "Arrow keys adjust")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One accessibility element for the dial: the countdown's state, or the adjustable setter.
private struct DialAccessibility: ViewModifier {
    let model: TimePanelModel
    let timer: CountdownTimer?
    let setter: Bool
    let side: CGFloat

    func body(content: Content) -> some View {
        if setter {
            content.modifier(DialSetterGesture(model: model, side: side))
        } else if let timer {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Timer \(timer.displayName)")
                .accessibilityValue(TimeText.spoken(timer.remaining(at: model.now())) + (timer.isPaused ? " left, paused" : " left"))
        } else {
            content
        }
    }
}
