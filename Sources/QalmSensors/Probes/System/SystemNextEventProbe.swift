import EventKit
import Foundation
import QalmCore

/// The next calendar event (spec 4.5 "Clock and calendar", unverified leaf).
///
/// EventKit, public. This probe NEVER requests access: `discover()` returns [] unless
/// `EKEventStore.authorizationStatus(for: .event)` is already `.fullAccess` (the user opted in
/// elsewhere in the app). On this Mac the status is `notDetermined`, so the leaf is hidden. The title is
/// the owner's data, so the leaf is `identifying`. Re-read on `EKEventStoreChanged`.
final class SystemNextEventProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.nextEvent"
    static let isUndocumented = false
    static let title = "Next calendar event"
    static let metricIDs: [MetricID] = ["system.calendar.nextEvent"]

    private let observers = ObserverBag()
    var hasEvents: Bool { true }

    static var isGranted: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func discover() -> [MetricDescriptor] {
        guard Self.isGranted else { return [] }
        return [.leaf("system.calendar.nextEvent", "Next event", short: "NEXT", unit: .none,
                      source: .publicAPI("EventKit EKEventStore.events(matching:)"), maxDemand: .event,
                      identifying: true, note: "Needs the Calendar permission; never requested here")]
    }

    func sample() -> [MetricReading] {
        guard Self.isGranted else { return [] }
        let store = EKEventStore()
        let now = Date()
        let end = now.addingTimeInterval(7 * 86_400)
        let events = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
            .filter { $0.startDate > now && !$0.isAllDay }   // the next one to start: a trigger needs a future start
            .sorted { $0.startDate < $1.startDate }
        guard let next = events.first else { return [.text("system.calendar.nextEvent", "No events in the next 7 days")] }
        return [.text("system.calendar.nextEvent", Self.machineText(start: next.startDate, title: next.title,
                                                              calendar: next.calendar?.title))]
    }

    /// The leaf's value: `"<epoch seconds>\t<title>\t<calendar>"`. Automations schedules its "a
    /// calendar event starts" trigger from the epoch and filters on the title and calendar, which the
    /// reader-friendly text of `format` cannot give back. Tabs and newlines in a name become spaces.
    static func machineText(start: Date, title: String?, calendar: String?) -> String {
        func clean(_ text: String?) -> String {
            (text ?? "").replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        let epoch = Int(start.timeIntervalSince1970.rounded(.down))
        return "\(epoch)\t\(clean(title).isEmpty ? "Untitled" : clean(title))\t\(clean(calendar))"
    }

    /// Reader-friendly text, not the leaf value: "Today 14:30 · Title", "Tomorrow 09:00 · Title", "Thu 09:00 · Title"; "Now · Title" when started.
    static func format(start: Date, title: String?, now: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        let name = (title?.isEmpty == false) ? title! : "Untitled"
        if start <= now { return "Now · \(name)" }
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: start)
        let day: String
        if calendar.isDate(start, inSameDayAs: now) { day = "Today" }
        else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(start, inSameDayAs: tomorrow) { day = "Tomorrow" }
        else { formatter.dateFormat = "EEE"; day = formatter.string(from: start) }
        return "\(day) \(time) · \(name)"
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        let probe = self
        observers.add(.default, .EKEventStoreChanged) { _ in emit(probe.sample()) }
    }

    func stopEvents() { observers.removeAll() }
}
