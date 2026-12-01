import Foundation
import Testing
@testable import QalmTime

@Suite struct PomodoroTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let config = PomodoroConfig.standard

    @Test func startsWithTwentyFiveMinutesOfFocus() {
        let state = PomodoroState.start(config: config, now: t0)
        #expect(state.phase == .focus)
        #expect(state.phase.title == "Focus")
        #expect(state.end == t0.addingTimeInterval(1500))
        #expect(state.duration == 1500)
        #expect(state.focusCompleted == 0)
        #expect(state.sessionText == "1/4")
    }

    @Test func chainsFocusShortBreakFocusAndALongBreakAfterFour() {
        var state = PomodoroState.start(config: config, now: t0)
        var now = t0
        var phases: [PomodoroPhase] = [state.phase]
        var lengths: [Double] = [state.duration]
        for _ in 0..<8 {
            now = state.end
            state = state.advanced(config: config, now: now)
            phases.append(state.phase)
            lengths.append(state.duration)
        }
        #expect(phases == [.focus, .shortBreak, .focus, .shortBreak, .focus, .shortBreak, .focus,
                           .longBreak, .focus])
        #expect(lengths == [1500, 300, 1500, 300, 1500, 300, 1500, 900, 1500])
        #expect(state.focusCompleted == 4)
    }

    @Test func nextPhaseStartsWhenTheCallerSays() {
        let state = PomodoroState.start(config: config, now: t0)
        let late = t0.addingTimeInterval(4000)
        let next = state.advanced(config: config, now: late)
        #expect(next.end == late.addingTimeInterval(300))
    }

    @Test func titlesAndBreakFlag() {
        #expect(PomodoroPhase.focus.title == "Focus")
        #expect(PomodoroPhase.shortBreak.title == "Short break")
        #expect(PomodoroPhase.longBreak.title == "Long break")
        #expect(!PomodoroPhase.focus.isBreak)
        #expect(PomodoroPhase.longBreak.isBreak)
    }

    @Test func customLengthsAndCycle() {
        let custom = PomodoroConfig(focusMinutes: 50, shortBreakMinutes: 10, longBreakMinutes: 30, longBreakEvery: 2)
        var state = PomodoroState.start(config: custom, now: t0)
        #expect(state.duration == 3000)
        state = state.advanced(config: custom, now: state.end)
        #expect(state.phase == .shortBreak)
        #expect(state.duration == 600)
        state = state.advanced(config: custom, now: state.end)
        state = state.advanced(config: custom, now: state.end)
        #expect(state.phase == .longBreak)
        #expect(state.duration == 1800)
        #expect(state.sessionText == "2/2")
    }

    @Test func configIsClamped() {
        let wild = PomodoroConfig(focusMinutes: 0, shortBreakMinutes: -3, longBreakMinutes: 100_000, longBreakEvery: 0)
        let clamped = wild.clamped
        #expect(clamped.focusMinutes == 1)
        #expect(clamped.shortBreakMinutes == 1)
        #expect(clamped.longBreakMinutes == 240)
        #expect(clamped.longBreakEvery == 2)
        let state = PomodoroState.start(config: wild, now: t0)
        #expect(state.duration == 60)
    }

    @Test func remainingAndFraction() {
        let state = PomodoroState.start(config: config, now: t0)
        #expect(state.remaining(at: t0.addingTimeInterval(300)) == 1200)
        #expect(state.fractionLeft(at: t0.addingTimeInterval(375)) == 0.75)
        #expect(state.remaining(at: t0.addingTimeInterval(9999)) == 0)
        #expect(state.fractionLeft(at: t0.addingTimeInterval(9999)) == 0)
    }

    @Test func sessionNumberDuringBreaks() {
        var state = PomodoroState.start(config: config, now: t0)
        state = state.advanced(config: config, now: state.end)
        #expect(state.phase == .shortBreak)
        #expect(state.sessionText == "1/4")
        state = state.advanced(config: config, now: state.end)
        #expect(state.sessionText == "2/4")
    }
}
