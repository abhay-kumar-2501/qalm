import Foundation
import Testing
@testable import QalmTime

@Suite struct MeetingLinkTests {
    private func link(_ text: String) -> String? {
        MeetingLinks.link(url: nil, location: text, notes: nil)?.absoluteString
    }

    @Test(arguments: [
        "https://zoom.us/j/123456789?pwd=abc",
        "https://us02web.zoom.us/j/123456789",
        "https://company.zoom.us/my/room",
        "https://meet.google.com/abc-defg-hij",
        "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc",
        "https://teams.live.com/meet/9876543210",
        "https://company.webex.com/meet/someone",
        "https://webex.com/join/xyz",
        "https://facetime.apple.com/join#v=1&p=abc",
        "zoommtg://zoom.us/join?confno=123456789",
    ])
    func recognisesKnownServices(url: String) {
        #expect(link("Join here: \(url) thanks") == url)
        #expect(MeetingLinks.isMeetingURL(URL(string: url)!))
    }

    @Test(arguments: [
        "https://example.com/meeting",
        "https://evilzoom.us/j/1",
        "https://zoom.us.evil.com/j/1",
        "https://meet.google.com/",
        "https://docs.google.com/document/d/1",
        "https://notwebex.com/x",
        "ftp://zoom.us/j/1",
        "mailto:a@zoom.us",
    ])
    func ignoresOtherLinks(url: String) {
        #expect(link("see \(url)") == nil)
    }

    @Test func prefersTheURLFieldThenLocationThenNotes() {
        let field = URL(string: "https://meet.google.com/aaa-bbbb-ccc")
        let result = MeetingLinks.link(url: field, location: "https://zoom.us/j/1", notes: "https://teams.microsoft.com/l/x")
        #expect(result == field)
        let fromLocation = MeetingLinks.link(url: URL(string: "https://example.com"), location: "https://zoom.us/j/1",
                                             notes: "https://teams.microsoft.com/l/x")
        #expect(fromLocation?.absoluteString == "https://zoom.us/j/1")
        let fromNotes = MeetingLinks.link(url: nil, location: "Room 4", notes: "Agenda\nhttps://teams.microsoft.com/l/x\nBye")
        #expect(fromNotes?.absoluteString == "https://teams.microsoft.com/l/x")
        #expect(MeetingLinks.link(url: nil, location: nil, notes: nil) == nil)
        #expect(MeetingLinks.link(url: nil, location: "Room 4", notes: "bring snacks") == nil)
    }

    @Test func skipsOtherLinksToFindAMeetingLink() {
        let notes = "Doc https://example.com/doc and call https://zoom.us/j/55."
        #expect(MeetingLinks.link(url: nil, location: nil, notes: notes)?.absoluteString == "https://zoom.us/j/55")
    }

    @Test func trimsTrailingPunctuationAndBrackets() {
        #expect(link("(https://zoom.us/j/9).") == "https://zoom.us/j/9")
        #expect(link("<https://meet.google.com/abc-defg-hij>") == "https://meet.google.com/abc-defg-hij")
        #expect(link("Link: https://zoom.us/j/9, password 1234") == "https://zoom.us/j/9")
    }

    @Test func schemeAndHostAreCaseInsensitive() {
        #expect(link("HTTPS://MEET.GOOGLE.COM/abc-defg-hij") != nil)
    }

    @Test func namesTheService() {
        #expect(MeetingLinks.serviceName(URL(string: "https://zoom.us/j/1")!) == "Zoom")
        #expect(MeetingLinks.serviceName(URL(string: "https://meet.google.com/a-b-c")!) == "Google Meet")
        #expect(MeetingLinks.serviceName(URL(string: "https://teams.microsoft.com/l/x")!) == "Teams")
        #expect(MeetingLinks.serviceName(URL(string: "https://a.webex.com/x")!) == "Webex")
        #expect(MeetingLinks.serviceName(URL(string: "https://facetime.apple.com/join")!) == "FaceTime")
        #expect(MeetingLinks.serviceName(URL(string: "https://example.com")!) == nil)
    }
}

@Suite struct CalendarWindowTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func event(_ id: String, in seconds: Double, allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(id: id, title: id, start: t0.addingTimeInterval(seconds), end: t0.addingTimeInterval(seconds + 1800),
                      isAllDay: allDay, calendarName: "Work")
    }

    @Test func activeFromTenMinutesBeforeUntilOneMinuteAfter() {
        let events = [event("a", in: 600)]
        #expect(CalendarWindow.active(events, now: t0.addingTimeInterval(-1)) == nil)
        #expect(CalendarWindow.active(events, now: t0)?.id == "a")
        #expect(CalendarWindow.active(events, now: t0.addingTimeInterval(599))?.id == "a")
        #expect(CalendarWindow.active(events, now: t0.addingTimeInterval(600))?.id == "a")
        #expect(CalendarWindow.active(events, now: t0.addingTimeInterval(659))?.id == "a")
        #expect(CalendarWindow.active(events, now: t0.addingTimeInterval(660)) == nil)
    }

    @Test func allDayEventsNeverQualify() {
        #expect(CalendarWindow.active([event("a", in: 60, allDay: true)], now: t0) == nil)
        #expect(CalendarWindow.nextBoundary([event("a", in: 60, allDay: true)], after: t0) == nil)
        #expect(CalendarWindow.soonMarks([event("a", in: 60, allDay: true)], now: t0).isEmpty)
    }

    @Test func prefersTheUpcomingEventOverOneThatJustStarted() {
        let events = [event("started", in: -30), event("next", in: 300)]
        #expect(CalendarWindow.active(events, now: t0)?.id == "next")
        #expect(CalendarWindow.active([event("started", in: -30)], now: t0)?.id == "started")
    }

    @Test func earliestOfSeveralUpcoming() {
        let events = [event("later", in: 500), event("sooner", in: 200)]
        #expect(CalendarWindow.active(events, now: t0)?.id == "sooner")
    }

    @Test func boundariesAreTenMinutesOneMinuteStartAndOneMinuteAfter() {
        let events = [event("a", in: 3600)]
        #expect(CalendarWindow.nextBoundary(events, after: t0) == t0.addingTimeInterval(3000))
        #expect(CalendarWindow.nextBoundary(events, after: t0.addingTimeInterval(3000)) == t0.addingTimeInterval(3540))
        #expect(CalendarWindow.nextBoundary(events, after: t0.addingTimeInterval(3540)) == t0.addingTimeInterval(3600))
        #expect(CalendarWindow.nextBoundary(events, after: t0.addingTimeInterval(3600)) == t0.addingTimeInterval(3660))
        #expect(CalendarWindow.nextBoundary(events, after: t0.addingTimeInterval(3660)) == nil)
        #expect(CalendarWindow.nextBoundary([], after: t0) == nil)
    }

    @Test func nextBoundaryPicksTheEarliestAcrossEvents() {
        let events = [event("late", in: 7200), event("early", in: 1000)]
        #expect(CalendarWindow.nextBoundary(events, after: t0) == t0.addingTimeInterval(400))
    }

    @Test func soonMarksAtTenAndOneMinutes() {
        let events = [event("a", in: 1000)]
        #expect(CalendarWindow.soonMarks(events, now: t0.addingTimeInterval(399)).isEmpty)
        #expect(CalendarWindow.soonMarks(events, now: t0.addingTimeInterval(400)) == [.init(eventID: "a", minutes: 10)])
        #expect(CalendarWindow.soonMarks(events, now: t0.addingTimeInterval(429)) == [.init(eventID: "a", minutes: 10)])
        #expect(CalendarWindow.soonMarks(events, now: t0.addingTimeInterval(431)).isEmpty)
        #expect(CalendarWindow.soonMarks(events, now: t0.addingTimeInterval(940)) == [.init(eventID: "a", minutes: 1)])
        #expect(CalendarWindow.soonMarks(events, now: t0.addingTimeInterval(1000)).isEmpty)
    }

    @Test func soonMarkIsSkippedWhenWeWokeLate() {
        let events = [event("a", in: 1000)]
        #expect(CalendarWindow.soonMarks(events, now: t0.addingTimeInterval(700)).isEmpty)
    }

    @Test func soonMarkKeyIsStable() {
        #expect(CalendarWindow.SoonMark(eventID: "x", minutes: 10).key == "x|10")
    }
}

@Suite struct ScheduleListTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    let locale = Locale(identifier: "en_GB")

    /// 2026-03-10 09:00 UTC.
    var now: Date { Date(timeIntervalSince1970: 1_773_133_200) }

    private func at(_ hour: Int, dayOffset: Int = 0, minute: Int = 0) -> Date {
        let start = calendar.startOfDay(for: now)
        let day = calendar.date(byAdding: .day, value: dayOffset, to: start)!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private func event(_ title: String, _ start: Date, hours: Double = 1, allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(id: title + "\(start.timeIntervalSince1970)", title: title, start: start,
                      end: start.addingTimeInterval(hours * 3600), isAllDay: allDay, calendarName: "Work")
    }

    @Test func spanIsTodayAndTomorrow() {
        let span = ScheduleList.span(now: now, calendar: calendar)
        #expect(span.from == at(0))
        #expect(span.to == at(0, dayOffset: 2))
    }

    @Test func dropsEndedAndOutOfRangeEventsAndSorts() {
        let events = [
            event("later", at(15)),
            event("ended", at(7), hours: 1),
            event("running", at(8, minute: 30), hours: 1),
            event("tomorrow", at(9, dayOffset: 1)),
            event("dayAfter", at(9, dayOffset: 2)),
            event("yesterday", at(9, dayOffset: -1)),
        ]
        let titles = ScheduleList.select(events, now: now, calendar: calendar).map(\.title)
        #expect(titles == ["running", "later", "tomorrow"])
    }

    @Test func keepsTheFirstTen() {
        let events = (0..<15).map { event("e\($0)", at(10, minute: $0)) }
        let selected = ScheduleList.select(events, now: now, calendar: calendar)
        #expect(selected.count == 10)
        #expect(selected.first?.title == "e0")
        #expect(selected.last?.title == "e9")
    }

    @Test func allDayEventsComeFirstAtTheSameStart() {
        let events = [event("timed", at(0), hours: 12), event("holiday", at(0), hours: 24, allDay: true)]
        #expect(ScheduleList.select(events, now: now, calendar: calendar).map(\.title) == ["holiday", "timed"])
    }

    @Test func timeLabels() {
        let today = event("a", at(14))
        let tomorrow = event("b", at(9, dayOffset: 1, minute: 30))
        let allDay = event("c", at(0), hours: 24, allDay: true)
        #expect(ScheduleList.timeLabel(today, now: now, calendar: calendar, locale: locale) == "14:00")
        #expect(ScheduleList.timeLabel(tomorrow, now: now, calendar: calendar, locale: locale) == "Tomorrow 09:30")
        #expect(ScheduleList.timeLabel(allDay, now: now, calendar: calendar, locale: locale) == "All day")
    }

    @Test func detailJoinsCalendarLocationAndLink() {
        var e = event("a", at(14))
        #expect(ScheduleList.detail(e) == "Work")
        e.location = "Room 4"
        #expect(ScheduleList.detail(e) == "Work · Room 4")
        e.notes = "https://zoom.us/j/1"
        #expect(ScheduleList.detail(e) == "Work · Room 4 · Join Zoom")
        e.location = "https://zoom.us/j/1"
        #expect(ScheduleList.detail(e) == "Work · Join Zoom")
        e.calendarName = ""
        e.location = nil
        e.notes = nil
        #expect(ScheduleList.detail(e) == "")
    }

    @Test func meetingLinkComesFromTheEvent() {
        var e = event("a", at(14))
        #expect(e.meetingLink == nil)
        e.notes = "join: https://meet.google.com/abc-defg-hij"
        #expect(e.meetingLink?.absoluteString == "https://meet.google.com/abc-defg-hij")
    }
}
