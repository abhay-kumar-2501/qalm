import Foundation
import QalmCore

/// The current local time as text (spec 4.5 "Clock and calendar", class P). No timer of its own:
/// the value is read when asked, and a change event is emitted on `NSSystemClockDidChange`,
/// `NSSystemTimeZoneDidChange` and `NSCalendarDayChanged`. The view formats the running clock.
final class SystemClockProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.clock"
    static let isUndocumented = false
    static let title = "Clock and time zone"
    static let metricIDs: [MetricID] = ["system.clock"]

    private let observers = ObserverBag()
    var hasEvents: Bool { true }

    func discover() -> [MetricDescriptor] {
        [.leaf("system.clock", "Local time", short: "TIME", unit: .none,
               source: .publicAPI("Date, TimeZone.current"), maxDemand: .event,
               note: "Changes on clock, time zone and day changes; no timer")]
    }

    func sample() -> [MetricReading] { [Self.reading()] }

    /// "Tue 1 Dec 2026, 05:19:29 (UTC-5, America/Toronto)". POSIX locale so the text is stable.
    static func format(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE d MMM yyyy, HH:mm:ss"
        let seconds = timeZone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let hours = abs(seconds) / 3600, minutes = abs(seconds) % 3600 / 60
        let offset = minutes == 0 ? "UTC\(sign)\(hours)" : String(format: "UTC%@%d:%02d", sign, hours, minutes)
        return "\(formatter.string(from: date)) (\(offset), \(timeZone.identifier))"
    }

    static func reading(at date: Date = Date(), timeZone: TimeZone = .current) -> MetricReading {
        .text("system.clock", format(date, timeZone: timeZone), at: date)
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        let names: [Notification.Name] = [.NSSystemClockDidChange, NSNotification.Name.NSSystemTimeZoneDidChange,
                                          .NSCalendarDayChanged]
        for name in names {
            observers.add(.default, name) { _ in emit([Self.reading()]) }
        }
    }

    func stopEvents() { observers.removeAll() }
}
