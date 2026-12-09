import Foundation
import QalmCore
import Testing
@testable import QalmTime

@MainActor @Suite struct TimeControllerTests {
    // MARK: Starting

    @Test func startingWithNothingPostsAndSchedulesNothing() {
        let h = TimeHarness()
        #expect(h.center.current.isEmpty)
        #expect(h.scheduler.pending.isEmpty)
        #expect(!h.calendar.wasTouched)
        #expect(h.settings.writes.isEmpty)
    }

    @Test func aTimerPostsTheRunningActivity() throws {
        let h = TimeHarness()
        let timer = try h.controller.startTimer(name: "tea", seconds: 300).get()
        let activity = try #require(h.activity("timer.running.\(timer.id)"))
        #expect(activity.kind == .timer)
        #expect(activity.lifetime == .ongoing)
        #expect(activity.urgency == .normal)
        #expect(activity.title == "tea")
        #expect(activity.glyph.symbol == "timer")
        #expect(activity.glyph.progress == 1)
        #expect(activity.readout == .countdown(until: h.clock.now.addingTimeInterval(300)))
        #expect(activity.actions.map(\.title) == ["Pause", "+1 min", "Cancel"])
    }

    @Test func anUnnamedTimerIsTitledTimer() throws {
        let h = TimeHarness()
        let timer = try h.controller.startTimer(name: nil, seconds: 60).get()
        #expect(h.activity("timer.running.\(timer.id)")?.title == "Timer")
    }

    @Test func rejectsBadLengthsAndASixthTimer() {
        let h = TimeHarness()
        #expect(h.controller.startTimer(name: nil, seconds: 0) == .failure(.invalid(.notPositive)))
        #expect(h.controller.startTimer(name: nil, seconds: 90_000) == .failure(.invalid(.tooLong)))
        for _ in 0..<5 { _ = h.controller.startTimer(name: nil, seconds: 60) }
        #expect(h.controller.startTimer(name: nil, seconds: 60) == .failure(.tooMany))
        #expect(h.controller.book.timers.count == 5)
    }

    @Test func refusesWhileStopped() {
        let h = TimeHarness(start: false)
        #expect(h.controller.startTimer(name: nil, seconds: 60) == .failure(.notRunning))
        #expect(h.center.current.isEmpty)
    }

    @Test func timersArePersistedAsDates() throws {
        let h = TimeHarness()
        let timer = try h.controller.startTimer(name: "tea", seconds: 300).get()
        let stored = h.settings.get(.timeTimers)
        #expect(stored.timers == [timer])
        #expect(stored.timers.first?.end == h.clock.now.addingTimeInterval(300))
    }

    // MARK: The one-shot

    @Test func oneShotIsArmedForTheNearestDeadline() throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "long", seconds: 600)
        #expect(h.scheduler.pending.map(\.delay) == [600])
        _ = h.controller.startTimer(name: "short", seconds: 60)
        #expect(h.scheduler.pending.count == 1)
        #expect(h.scheduler.pending.first?.delay == 60)
        h.advance(10)
        _ = h.controller.startTimer(name: "mid", seconds: 20)
        #expect(h.scheduler.pending.count == 1)
        #expect(h.scheduler.pending.first?.delay == 20)
    }

    @Test func pauseDisarmsAndResumeRearms() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: nil, seconds: 100).get().id
        h.advance(30)
        #expect(h.controller.pause(id))
        #expect(h.scheduler.pending.isEmpty)
        h.advance(500)
        #expect(h.controller.resume(id))
        #expect(h.scheduler.pending.map(\.delay) == [70])
    }

    @Test func nothingIsArmedWhenNothingWaits() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: nil, seconds: 100).get().id
        #expect(h.controller.cancel(id))
        #expect(h.scheduler.pending.isEmpty)
        h.controller.startStopwatch()
        #expect(h.scheduler.pending.isEmpty)
    }

    // MARK: Finishing

    @Test func aFinishedTimerPostsTheUrgentActivityAndPlaysTheSound() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: "tea", seconds: 300).get().id
        h.advanceAndFire(300)
        #expect(h.activity("timer.running.\(id)") == nil)
        let done = try #require(h.activity("timer.finished.\(id)"))
        #expect(done.kind == .timer)
        #expect(done.urgency == .urgent)
        #expect(done.lifetime == .transient(seconds: 60))
        #expect(done.glyph.symbol == "bell.fill")
        #expect(done.glyph.tint == .caution)
        #expect(done.readout == .text("00:00"))
        #expect(done.title == "tea")
        #expect(done.actions.map(\.title) == ["Restart", "+1 min", "Dismiss"])
        #expect(h.sound.played == ["Glass"])
        #expect(h.notifier.notifications.isEmpty)
        #expect(h.controller.book.timers.isEmpty)
        #expect(h.settings.get(.timeTimers).timers.isEmpty)
        #expect(h.scheduler.pending.isEmpty)
    }

    @Test func noListenerMeansAUserNotification() throws {
        let h = TimeHarness(listening: false)
        _ = h.controller.startTimer(name: "tea", seconds: 60)
        h.advanceAndFire(60)
        #expect(h.notifier.notifications.count == 1)
        #expect(h.notifier.notifications.first?.title == "tea")
        #expect(h.sound.played == ["Glass"])
    }

    @Test func deniedNotificationsFallBackToAnInAppNoticeAndASound() throws {
        let h = TimeHarness(listening: false)
        h.notifier.deliverable = false
        h.settings.set(.timeSound, "")                      // "None": the fallback adds a sound
        _ = h.controller.startTimer(name: "tea", seconds: 60)
        h.advanceAndFire(60)
        let notice = try #require(h.notices.shown.last)
        #expect(notice.title == "tea")
        #expect(notice.message == "Time is up")
        #expect(h.sound.played == [TimeController.fallbackSound])
    }

    @Test func aTimerThatEndedWhileTheMacSleptSaysWhenItFinished() throws {
        let h = TimeHarness(listening: false)
        h.notifier.deliverable = false
        _ = h.controller.startTimer(name: "tea", seconds: 60)
        let end = try #require(h.controller.book.timers.first?.end)
        h.advance(3 * 3600)                                  // asleep: the one-shot never fired
        h.controller.reconcile(refetchCalendar: true)        // wake
        let notice = try #require(h.notices.shown.last)
        #expect(notice.message == "Finished at \(TimeController.clockText(end, now: h.clock.now))")
        #expect(notice.message != "Time is up")
        let info = try #require(h.controller.finished.first)
        #expect(info.lateEnd == end)
        let done = h.controller.finishedActivity(info)
        #expect(done.subtitle == "Finished at \(TimeController.clockText(end, now: h.clock.now))")
    }

    @Test func aTimerThatEndedDaysAgoIncludesTheDate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)   // Friday 15 January 2027, 08:00 UTC
        let british = Locale(identifier: "en_GB")
        let utc = TimeHarness.utc
        var tokyo = utc
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(TimeController.clockText(now.addingTimeInterval(-3600), now: now, calendar: utc, locale: british) == "07:00")
        #expect(TimeController.clockText(now.addingTimeInterval(-3600), now: now, calendar: tokyo, locale: british) == "16:00")
        let old = TimeController.clockText(now.addingTimeInterval(-3 * 24 * 3600), now: now, calendar: utc, locale: british)
        #expect(old.contains("12 Jan 2027"))
        #expect(old.contains("08:00"))
    }

    @Test func aTimerNoticedWithinAMinuteStillSaysTimeIsUp() throws {
        let h = TimeHarness(listening: false)
        h.notifier.deliverable = false
        _ = h.controller.startTimer(name: "tea", seconds: 60)
        h.advance(60 + 30)
        h.controller.reconcile()
        #expect(h.notices.shown.last?.message == "Time is up")
    }

    @Test func severalTimersFinishingTogetherPlayOneSound() throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "a", seconds: 60)
        _ = h.controller.startTimer(name: "b", seconds: 60)
        h.advanceAndFire(60)
        #expect(h.sound.played == ["Glass"])
    }

    @Test func deliverableNotificationsShowNoExtraNotice() throws {
        let h = TimeHarness(listening: false)
        _ = h.controller.startTimer(name: "tea", seconds: 60)
        h.advanceAndFire(60)
        #expect(h.notices.shown.isEmpty)
    }

    @Test func aListenerThatLeavesStopsTheNotificationBeingSkipped() throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "a", seconds: 60)
        h.stopListening()
        h.advanceAndFire(60)
        #expect(h.notifier.notifications.count == 1)
    }

    @Test func soundSettingIsHonoured() throws {
        let h = TimeHarness()
        h.settings.set(.timeSound, "Ping")
        _ = h.controller.startTimer(name: nil, seconds: 10)
        h.advanceAndFire(10)
        #expect(h.sound.played == ["Ping"])
        h.settings.set(.timeSound, "")
        _ = h.controller.startTimer(name: nil, seconds: 10)
        h.advanceAndFire(10)
        #expect(h.sound.played == ["Ping"])
    }

    @Test func twoTimersDueTogetherSoundOnce() throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "a", seconds: 60)
        _ = h.controller.startTimer(name: "b", seconds: 60)
        h.advanceAndFire(60)
        #expect(h.activityIDs.filter { $0.hasPrefix("timer.finished.") }.count == 2)
        #expect(h.sound.played.count == 1)
    }

    @Test func aLateOneShotStillFiresWhatIsDue() throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: nil, seconds: 60)
        h.advanceAndFire(5000)
        #expect(h.activityIDs.contains { $0.hasPrefix("timer.finished.") })
    }

    @Test func anEarlyOneShotReArmsForTheRest() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: nil, seconds: 60).get().id
        h.advanceAndFire(59.5)
        #expect(h.activity("timer.running.\(id)") != nil)
        #expect(h.scheduler.pending.count == 1)
        #expect(h.scheduler.pending.first?.delay == 0.5)
    }

    // MARK: Finished actions

    @Test func restartStartsTheSameLengthAgain() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: "tea", seconds: 300).get().id
        h.advanceAndFire(300)
        h.run("restart", on: "timer.finished.\(id)")
        #expect(h.activity("timer.finished.\(id)") == nil)
        let running = try #require(h.controller.book.timers.first)
        #expect(running.name == "tea")
        #expect(running.total == 300)
        #expect(running.end == h.clock.now.addingTimeInterval(300))
    }

    @Test func plusOneMinuteStartsAMinuteWithTheSameName() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: "tea", seconds: 300).get().id
        h.advanceAndFire(300)
        h.run("plusMinute", on: "timer.finished.\(id)")
        #expect(h.activity("timer.finished.\(id)") == nil)
        #expect(h.controller.book.timers.first?.total == 60)
        #expect(h.controller.book.timers.first?.name == "tea")
    }

    @Test func dismissClearsTheFinishedActivity() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: nil, seconds: 5).get().id
        h.advanceAndFire(5)
        h.run("dismiss", on: "timer.finished.\(id)")
        #expect(h.activity("timer.finished.\(id)") == nil)
        #expect(h.controller.finished.isEmpty)
        #expect(h.controller.book.timers.isEmpty)
    }

    @Test func restartWithFiveRunningKeepsTheFinishedActivity() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: "a", seconds: 5).get().id
        h.advanceAndFire(5)
        for _ in 0..<5 { _ = h.controller.startTimer(name: nil, seconds: 600) }
        h.run("restart", on: "timer.finished.\(id)")
        #expect(h.activity("timer.finished.\(id)") != nil)
        #expect(h.controller.book.timers.count == 5)
    }

    // MARK: Running actions

    @Test func pauseActionShowsPausedAndResumeComesBack() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: "tea", seconds: 300).get().id
        h.advance(100)
        h.run("pause", on: "timer.running.\(id)")
        let paused = try #require(h.activity("timer.running.\(id)"))
        #expect(paused.readout == .text("Paused"))
        #expect(paused.subtitle == "3:20 left")
        #expect(paused.actions.map(\.title) == ["Resume", "+1 min", "Cancel"])
        h.advance(50)
        h.run("resume", on: "timer.running.\(id)")
        let running = try #require(h.activity("timer.running.\(id)"))
        #expect(running.readout == .countdown(until: h.clock.now.addingTimeInterval(200)))
    }

    @Test func plusMinuteActionExtendsAndRepostsTheRing() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: nil, seconds: 120).get().id
        h.advance(60)
        h.run("plusMinute", on: "timer.running.\(id)")
        let activity = try #require(h.activity("timer.running.\(id)"))
        #expect(activity.readout == .countdown(until: h.clock.now.addingTimeInterval(120)))
        #expect(activity.glyph.progress == 120.0 / 180.0)
        #expect(h.scheduler.pending.first?.delay == 120)
    }

    @Test func cancelActionEndsTheActivityAndTheWake() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: nil, seconds: 120).get().id
        h.run("cancel", on: "timer.running.\(id)")
        #expect(h.activity("timer.running.\(id)") == nil)
        #expect(h.controller.book.timers.isEmpty)
        #expect(h.scheduler.pending.isEmpty)
        #expect(h.settings.get(.timeTimers).timers.isEmpty)
    }

    @Test func unchangedStateIsNotPostedAgain() throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "a", seconds: 600)
        let before = h.events.count
        _ = h.controller.startTimer(name: "b", seconds: 600)
        let posts = h.events.dropFirst(before).filter {
            if case .posted = $0 { return true } else { return false }
        }
        #expect(posts.count == 1)
    }

    // MARK: Relaunch and wake

    @Test func timersSurviveARelaunch() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: "tea", seconds: 600).get().id
        h.controller.stop()
        #expect(h.center.current.isEmpty)
        h.advance(100)
        let again = TimeFeature(context: h.context, dependencies: h.controller.deps)
        again.start()
        let activity = try #require(h.activity("timer.running.\(id)"))
        #expect(activity.readout == .countdown(until: h.clock.now.addingTimeInterval(500)))
        #expect(h.scheduler.pending.first?.delay == 500)
        again.stop()
    }

    @Test func timersThatEndedWhileClosedFireOnceOnRestore() throws {
        let h = TimeHarness(start: false)
        var book = TimerBook()
        book.start(name: "old", seconds: 60, now: h.clock.now.addingTimeInterval(-3600), id: "old")
        book.start(name: "later", seconds: 600, now: h.clock.now, id: "later")
        h.settings.set(.timeTimers, book)
        h.controller.start()
        let done = try #require(h.activity("timer.finished.old"))
        #expect(done.subtitle == "Finished while qalm was not running")
        #expect(h.activity("timer.running.later") != nil)
        #expect(h.sound.played.count == 1)
        #expect(h.settings.get(.timeTimers).timers.map(\.id) == ["later"])
        // A second launch does not fire it again.
        h.controller.stop()
        h.controller.start()
        #expect(h.activity("timer.finished.old") == nil)
        #expect(h.sound.played.count == 1)
    }

    @Test func restoredMissedTimerNotifiesWithoutAListener() throws {
        let h = TimeHarness(listening: false, start: false)
        var book = TimerBook()
        book.start(name: "old", seconds: 60, now: h.clock.now.addingTimeInterval(-3600), id: "old")
        h.settings.set(.timeTimers, book)
        h.controller.start()
        #expect(h.notifier.notifications.map(\.title) == ["old"])
        #expect(h.notifier.notifications.first?.body == "Finished while qalm was not running")
    }

    @Test func wakeFromSleepFiresWhatPassed() throws {
        let h = TimeHarness()
        let id = try h.controller.startTimer(name: nil, seconds: 120).get().id
        h.advance(500)   // the machine slept; the one-shot never ran
        h.power.fire()
        #expect(h.activity("timer.finished.\(id)") != nil)
        #expect(h.scheduler.pending.isEmpty)
    }

    @Test func wakeRearmsForTimersStillRunning() throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: nil, seconds: 1000)
        h.advance(400)
        h.power.fire()
        #expect(h.scheduler.pending.count == 1)
        #expect(h.scheduler.pending.first?.delay == 600)
    }

    @Test func settingsJSONRoundTripKeepsTimers() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("QalmTimeTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: file)
        var book = TimerBook()
        let t = Date(timeIntervalSinceReferenceDate: 800_000_000)
        book.start(name: "tea", seconds: 300, now: t, id: "a")
        book.startStopwatch(now: t)
        book.startPomodoro(config: .standard, now: t)
        store.set(.timeTimers, book)
        store.flush()
        let reopened = SettingsStore(fileURL: file)
        #expect(reopened.get(.timeTimers) == book)
    }

    // MARK: Stopwatch

    @Test func stopwatchPostsASinceReadoutAndPausesToText() throws {
        let h = TimeHarness()
        h.controller.startStopwatch()
        let start = h.clock.now
        let running = try #require(h.activity("stopwatch.running"))
        #expect(running.kind == .timer)
        #expect(running.lifetime == .ongoing)
        #expect(running.readout == .stopwatch(since: start))
        #expect(running.actions.map(\.title) == ["Pause", "Reset"])
        h.advance(75)
        h.run("pause", on: "stopwatch.running")
        let paused = try #require(h.activity("stopwatch.running"))
        #expect(paused.readout == .text("1:15"))
        #expect(paused.actions.map(\.title) == ["Resume", "Reset"])
        h.advance(100)
        h.run("resume", on: "stopwatch.running")
        #expect(h.activity("stopwatch.running")?.readout == .stopwatch(since: h.clock.now.addingTimeInterval(-75)))
        h.run("reset", on: "stopwatch.running")
        #expect(h.activity("stopwatch.running") == nil)
        #expect(h.controller.book.stopwatch == nil)
    }

    @Test func stopwatchNeverArmsTheOneShot() {
        let h = TimeHarness()
        h.controller.startStopwatch()
        #expect(h.scheduler.entries.allSatisfy { $0.cancelled || $0.fired } || h.scheduler.pending.isEmpty)
        #expect(h.scheduler.pending.isEmpty)
    }

    // MARK: Pomodoro

    @Test func pomodoroPostsFocusThenBreak() throws {
        let h = TimeHarness()
        h.controller.startPomodoro()
        let focus = try #require(h.activity("timer.running.pomodoro"))
        #expect(focus.title == "Focus")
        #expect(focus.kind == .timer)
        #expect(focus.lifetime == .ongoing)
        #expect(focus.readout == .countdown(until: h.clock.now.addingTimeInterval(1500)))
        #expect(focus.actions.map(\.title) == ["Skip", "Stop"])
        #expect(h.scheduler.pending.first?.delay == 1500)
        h.advanceAndFire(1500)
        let rest = try #require(h.activity("timer.running.pomodoro"))
        #expect(rest.title == "Short break")
        #expect(rest.readout == .countdown(until: h.clock.now.addingTimeInterval(300)))
        #expect(h.sound.played == ["Glass"])
        #expect(h.scheduler.pending.first?.delay == 300)
        h.advanceAndFire(300)
        #expect(h.activity("timer.running.pomodoro")?.title == "Focus")
    }

    @Test func pomodoroUsesTheLengthsFromSettings() throws {
        let h = TimeHarness()
        h.settings.set(.pomodoroFocusMinutes, 50)
        h.settings.set(.pomodoroShortBreakMinutes, 10)
        h.controller.startPomodoro()
        #expect(h.scheduler.pending.first?.delay == 3000)
        h.advanceAndFire(3000)
        #expect(h.scheduler.pending.first?.delay == 600)
    }

    @Test func pomodoroSkipAndStop() throws {
        let h = TimeHarness()
        h.controller.startPomodoro()
        h.run("skip", on: "timer.running.pomodoro")
        #expect(h.activity("timer.running.pomodoro")?.title == "Short break")
        #expect(h.sound.played.isEmpty)
        h.run("stop", on: "timer.running.pomodoro")
        #expect(h.activity("timer.running.pomodoro") == nil)
        #expect(h.controller.book.pomodoro == nil)
        #expect(h.scheduler.pending.isEmpty)
    }

    @Test func pomodoroNotifiesWhenNobodyListens() throws {
        let h = TimeHarness(listening: false)
        h.controller.startPomodoro()
        h.advanceAndFire(1500)
        #expect(h.notifier.notifications.map(\.title) == ["Focus session done"])
    }

    @Test func pomodoroSharesTheOneShotWithTimers() throws {
        let h = TimeHarness()
        h.controller.startPomodoro()
        _ = h.controller.startTimer(name: nil, seconds: 100)
        #expect(h.scheduler.pending.count == 1)
        #expect(h.scheduler.pending.first?.delay == 100)
        h.advanceAndFire(100)
        #expect(h.scheduler.pending.first?.delay == 1400)
    }

    @Test func pomodoroSurvivesARelaunch() throws {
        let h = TimeHarness()
        h.controller.startPomodoro()
        h.controller.stop()
        h.advance(60)
        h.controller.start()
        #expect(h.activity("timer.running.pomodoro")?.readout == .countdown(until: h.clock.now.addingTimeInterval(1440)))
    }

    // MARK: Stop

    @Test func stopCleansUpEverything() throws {
        let h = TimeHarness()
        h.settings.set(.timeCalendarActivity, true)
        h.permissions.statuses[.calendar] = .granted
        _ = h.controller.startTimer(name: "a", seconds: 100)
        h.controller.startStopwatch()
        h.controller.startPomodoro()
        let id = try h.controller.startTimer(name: "b", seconds: 5).get().id
        h.advanceAndFire(5)
        #expect(h.activity("timer.finished.\(id)") != nil)
        #expect(h.context.verbs.verbs(of: .time).count == 5)
        h.controller.stop()
        #expect(h.center.current.isEmpty)
        #expect(h.scheduler.pending.isEmpty)
        #expect(h.power.observerCount == 0)
        #expect(h.settings.observerCount("time.calendarActivity") == 0)
        #expect(h.permissions.observerCount == 0)
        #expect(h.calendar.activeObservers == 0)
        #expect(h.context.verbs.verbs(of: .time).isEmpty)
        // The timers stay in settings for the next launch.
        #expect(h.settings.get(.timeTimers).timers.count == 1)
    }

    @Test func stopTwiceAndStartTwiceAreHarmless() throws {
        let h = TimeHarness()
        h.controller.start()
        #expect(h.power.observerCount == 1)
        h.controller.stop()
        h.controller.stop()
        #expect(h.power.observerCount == 0)
    }

    @Test func menuLinesListRunningThings() throws {
        let h = TimeHarness()
        #expect(h.controller.menuLines().isEmpty)
        _ = h.controller.startTimer(name: "tea", seconds: 300)
        h.controller.startStopwatch()
        h.controller.startPomodoro()
        h.advance(60)
        #expect(h.controller.menuLines() == ["tea  4:00", "Focus  24:00", "Stopwatch  1:00"])
    }
}
