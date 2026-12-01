import Foundation

/// Pomodoro lengths, from settings. Out-of-range values are clamped so a hand-edited
/// `settings.json` cannot produce a zero-length phase.
struct PomodoroConfig: Equatable, Sendable {
    var focusMinutes = 25
    var shortBreakMinutes = 5
    var longBreakMinutes = 15
    var longBreakEvery = 4

    static let standard = PomodoroConfig()

    var clamped: PomodoroConfig {
        PomodoroConfig(focusMinutes: min(max(focusMinutes, 1), 240),
                       shortBreakMinutes: min(max(shortBreakMinutes, 1), 120),
                       longBreakMinutes: min(max(longBreakMinutes, 1), 240),
                       longBreakEvery: min(max(longBreakEvery, 2), 12))
    }
}

enum PomodoroPhase: String, Codable, Sendable {
    case focus, shortBreak, longBreak

    /// What the Island and the panel show as the title, in sentence case.
    var title: String {
        switch self {
        case .focus: "Focus"
        case .shortBreak: "Short break"
        case .longBreak: "Long break"
        }
    }
    var isBreak: Bool { self != .focus }
}

/// One running Pomodoro chain: focus, short break, focus, ... with a long break after every
/// `longBreakEvery` focus sessions. Pure value; the controller owns the clock.
struct PomodoroState: Codable, Equatable, Sendable {
    var phase: PomodoroPhase
    var end: Date
    /// Length of this phase when it began, so a later settings change does not skew the ring.
    var duration: Double
    /// Focus sessions finished so far in this chain.
    var focusCompleted: Int
    /// The cycle length when the chain started (for the `2/4` readout).
    var cycleLength: Int

    static func start(config: PomodoroConfig, now: Date) -> PomodoroState {
        let config = config.clamped
        let seconds = Double(config.focusMinutes) * 60
        return PomodoroState(phase: .focus, end: now.addingTimeInterval(seconds), duration: seconds,
                             focusCompleted: 0, cycleLength: config.longBreakEvery)
    }

    /// The phase that follows this one, starting at `now`. After the `longBreakEvery`-th focus
    /// session comes the long break; after any break, focus.
    func advanced(config: PomodoroConfig, now: Date) -> PomodoroState {
        let config = config.clamped
        var completed = focusCompleted
        let next: PomodoroPhase
        let minutes: Int
        switch phase {
        case .focus:
            completed += 1
            if completed % config.longBreakEvery == 0 {
                next = .longBreak
                minutes = config.longBreakMinutes
            } else {
                next = .shortBreak
                minutes = config.shortBreakMinutes
            }
        case .shortBreak, .longBreak:
            next = .focus
            minutes = config.focusMinutes
        }
        let seconds = Double(minutes) * 60
        return PomodoroState(phase: next, end: now.addingTimeInterval(seconds), duration: seconds,
                             focusCompleted: completed, cycleLength: config.longBreakEvery)
    }

    func remaining(at now: Date) -> Double { max(0, end.timeIntervalSince(now)) }

    func fractionLeft(at now: Date) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, remaining(at: now) / duration))
    }

    /// 1-based focus session this phase belongs to, within the cycle: `2` of 4.
    var sessionInCycle: Int {
        let length = max(cycleLength, 1)
        switch phase {
        case .focus: return focusCompleted % length + 1
        case .shortBreak, .longBreak: return (focusCompleted - 1) % length + 1
        }
    }

    var sessionText: String { "\(sessionInCycle)/\(max(cycleLength, 1))" }
}
