import Foundation
import QalmCore
import Testing
@testable import QalmTime

@MainActor @Suite struct TimeVerbTests {
    private func run(_ h: TimeHarness, _ id: String, _ params: [String: VerbValue] = [:]) async -> VerbOutcome {
        await h.context.verbs.run(id, params, context: VerbContext(initiator: .user))
    }

    @Test func registersExactlyTheFiveVerbs() {
        let h = TimeHarness()
        let ids = h.context.verbs.verbs(of: .time).map(\.id)
        #expect(ids == ["time.startTimer", "time.cancelTimers", "time.startStopwatch", "time.startPomodoro", "time.stopPomodoro"])
        for verb in h.context.verbs.verbs(of: .time) {
            #expect(verb.feature == .time)
            #expect(verb.effect([:]) == .benign)
        }
    }

    @Test func startTimerDeclaresItsParameters() throws {
        let h = TimeHarness()
        let verb = try #require(h.context.verbs.verb("time.startTimer"))
        #expect(verb.parameters.map(\.name) == ["duration", "name"])
        #expect(verb.parameters[0].isRequired)
        #expect(!verb.parameters[1].isRequired)
        if case .duration = verb.parameters[0].kind {} else { Issue.record("duration should be a .duration parameter") }
        if case .text = verb.parameters[1].kind {} else { Issue.record("name should be a .text parameter") }
    }

    @Test func startTimerRuns() async throws {
        let h = TimeHarness()
        let outcome = await run(h, "time.startTimer", ["duration": .duration(seconds: 300), "name": .text("tea")])
        #expect(outcome == .done("Started a 5:00 timer"))
        #expect(h.controller.book.timers.first?.name == "tea")
        #expect(h.controller.book.timers.first?.total == 300)
    }

    @Test func startTimerWithoutNameRuns() async {
        let h = TimeHarness()
        let outcome = await run(h, "time.startTimer", ["duration": .duration(seconds: 60)])
        #expect(outcome == .done("Started a 1:00 timer"))
        #expect(h.controller.book.timers.first?.name == nil)
    }

    @Test func startTimerValidatesBeforeRunning() async {
        let h = TimeHarness()
        #expect(await run(h, "time.startTimer") == .failed("Duration is required"))
        #expect(await run(h, "time.startTimer", ["duration": .text("5m")]) == .failed("Duration: unexpected value"))
        #expect(await run(h, "time.startTimer", ["duration": .duration(seconds: 60), "extra": .flag(true)])
                == .failed("unknown parameter extra"))
        #expect(await run(h, "time.startTimer", ["duration": .duration(seconds: 0)]) == .failed(TimeError.invalid(.notPositive).message))
        #expect(await run(h, "time.startTimer", ["duration": .duration(seconds: 100_000)]) == .failed(TimeError.invalid(.tooLong).message))
        #expect(h.controller.book.timers.isEmpty)
    }

    @Test func startTimerFailsWhenFull() async {
        let h = TimeHarness()
        for _ in 0..<5 { _ = h.controller.startTimer(name: nil, seconds: 60) }
        let outcome = await run(h, "time.startTimer", ["duration": .duration(seconds: 60)])
        #expect(outcome == .failed(TimeError.tooMany.message))
    }

    @Test func cancelTimersCancelsEveryCountdownOnly() async {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "a", seconds: 60)
        _ = h.controller.startTimer(name: "b", seconds: 60)
        h.controller.startStopwatch()
        #expect(await run(h, "time.cancelTimers") == .done("Cancelled 2 timers"))
        #expect(h.controller.book.timers.isEmpty)
        #expect(h.controller.book.stopwatch != nil)
        #expect(await run(h, "time.cancelTimers") == .done("No timers were running"))
    }

    @Test func startStopwatchRunsAndIsIdempotent() async {
        let h = TimeHarness()
        #expect(await run(h, "time.startStopwatch") == .done("Started the stopwatch"))
        let start = h.controller.book.stopwatch?.started
        h.advance(30)
        #expect(await run(h, "time.startStopwatch") == .done("The stopwatch is already running"))
        #expect(h.controller.book.stopwatch?.started == start)
    }

    @Test func pomodoroVerbsStartAndStop() async {
        let h = TimeHarness()
        #expect(await run(h, "time.startPomodoro") == .done("Started a Pomodoro"))
        #expect(h.controller.book.pomodoro?.phase == .focus)
        #expect(await run(h, "time.stopPomodoro") == .done("Stopped the Pomodoro"))
        #expect(h.controller.book.pomodoro == nil)
        #expect(await run(h, "time.stopPomodoro") == .done("No Pomodoro was running"))
    }

    @Test func describeChangesNothing() async throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "a", seconds: 60)
        let before = h.controller.book
        let writes = h.settings.writes.count
        let postedBefore = h.events.count
        for verb in h.context.verbs.verbs(of: .time) {
            let params: [String: VerbValue] = verb.id == "time.startTimer"
                ? ["duration": .duration(seconds: 300), "name": .text("tea")] : [:]
            let sentence = await verb.describe(params)
            #expect(!sentence.isEmpty)
            #expect(sentence.hasSuffix("."))
            #expect(!sentence.contains("\n"))
        }
        #expect(h.controller.book == before)
        #expect(h.settings.writes.count == writes)
        #expect(h.events.count == postedBefore)
        #expect(h.scheduler.pending.count == 1)
    }

    @Test func describeSentences() async throws {
        let h = TimeHarness()
        let start = try #require(h.context.verbs.verb("time.startTimer"))
        #expect(await start.describe(["duration": .duration(seconds: 300), "name": .text("tea")])
                == "Would start a 5:00 timer named \u{201C}tea\u{201D}.")
        #expect(await start.describe(["duration": .duration(seconds: 90)]) == "Would start a 1:30 timer.")
        let cancel = try #require(h.context.verbs.verb("time.cancelTimers"))
        #expect(await cancel.describe([:]) == "Would cancel nothing: no timers are running.")
        _ = h.controller.startTimer(name: nil, seconds: 60)
        #expect(await cancel.describe([:]) == "Would cancel 1 running timer.")
    }

    @Test func verbsVanishWhenTheFeatureStops() async {
        let h = TimeHarness()
        h.controller.stop()
        #expect(h.context.verbs.verbs(of: .time).isEmpty)
        #expect(await run(h, "time.startTimer", ["duration": .duration(seconds: 60)]) == .failed("feature is off"))
    }

    @Test func startingAgainReRegistersWithoutDuplicates() {
        let h = TimeHarness()
        h.controller.stop()
        h.controller.start()
        #expect(h.context.verbs.verbs(of: .time).count == 5)
    }
}
