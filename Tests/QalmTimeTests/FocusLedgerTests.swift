import Foundation
import Testing
@testable import QalmTime

@Suite struct FocusLedgerTests {
    let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// 2026-12-01 10:00 UTC.
    let noon = Date(timeIntervalSince1970: 1_796_119_200)

    func day(_ offset: Int, hour: Double = 10) -> Date {
        utc.startOfDay(for: noon).addingTimeInterval(Double(offset) * 86_400 + hour * 3600)
    }

    @Test func keysAreCalendarDays() {
        #expect(FocusLedger.key(for: noon, calendar: utc) == "2026-12-01")
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // 10:00 UTC is 19:00 in Tokyo, same day; 20:00 UTC is the next day there.
        #expect(FocusLedger.key(for: noon, calendar: tokyo) == "2026-12-01")
        #expect(FocusLedger.key(for: noon.addingTimeInterval(10 * 3600), calendar: tokyo) == "2026-12-02")
    }

    @Test func completedAddsTheWholeLengthAndASession() {
        var ledger = FocusLedger()
        ledger.recordCompleted(seconds: 1500, at: noon, calendar: utc)
        ledger.recordCompleted(seconds: 1500, at: noon.addingTimeInterval(3600), calendar: utc)
        let today = ledger.day(noon, calendar: utc)
        #expect(today == FocusDay(day: "2026-12-01", focusSeconds: 3000, completed: 2, interrupted: 0))
        #expect(ledger.days.count == 1)
    }

    @Test func interruptedAddsWhatRanAndACutShort() {
        var ledger = FocusLedger()
        ledger.recordInterrupted(seconds: 600, at: noon, calendar: utc)
        ledger.recordInterrupted(seconds: -5, at: noon, calendar: utc)
        #expect(ledger.day(noon, calendar: utc) == FocusDay(day: "2026-12-01", focusSeconds: 600, completed: 0, interrupted: 2))
    }

    @Test func dayBoundaryFollowsTheInjectedCalendar() {
        var ledger = FocusLedger()
        let lateNight = day(0, hour: 23.9)
        let afterMidnight = day(1, hour: 0.1)
        ledger.recordCompleted(seconds: 1500, at: lateNight, calendar: utc)
        ledger.recordCompleted(seconds: 1500, at: afterMidnight, calendar: utc)
        #expect(ledger.days.map(\.day) == ["2026-12-01", "2026-12-02"])
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        var other = FocusLedger()
        other.recordCompleted(seconds: 1500, at: lateNight, calendar: ny)
        other.recordCompleted(seconds: 1500, at: afterMidnight, calendar: ny)
        #expect(other.days.map(\.day) == ["2026-12-01"])
    }

    @Test func streakCountsConsecutiveDaysWithACompletedSession() {
        var ledger = FocusLedger()
        for offset in [-3, -2, -1, 0] { ledger.recordCompleted(seconds: 1500, at: day(offset), calendar: utc) }
        ledger.recordCompleted(seconds: 1500, at: day(-5), calendar: utc)
        #expect(ledger.streak(now: day(0), calendar: utc) == 4)
        // Nothing yet today: the run up to yesterday still counts.
        #expect(ledger.streak(now: day(1), calendar: utc) == 4)
        // A gap of a whole day ends it.
        #expect(ledger.streak(now: day(2), calendar: utc) == 0)
        // Interrupted-only days do not count.
        var cut = FocusLedger()
        cut.recordInterrupted(seconds: 100, at: day(0), calendar: utc)
        #expect(cut.streak(now: day(0), calendar: utc) == 0)
    }

    @Test func keepsNinetyDays() {
        var ledger = FocusLedger()
        for offset in stride(from: -120, through: 0, by: 1) {
            ledger.recordCompleted(seconds: 60, at: day(offset), calendar: utc)
        }
        #expect(ledger.days.count == FocusLedger.keptDays)
        #expect(ledger.days.first?.day == FocusLedger.key(for: day(-89), calendar: utc))
        #expect(ledger.days.last?.day == "2026-12-01")
    }

    @Test func lastDaysFillsGapsOldestFirst() {
        var ledger = FocusLedger()
        ledger.recordCompleted(seconds: 1500, at: day(-2), calendar: utc)
        let week = ledger.lastDays(7, now: noon, calendar: utc)
        #expect(week.count == 7)
        #expect(week.last?.day.day == "2026-12-01")
        #expect(week.map(\.day.focusSeconds) == [0, 0, 0, 0, 1500, 0, 0])
    }

    @Test func roundTripsThroughJSON() throws {
        var ledger = FocusLedger()
        ledger.recordCompleted(seconds: 1500, at: noon, calendar: utc)
        let data = try JSONEncoder().encode(ledger)
        #expect(try JSONDecoder().decode(FocusLedger.self, from: data) == ledger)
    }
}
