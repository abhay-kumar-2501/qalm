import Foundation
import QalmCore
import Testing
@testable import QalmTime

@MainActor @Suite struct TimeCalendarTests {
    private func event(_ id: String, in seconds: Double, for length: Double = 1800, h: TimeHarness,
                       location: String? = nil, notes: String? = nil) -> CalendarEvent {
        let start = h.clock.now.addingTimeInterval(seconds)
        return CalendarEvent(id: id, title: "Meeting \(id)", start: start, end: start.addingTimeInterval(length),
                             calendarName: "Work", location: location, notes: notes)
    }

    /// The schedule as `loadUpcomingSchedule` delivers it (the fake answers at once).
    private func schedule(_ h: TimeHarness) -> [CalendarEvent] {
        var loaded: [CalendarEvent] = []
        h.controller.loadUpcomingSchedule { loaded = $0 }
        return loaded
    }

    // MARK: Opt-in (C14, 6.6 item 14)

    @Test func neverAskedMeansNoEventKitCallAtAll() {
        let h = TimeHarness()
        h.calendar.events = [event("a", in: 300, h: h)]
        h.power.fire()
        _ = h.controller.startTimer(name: nil, seconds: 10)
        h.advanceAndFire(10)
        #expect(!h.calendar.wasTouched)
        #expect(h.permissions.requests.isEmpty)
        #expect(h.activity("calendar.next") == nil)
    }

    @Test func switchedOnButNeverAskedDoesNotAskAtLaunch() {
        let h = TimeHarness(start: false)
        h.settings.set(.timeCalendarActivity, true)
        h.controller.start()
        #expect(h.permissions.requests.isEmpty)
        #expect(!h.calendar.wasTouched)
    }

    @Test func switchedOnAndDeniedMakesNoCallAndDoesNotOpenSettings() {
        let h = TimeHarness(start: false)
        h.permissions.statuses[.calendar] = .denied
        h.settings.set(.timeCalendarActivity, true)
        h.controller.start()
        h.settings.set(.timeCalendarActivity, false)
        h.settings.set(.timeCalendarActivity, true)
        #expect(!h.calendar.wasTouched)
        #expect(h.permissions.requests.isEmpty)
        #expect(h.permissions.openedSettings.isEmpty)
        #expect(h.activity("calendar.next") == nil)
    }

    @Test func accessGrantedButSwitchOffMakesNoCall() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.events = [event("a", in: 300, h: h)]
        h.power.fire()
        #expect(!h.calendar.wasTouched)
    }

    @Test func switchingOnAsksOnceAndWaitsForTheAnswer() {
        let h = TimeHarness()
        h.settings.set(.timeCalendarActivity, true)
        #expect(h.permissions.requests == [.calendar])
        #expect(h.permissions.observerCount == 1)
        #expect(!h.calendar.wasTouched)
        h.calendar.events = [event("a", in: 300, h: h)]
        h.permissions.answer(.calendar, .granted)
        #expect(h.permissions.observerCount == 0)
        #expect(h.calendar.fetches.count == 1)
        #expect(h.activity("calendar.next")?.title == "Meeting a")
    }

    @Test func aDeniedAnswerStaysQuiet() {
        let h = TimeHarness()
        h.settings.set(.timeCalendarActivity, true)
        h.permissions.answer(.calendar, .denied)
        #expect(!h.calendar.wasTouched)
        #expect(h.permissions.observerCount == 0)
        #expect(h.activity("calendar.next") == nil)
    }

    @Test func switchingOffTearsEverythingDown() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.events = [event("a", in: 300, h: h)]
        h.settings.set(.timeCalendarActivity, true)
        #expect(h.activity("calendar.next") != nil)
        #expect(h.calendar.activeObservers == 1)
        h.settings.set(.timeCalendarActivity, false)
        #expect(h.activity("calendar.next") == nil)
        #expect(h.calendar.activeObservers == 0)
        #expect(h.scheduler.pending.isEmpty)
    }

    // MARK: calendar.next

    @Test func postsTheNextEventTenMinutesBefore() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 1800, h: h, location: "Room 4", notes: "https://zoom.us/j/9")]
        h.power.fire()
        #expect(h.activity("calendar.next") == nil)
        // The one-shot waits for the 10 minute mark.
        #expect(h.scheduler.pending.first?.delay == 1200)
        h.advanceAndFire(1200)
        let next = try #require(h.activity("calendar.next"))
        #expect(next.kind == .calendar)
        #expect(next.lifetime == .ongoing)
        #expect(next.title == "Meeting a")
        #expect(next.readout == .countdown(until: h.clock.now.addingTimeInterval(600)))
        #expect(next.rows.map(\.label) == ["Time", "Where", "Join"])
        #expect(next.rows.first { $0.label == "Where" }?.value == "Room 4")
        #expect(next.rows.first { $0.label == "Join" }?.value == "Zoom")
        #expect(next.actions.map(\.title) == ["Open"])
    }

    @Test func tenAndOneMinuteHeadsUpsAreTransient() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 1800, h: h)]
        h.power.fire()
        h.advanceAndFire(1200)
        let tenMinutes = try #require(h.activity("calendar.soon"))
        #expect(tenMinutes.lifetime == .transient(seconds: 4))
        #expect(tenMinutes.readout == .text("in 10m"))
        #expect(tenMinutes.title == "Meeting a")
        #expect(h.scheduler.pending.first?.delay == 540)
        h.advanceAndFire(540)
        #expect(h.activity("calendar.soon")?.readout == .text("in 1m"))
    }

    @Test func headsUpsFireOnlyOnce() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 1800, h: h)]
        h.power.fire()
        h.advanceAndFire(1200)
        h.run("open", on: "calendar.next")
        h.center.end(id: "calendar.soon")
        h.advance(1)
        h.power.fire()
        #expect(h.activity("calendar.soon") == nil)
    }

    @Test func staysUpUntilAMinuteAfterTheStartThenEnds() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 400, h: h)]
        h.power.fire()
        #expect(h.activity("calendar.next")?.readout == .countdown(until: h.clock.now.addingTimeInterval(400)))
        h.advanceAndFire(340)   // one minute before
        h.advanceAndFire(60)    // the start
        #expect(h.activity("calendar.next")?.readout == .text(TimeController.nowReadout))
        #expect(TimeController.nowReadout.count <= Activity.maxReadoutCharacters)
        h.advanceAndFire(60)    // a minute after
        #expect(h.activity("calendar.next") == nil)
        #expect(h.scheduler.pending.count == 1)   // only the periodic refetch is left
    }

    @Test func wakingLateDoesNotAnnounceAStaleHeadsUp() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 1000, h: h)]
        h.power.fire()
        h.advance(900)   // slept through the 10 minute mark, now 100 s before the start
        h.power.fire()
        #expect(h.activity("calendar.next") != nil)
        #expect(h.activity("calendar.soon") == nil)
    }

    @Test func allDayEventsAreIgnored() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        var all = event("a", in: 100, h: h)
        all.isAllDay = true
        h.calendar.events = [all]
        h.power.fire()
        #expect(h.activity("calendar.next") == nil)
    }

    @Test func storeChangesRefetchAndRearm() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 3600, h: h)]
        h.power.fire()
        let before = h.calendar.fetches.count
        #expect(h.scheduler.pending.first?.delay == 3000)
        h.calendar.events = [event("b", in: 200, h: h)]
        h.calendar.storeChanged()
        #expect(h.calendar.fetches.count == before + 1)
        #expect(h.activity("calendar.next")?.title == "Meeting b")
        #expect(h.scheduler.pending.count == 1)
    }

    @Test func aDeletedEventEndsTheActivity() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 300, h: h)]
        h.power.fire()
        #expect(h.activity("calendar.next") != nil)
        h.calendar.events = []
        h.calendar.storeChanged()
        #expect(h.activity("calendar.next") == nil)
    }

    @Test func sharesTheSingleOneShotWithTimers() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 1800, h: h)]
        h.power.fire()
        _ = h.controller.startTimer(name: nil, seconds: 100)
        #expect(h.scheduler.pending.count == 1)
        #expect(h.scheduler.pending.first?.delay == 100)
        h.advanceAndFire(100)
        #expect(h.scheduler.pending.count == 1)
        #expect(h.scheduler.pending.first?.delay == 1100)
    }

    @Test func refetchesSixHourlyWhenNothingIsComing() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.power.fire()
        let delay = h.scheduler.pending.first?.delay ?? -1
        #expect(delay == 21600, "delay bits \(delay.bitPattern)")
        let before = h.calendar.fetches.count
        h.calendar.events = [event("late", in: 6 * 3600 + 600, h: h)]
        h.advanceAndFire(6 * 3600)
        #expect(h.calendar.fetches.count == before + 1)
        #expect(h.activity("calendar.next")?.title == "Meeting late")
    }

    @Test func openActionUsesTheMeetingLinkOrCalendar() throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.settings.set(.timeCalendarActivity, true)
        h.calendar.events = [event("a", in: 300, h: h, notes: "https://meet.google.com/abc-defg-hij")]
        h.power.fire()
        h.run("open", on: "calendar.next")
        #expect(h.opener.opened.map(\.absoluteString) == ["https://meet.google.com/abc-defg-hij"])
        h.calendar.events = [event("b", in: 300, h: h)]
        h.calendar.storeChanged()
        h.run("open", on: "calendar.next")
        #expect(h.opener.opened.last == TimeController.calendarAppURL)
    }

    // MARK: My Schedule

    @Test func scheduleAccessFollowsThePermission() {
        let h = TimeHarness()
        #expect(h.controller.scheduleAccess == .notDetermined)
        h.permissions.statuses[.calendar] = .denied
        #expect(h.controller.scheduleAccess == .denied)
        h.permissions.statuses[.calendar] = .granted
        #expect(h.controller.scheduleAccess == .granted)
    }

    @Test func scheduleReadsNothingWithoutAccess() {
        let h = TimeHarness()
        h.calendar.events = [event("a", in: 300, h: h)]
        #expect(schedule(h).isEmpty)
        h.permissions.statuses[.calendar] = .denied
        #expect(schedule(h).isEmpty)
        #expect(!h.calendar.wasTouched)
    }

    @Test func scheduleListsTodayAndTomorrow() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        let day = TimeHarness.utc.startOfDay(for: h.clock.now)
        let inside = CalendarEvent(id: "in", title: "Inside", start: day.addingTimeInterval(86_400 + 3600),
                                   end: day.addingTimeInterval(86_400 + 7200))
        let outside = CalendarEvent(id: "out", title: "Outside", start: day.addingTimeInterval(2 * 86_400 + 3600),
                                    end: day.addingTimeInterval(2 * 86_400 + 7200))
        h.calendar.events = [inside, outside]
        #expect(schedule(h).map(\.id) == ["in"])
        #expect(h.calendar.fetches.count == 1)
        #expect(h.calendar.fetches.first?.from == day)
    }

    @Test func requestingAccessIsUserInitiatedAndOnlyWhenNeverAsked() {
        let h = TimeHarness()
        h.controller.requestCalendarAccess()
        #expect(h.permissions.requests == [.calendar])
        h.permissions.statuses[.calendar] = .denied
        h.controller.requestCalendarAccess()
        #expect(h.permissions.requests == [.calendar])
        h.controller.openCalendarPrivacySettings()
        #expect(h.permissions.openedSettings == [.calendar])
    }
}
