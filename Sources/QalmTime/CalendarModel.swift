import Foundation

/// One calendar event, copied out of EventKit so the rest of the target never touches it.
struct CalendarEvent: Equatable, Sendable, Identifiable {
    /// Unique per occurrence (a repeating event gets one id per start).
    var id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var calendarName: String
    var location: String?
    var notes: String?
    var url: URL?
    /// The calendar's colour as `#RRGGBB`, nil when unknown.
    var colorHex: String?

    init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false,
         calendarName: String = "", location: String? = nil, notes: String? = nil, url: URL? = nil,
         colorHex: String? = nil) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.calendarName = calendarName
        self.location = location
        self.notes = notes
        self.url = url
        self.colorHex = colorHex
    }

    var meetingLink: URL? { MeetingLinks.link(url: url, location: location, notes: notes) }
}

/// When the `calendar.next` activity is up and when it changes. Pure functions of the event
/// list and the clock.
enum CalendarWindow {
    /// The activity appears this long before an event starts ...
    static let lead: TimeInterval = 10 * 60
    /// ... and goes this long after it started.
    static let grace: TimeInterval = 60
    /// A "soon" heads-up is only shown if its moment passed no more than this long ago, so a
    /// wake from sleep at 08:59 does not announce an event "in 10 minutes".
    static let soonFreshness: TimeInterval = 30

    /// The event `calendar.next` shows at `now`: an upcoming timed event inside its window,
    /// else one that started less than a minute ago. All-day events never qualify.
    static func active(_ events: [CalendarEvent], now: Date) -> CalendarEvent? {
        let inWindow = events
            .filter { !$0.isAllDay && now >= $0.start.addingTimeInterval(-lead) && now < $0.start.addingTimeInterval(grace) }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        return inWindow.first { $0.start >= now } ?? inWindow.first
    }

    /// The next moment after `now` at which the activity or a heads-up changes: 10 min before,
    /// 1 min before, the start, and 1 min after.
    static func nextBoundary(_ events: [CalendarEvent], after now: Date) -> Date? {
        var best: Date?
        for event in events where !event.isAllDay {
            for offset in [-lead, -60, 0, grace] {
                let moment = event.start.addingTimeInterval(offset)
                if moment > now, best == nil || moment < best! { best = moment }
            }
        }
        return best
    }

    struct SoonMark: Hashable, Sendable {
        var eventID: String
        /// 10 or 1.
        var minutes: Int
        var key: String { "\(eventID)|\(minutes)" }
    }

    /// Heads-ups due now: 10 and 1 minute before an event, each only just reached.
    static func soonMarks(_ events: [CalendarEvent], now: Date) -> [SoonMark] {
        var marks: [SoonMark] = []
        for event in events where !event.isAllDay {
            for (minutes, offset) in [(10, lead), (1, 60.0)] {
                let moment = event.start.addingTimeInterval(-offset)
                if now >= moment, now < moment + soonFreshness, now < event.start {
                    marks.append(SoonMark(eventID: event.id, minutes: minutes))
                }
            }
        }
        return marks
    }
}

/// My Schedule (10.18): which events the `schedule` command lists, and how a row reads.
enum ScheduleList {
    static let limit = 10

    /// Start of today and the end of tomorrow: the span the command covers.
    static func span(now: Date, calendar: Calendar) -> (from: Date, to: Date) {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 2, to: today) ?? today.addingTimeInterval(2 * 86_400)
        return (today, end)
    }

    /// The next `limit` events of today and tomorrow that have not ended yet, earliest first.
    /// Events that already ended today are dropped; an event in progress stays.
    static func select(_ events: [CalendarEvent], now: Date, calendar: Calendar, limit: Int = ScheduleList.limit) -> [CalendarEvent] {
        let (from, to) = span(now: now, calendar: calendar)
        return events
            .filter { $0.start < to && $0.end > from && $0.end > now }
            .sorted { a, b in
                if a.start != b.start { return a.start < b.start }
                if a.isAllDay != b.isAllDay { return a.isAllDay }
                return a.title < b.title
            }
            .prefix(limit)
            .map { $0 }
    }

    /// `14:00`, `All day`, or `Tomorrow 09:30`.
    static func timeLabel(_ event: CalendarEvent, now: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let tomorrow = calendar.isDate(event.start, inSameDayAs: calendar.date(byAdding: .day, value: 1, to: now) ?? now)
        let prefix = tomorrow ? "Tomorrow " : ""
        if event.isAllDay { return tomorrow ? "Tomorrow, all day" : "All day" }
        return prefix + timeText(event.start, calendar: calendar, locale: locale)
    }

    static func timeText(_ date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// `Work · Room 4` (calendar name, then location), skipping empty parts.
    static func detail(_ event: CalendarEvent) -> String {
        var parts: [String] = []
        if !event.calendarName.isEmpty { parts.append(event.calendarName) }
        if let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty,
           MeetingLinks.urls(in: location).isEmpty {
            parts.append(location)
        }
        if let link = event.meetingLink, let service = MeetingLinks.serviceName(link) { parts.append("Join \(service)") }
        return parts.joined(separator: " · ")
    }
}
