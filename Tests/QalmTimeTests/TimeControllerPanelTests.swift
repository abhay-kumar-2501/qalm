import Foundation
import QalmCore
import Testing
@testable import QalmTime

/// The controller additions the Plan & Time panel needs (M1, M3, M4, M6, M7).
@MainActor @Suite struct TimeControllerPanelTests {
    @Test func observerFiresOnChangesAndStopsWhenCancelled() {
        let h = TimeHarness()
        var calls = 0
        let token = h.controller.observe { calls += 1 }
        #expect(h.controller.changeObserverCount == 1)
        _ = h.controller.startTimer(name: "tea", seconds: 60)
        #expect(calls == 1)
        h.controller.startStopwatch()
        #expect(calls == 2)
        h.advanceAndFire(60)                              // the timer runs out
        #expect(calls == 3)
        h.controller.dismissFinished(h.controller.finished[0].id)
        #expect(calls == 4)
        h.controller.dismissFinished("missing")
        #expect(calls == 4)
        token.cancel()
        #expect(h.controller.changeObserverCount == 0)
        h.controller.resetStopwatch()
        #expect(calls == 4)
    }

    @Test func reconcileWithNothingDueDoesNotFire() {
        let h = TimeHarness()
        var calls = 0
        let token = h.controller.observe { calls += 1 }
        h.power.fire()
        #expect(calls == 0)
        token.cancel()
    }

    @Test func lapGoesThroughTheController() {
        let h = TimeHarness()
        #expect(!h.controller.lapStopwatch())
        h.controller.startStopwatch()
        h.advance(5)
        #expect(h.controller.lapStopwatch())
        #expect(h.controller.book.stopwatch?.laps == [5])
        #expect(h.settings.get(.timeTimers).stopwatch?.laps == [5])
    }

    @Test func ledgerGetsACompletedSessionWhenFocusRunsOut() {
        let h = TimeHarness()
        h.controller.startPomodoro()
        h.advanceAndFire(1500)
        let day = h.settings.get(.timeFocusLedger).day(h.clock.now, calendar: TimeHarness.utc)
        #expect(day.focusSeconds == 1500 && day.completed == 1 && day.interrupted == 0)
        // A break that runs out adds nothing.
        h.advanceAndFire(300)
        #expect(h.settings.get(.timeFocusLedger).day(h.clock.now, calendar: TimeHarness.utc).completed == 1)
    }

    @Test func ledgerGetsAnInterruptionOnSkipAndStopDuringFocus() {
        let h = TimeHarness()
        h.controller.startPomodoro()
        h.advance(600)
        h.controller.skipPomodoroPhase()                  // into a break
        var day = h.settings.get(.timeFocusLedger).day(h.clock.now, calendar: TimeHarness.utc)
        #expect(day.focusSeconds == 600 && day.interrupted == 1)
        h.controller.skipPomodoroPhase()                  // skipping a break records nothing
        h.advance(100)
        h.controller.stopPomodoro()
        day = h.settings.get(.timeFocusLedger).day(h.clock.now, calendar: TimeHarness.utc)
        #expect(day.focusSeconds == 700 && day.interrupted == 2 && day.completed == 0)
    }

    @Test func restartingAPomodoroDuringFocusRecordsTheInterruption() {
        let h = TimeHarness()
        h.controller.startPomodoro()
        h.advance(600)
        h.controller.startPomodoro()                      // start again, 10 minutes in
        let day = h.settings.get(.timeFocusLedger).day(h.clock.now, calendar: TimeHarness.utc)
        #expect(day.focusSeconds == 600 && day.interrupted == 1 && day.completed == 0)
        #expect(h.controller.book.pomodoro?.phase == .focus)
    }

    @Test func recentDurationsAreRemembered() {
        let h = TimeHarness()
        h.controller.rememberDuration(420)
        h.controller.rememberDuration(300)                // a preset
        #expect(h.controller.recentDurations == [420])
        #expect(h.settings.get(.timeRecentDurations) == [420])
    }

    @Test func sentenceCaseOnTheIsland() throws {
        let h = TimeHarness()
        let timer = try h.controller.startTimer(name: "tea", seconds: 60).get()
        h.controller.pause(timer.id)
        #expect(h.activity("timer.running.\(timer.id)")?.readout == .text("Paused"))
        h.controller.startPomodoro()
        for _ in 0..<7 { h.controller.skipPomodoroPhase() }
        #expect(h.activity("timer.running.pomodoro")?.title == "Long break")
    }

    @Test func newSettingKeysUseTheDocumentedNames() {
        #expect(SettingKey<String>.timePanelTab.name == "time.panel.tab")
        #expect(SettingKey<String>.timePanelTab.defaultValue == "timers")
        #expect(SettingKey<FocusLedger>.timeFocusLedger.name == "time.focusLedger")
        #expect(SettingKey<[Double]>.timeRecentDurations.name == "time.recentDurations")
        #expect(SettingKey<[Double]>.timeRecentDurations.defaultValue == [])
    }
}
