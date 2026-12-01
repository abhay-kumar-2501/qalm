import Foundation

/// One day of focus: how long focus phases ran, how many ran out and how many were cut short.
struct FocusDay: Codable, Equatable, Sendable {
    /// `yyyy-MM-dd` in the calendar the ledger was written with.
    var day: String
    var focusSeconds: Double
    var completed: Int
    var interrupted: Int

    init(day: String, focusSeconds: Double = 0, completed: Int = 0, interrupted: Int = 0) {
        self.day = day
        self.focusSeconds = focusSeconds
        self.completed = completed
        self.interrupted = interrupted
    }
}

/// Focus history for the Focus tab, the last `keptDays` days. Pure value, persisted under
/// `time.focusLedger`; every function takes the calendar so day boundaries are testable.
struct FocusLedger: Codable, Equatable, Sendable {
    static let keptDays = 90

    /// Oldest first, one entry per day that has anything.
    var days: [FocusDay] = []

    static func key(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func day(_ date: Date, calendar: Calendar) -> FocusDay {
        let key = Self.key(for: date, calendar: calendar)
        return days.first { $0.day == key } ?? FocusDay(day: key)
    }

    /// A focus phase ran out: its whole length counts and one session completed.
    mutating func recordCompleted(seconds: Double, at date: Date, calendar: Calendar) {
        update(date, calendar: calendar) {
            $0.focusSeconds += max(0, seconds)
            $0.completed += 1
        }
    }

    /// A focus phase was skipped or stopped: the part that ran counts, one session cut short.
    mutating func recordInterrupted(seconds: Double, at date: Date, calendar: Calendar) {
        update(date, calendar: calendar) {
            $0.focusSeconds += max(0, seconds)
            $0.interrupted += 1
        }
    }

    private mutating func update(_ date: Date, calendar: Calendar, _ change: (inout FocusDay) -> Void) {
        let key = Self.key(for: date, calendar: calendar)
        if let index = days.firstIndex(where: { $0.day == key }) {
            change(&days[index])
        } else {
            var day = FocusDay(day: key)
            change(&day)
            days.append(day)
            days.sort { $0.day < $1.day }
        }
        prune(now: date, calendar: calendar)
    }

    /// Drops days more than `keptDays - 1` days before `now`'s day (today plus 89 days back stay).
    mutating func prune(now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        guard let oldest = calendar.date(byAdding: .day, value: -(Self.keptDays - 1), to: today) else { return }
        let cutoff = Self.key(for: oldest, calendar: calendar)
        days.removeAll { $0.day < cutoff }
    }

    /// The last `count` days ending today, oldest first, with empty days filled in.
    func lastDays(_ count: Int, now: Date, calendar: Calendar) -> [(date: Date, day: FocusDay)] {
        let today = calendar.startOfDay(for: now)
        return (0..<max(count, 0)).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (date, day(date, calendar: calendar))
        }
    }

    /// Consecutive days with at least one completed session, ending today; when today has none
    /// yet, the run ending yesterday still counts.
    func streak(now: Date, calendar: Calendar) -> Int {
        var date = calendar.startOfDay(for: now)
        if day(date, calendar: calendar).completed == 0 {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: date) else { return 0 }
            date = yesterday
        }
        var count = 0
        while day(date, calendar: calendar).completed > 0, count < Self.keptDays {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previous
        }
        return count
    }
}
