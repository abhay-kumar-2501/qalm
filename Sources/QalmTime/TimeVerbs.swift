import Foundation
import QalmCore

/// The five verbs of `QalmTime` (spec 3.7, 10B.3), all `.benign`. Registered in `start()` and
/// removed with `unregisterAll(for: .time)` in `stop()`. Each `describe` is one sentence and
/// changes nothing.
extension TimeController {
    func registerVerbs() {
        let verbs = context.verbs

        verbs.register(Verb(
            id: "time.startTimer", title: "Start a timer", feature: .time,
            parameters: [
                VerbParameter(name: "duration", title: "Duration", kind: .duration),
                VerbParameter(name: "name", title: "Name", kind: .text, isRequired: false),
            ],
            effect: .benign,
            describe: { [weak self] params in
                guard let seconds = params["duration"]?.seconds else { return "Would start a timer, but no duration was given." }
                if let problem = DurationParser.validate(seconds: seconds) {
                    return "Would not start a timer: \(problem.message.lowercased())."
                }
                if self?.book.isFull == true { return "Would not start a timer: five are already running." }
                let name = DurationParser.cleanName(params["name"]?.text)
                return "Would start a \(DurationFormat.clock(seconds)) timer\(name.map { " named \u{201C}\($0)\u{201D}" } ?? "")."
            },
            run: { [weak self] params, _ in
                guard let self else { return .failed("feature is off") }
                guard let seconds = params["duration"]?.seconds else { return .failed("Duration is required") }
                switch self.startTimer(name: params["name"]?.text, seconds: seconds) {
                case .success(let timer):
                    return .done("Started a \(DurationFormat.clock(timer.total)) timer")
                case .failure(let error):
                    return .failed(error.message)
                }
            }))

        verbs.register(Verb(
            id: "time.cancelTimers", title: "Cancel all timers", feature: .time,
            effect: .benign,
            describe: { [weak self] _ in
                let count = self?.book.timers.count ?? 0
                return count == 0 ? "Would cancel nothing: no timers are running."
                                  : "Would cancel \(count) running timer\(count == 1 ? "" : "s")."
            },
            run: { [weak self] _, _ in
                guard let self else { return .failed("feature is off") }
                let count = self.cancelAllTimers()
                return .done(count == 0 ? "No timers were running" : "Cancelled \(count) timer\(count == 1 ? "" : "s")")
            }))

        verbs.register(Verb(
            id: "time.startStopwatch", title: "Start the stopwatch", feature: .time,
            effect: .benign,
            describe: { [weak self] _ in
                self?.stopwatchIsTicking == true ? "Would leave the running stopwatch as it is."
                                                 : "Would start the stopwatch from zero."
            },
            run: { [weak self] _, _ in
                guard let self else { return .failed("feature is off") }
                if self.stopwatchIsTicking { return .done("The stopwatch is already running") }
                self.startStopwatch()
                return .done("Started the stopwatch")
            }))

        verbs.register(Verb(
            id: "time.startPomodoro", title: "Start Pomodoro", feature: .time,
            effect: .benign,
            describe: { [weak self] _ in
                let minutes = self?.pomodoroConfig.focusMinutes ?? PomodoroConfig.standard.focusMinutes
                return "Would start a Pomodoro with a \(minutes) minute focus session."
            },
            run: { [weak self] _, _ in
                guard let self else { return .failed("feature is off") }
                self.startPomodoro()
                return .done("Started a Pomodoro")
            }))

        verbs.register(Verb(
            id: "time.stopPomodoro", title: "Stop Pomodoro", feature: .time,
            effect: .benign,
            describe: { [weak self] _ in
                self?.book.pomodoro == nil ? "Would do nothing: no Pomodoro is running." : "Would stop the running Pomodoro."
            },
            run: { [weak self] _, _ in
                guard let self else { return .failed("feature is off") }
                let wasRunning = self.book.pomodoro != nil
                self.stopPomodoro()
                return .done(wasRunning ? "Stopped the Pomodoro" : "No Pomodoro was running")
            }))
    }

    var stopwatchIsTicking: Bool {
        guard let stopwatch = book.stopwatch else { return false }
        return !stopwatch.isPaused
    }
}
