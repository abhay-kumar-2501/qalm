import CoreGraphics
import Foundation
import Testing
@testable import QalmTime

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func degrees(_ value: Double) -> Double { value * .pi / 180 }

@Suite struct DialSetterTests {
    @Test func angleToMinutesSnapsToWholeMinutes() {
        #expect(DialSetterMath.minutes(forTotalAngle: 0) == 0)
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(90)) == 15)
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(92)) == 15)     // 15.3 min
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(94)) == 16)     // 15.7 min
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(360)) == 60)
    }

    @Test func aboveAnHourSnapsToFiveMinutes() {
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(360 + 6)) == 60)       // 61 min
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(360 + 18)) == 65)      // 63 min
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(360 + 90)) == 75)
        #expect(DialSetterMath.minutes(forTotalAngle: degrees(360 * 10)) == DialSetterMath.maxMinutes)
    }

    @Test func draggingPastTwelveWrapsIntoTheNextHour() {
        // At 58 minutes, moving the pointer just past 12 continues to 61 rather than 1.
        var total = DialSetterMath.turnsFor(minutes: 58)
        total = DialSetterMath.unwrap(total: total, toAngle: degrees(6))
        #expect(DialSetterMath.minutes(forTotalAngle: total) == 60)     // 61 snaps to 60
        total = DialSetterMath.unwrap(total: total, toAngle: degrees(30))
        #expect(DialSetterMath.minutes(forTotalAngle: total) == 65)
        // Going back the other way crosses 12 downwards.
        total = DialSetterMath.unwrap(total: total, toAngle: degrees(350))
        #expect(DialSetterMath.minutes(forTotalAngle: total) == 58)
    }

    @Test func neverBelowZero() {
        let total = DialSetterMath.unwrap(total: DialSetterMath.turnsFor(minutes: 1), toAngle: degrees(300))
        #expect(total == 0)
    }

    @Test func arrowStepsAndArc() {
        #expect(DialSetterMath.stepped(5, by: 1) == 6)
        #expect(DialSetterMath.stepped(5, by: -5) == 0)
        #expect(DialSetterMath.stepped(2, by: -5) == 0)
        #expect(DialSetterMath.stepped(238, by: 5) == 240)
        #expect(DialSetterMath.arcFraction(minutes: 15) == 0.25)
        #expect(DialSetterMath.arcFraction(minutes: 60) == 1)
        #expect(DialSetterMath.arcFraction(minutes: 75) == 0.25)
        #expect(DialSetterMath.arcFraction(minutes: 0) == 0)
    }
}

@Suite struct LapStatsTests {
    let stats = LapStats(laps: [62.5, 120.0, 185.25, 240.0])

    @Test func splitsAreDeltas() {
        #expect(stats.splits == [62.5, 57.5, 65.25, 54.75])
    }

    @Test func fastestAndSlowestFromThreeLaps() {
        #expect(stats.fastestIndex == 3)
        #expect(stats.slowestIndex == 2)
        #expect(LapStats(laps: [10, 25]).fastestIndex == nil)
        #expect(LapStats(laps: [10, 25]).slowestIndex == nil)
        let rows = stats.rows
        #expect(rows.map(\.number) == [4, 3, 2, 1])
        #expect(rows.first?.isFastest == true)
        #expect(rows[1].isSlowest == true)
        #expect(rows.filter(\.isFastest).count == 1 && rows.filter(\.isSlowest).count == 1)
    }

    @Test func equalLapsMarkNoSlowestDuplicate() {
        let even = LapStats(laps: [10, 20, 30])
        #expect(even.fastestIndex == 0)
        #expect(even.rows.filter(\.isSlowest).count <= 1)
        #expect(!even.rows.contains { $0.isFastest && $0.isSlowest })
    }

    @Test func copyTextIsTabSeparatedOldestFirst() {
        #expect(stats.copyText == """
        Lap\tLap time\tTotal
        1\t01:02.50\t01:02.50
        2\t00:57.50\t02:00.00
        3\t01:05.25\t03:05.25
        4\t00:54.75\t04:00.00
        """)
    }

    @Test func hundredthsFormatting() {
        #expect(TimeText.hundredths(0) == "00:00.00")
        #expect(TimeText.hundredths(7.256) == "00:07.25")
        #expect(TimeText.hundredths(3723.45) == "1:02:03.45")
    }
}

@Suite struct FocusRingTests {
    @Test func segmentsForEveryCycleLength() {
        for length in 2...12 {
            let config = PomodoroConfig(focusMinutes: 25, shortBreakMinutes: 5, longBreakMinutes: 15, longBreakEvery: length)
            let segments = FocusRingLayout.segments(config: config)
            #expect(segments.count == length * 2)
            #expect(segments.last?.phase == .longBreak)
            #expect(segments.filter { $0.phase == .shortBreak }.count == length - 1)
            // Proportional sweeps, equal 3° gaps, one full turn in all.
            let gap = 3 * Double.pi / 180
            let total = segments.reduce(0) { $0 + $1.sweep } + gap * Double(segments.count)
            #expect(abs(total - 2 * .pi) < 1e-9)
            let focus = segments[0].sweep, shortBreak = segments[1].sweep
            #expect(abs(focus / shortBreak - 5) < 1e-9)
            for (a, b) in zip(segments, segments.dropFirst()) {
                #expect(abs(b.start - a.end - gap) < 1e-9)
            }
            #expect(abs(segments[0].start - gap / 2) < 1e-9)
        }
    }

    @Test func currentSegmentFollowsThePhase() {
        let config = PomodoroConfig.standard
        let now = Date(timeIntervalSinceReferenceDate: 0)
        var state = PomodoroState.start(config: config, now: now)
        #expect(FocusRingLayout.currentIndex(state) == 0)
        #expect(FocusRingLayout.completedInCycle(state) == 0)
        state = state.advanced(config: config, now: now)
        #expect(FocusRingLayout.currentIndex(state) == 1)
        #expect(FocusRingLayout.completedInCycle(state) == 1)
        for _ in 0..<6 { state = state.advanced(config: config, now: now) }
        #expect(state.phase == .longBreak)
        #expect(FocusRingLayout.currentIndex(state) == 7)
        #expect(FocusRingLayout.completedInCycle(state) == 4)
    }
}

@Suite struct FocusStatsModelTests {
    /// Tuesday 2026-12-01 10:00 UTC.
    let now = Date(timeIntervalSince1970: 1_796_119_200)

    func ledger() -> FocusLedger {
        var ledger = FocusLedger()
        let day: (Int) -> Date = { self.now.addingTimeInterval(Double($0) * 86_400) }
        ledger.recordCompleted(seconds: 1500, at: day(0), calendar: utc)
        ledger.recordCompleted(seconds: 1500, at: day(0), calendar: utc)
        ledger.recordInterrupted(seconds: 600, at: day(0), calendar: utc)
        ledger.recordCompleted(seconds: 3000, at: day(-1), calendar: utc)
        ledger.recordCompleted(seconds: 1500, at: day(-3), calendar: utc)
        ledger.recordCompleted(seconds: 1500, at: day(-20), calendar: utc)
        ledger.recordInterrupted(seconds: 100, at: day(-40), calendar: utc)
        return ledger
    }

    @Test func tilesFromAFixedLedger() {
        let stats = FocusStatsModel.make(ledger: ledger(), now: now, calendar: utc, locale: Locale(identifier: "en_US"))
        #expect(stats.todaySeconds == 3600)
        #expect(stats.todayCompleted == 2)
        #expect(stats.todayInterrupted == 1)
        #expect(stats.streak == 2)
        #expect(TimeText.length(stats.todaySeconds) == "1 h")
    }

    @Test func weekBarsAndMean() {
        let stats = FocusStatsModel.make(ledger: ledger(), now: now, calendar: utc, locale: Locale(identifier: "en_US"))
        #expect(stats.week.map(\.minutes) == [0, 0, 0, 25, 0, 50, 60])
        #expect(stats.week.map(\.label) == ["W", "T", "F", "S", "S", "M", "T"])
        #expect(stats.week.last?.isToday == true)
        #expect(stats.week.filter(\.isToday).count == 1)
        #expect(abs(stats.weekMeanMinutes - 135.0 / 7) < 1e-9)
        #expect(stats.chartSummary(calendar: utc, locale: Locale(identifier: "en_US"))
                == "Focus time, last 7 days, total 2 hours 15 minutes, best Tuesday 1 hour.")
    }

    @Test func completionOverThirtyDays() {
        let stats = FocusStatsModel.make(ledger: ledger(), now: now, calendar: utc)
        #expect(stats.completed30 == 5)
        #expect(stats.interrupted30 == 1)
        #expect(stats.completionRate == 5.0 / 6.0)
        #expect(FocusStatsModel.make(ledger: FocusLedger(), now: now, calendar: utc).completionRate == nil)
    }

    @Test func lengthWords() {
        #expect(TimeText.length(6000) == "1 h 40 min")
        #expect(TimeText.length(1500) == "25 min")
        #expect(TimeText.length(45) == "45 s")
        #expect(TimeText.spoken(6000) == "1 hour 40 minutes")
        #expect(TimeText.spoken(60) == "1 minute")
    }
}

@Suite struct DayStripTests {
    let now = Date(timeIntervalSince1970: 1_796_119_200)   // 10:00 UTC
    var midnight: Date { utc.startOfDay(for: now) }

    func event(_ id: String, from: Double, to: Double, allDay: Bool = false, color: String? = nil) -> CalendarEvent {
        CalendarEvent(id: id, title: id, start: midnight.addingTimeInterval(from * 3600),
                      end: midnight.addingTimeInterval(to * 3600), isAllDay: allDay, colorHex: color)
    }

    @Test func blocksArePlacedOnTwentyFourHours() {
        let blocks = DayStripLayout.blocks([event("a", from: 6, to: 12, color: "#FF0000"), event("b", from: 18, to: 19)],
                                           day: now, calendar: utc, width: 240)
        #expect(blocks.count == 2)
        #expect(blocks[0] == DayStripLayout.Block(id: "a", x: 60, width: 60, colorHex: "#FF0000"))
        #expect(abs(blocks[1].x - 180) < 1e-6 && abs(blocks[1].width - 10) < 1e-6)
    }

    @Test func clipsToTheDaySkipsAllDayAndOtherDays() {
        let blocks = DayStripLayout.blocks([event("late", from: 23, to: 26), event("early", from: -2, to: 1),
                                            event("all", from: 0, to: 24, allDay: true), event("tomorrow", from: 30, to: 31)],
                                           day: now, calendar: utc, width: 240)
        #expect(blocks.map(\.id) == ["late", "early"])
        #expect(abs(blocks[0].x - 230) < 1e-6 && abs(blocks[0].width - 10) < 1e-6)
        #expect(blocks[1].x == 0 && abs(blocks[1].width - 10) < 1e-6)
    }

    @Test func tinyEventsKeepAMinimumWidthAndTheNowLine() {
        let blocks = DayStripLayout.blocks([event("blip", from: 12, to: 12.01)], day: now, calendar: utc, width: 240)
        #expect(blocks[0].width == DayStripLayout.minimumBlockWidth)
        #expect(DayStripLayout.nowX(now, calendar: utc, width: 240) == 100)
    }

    @Test func calendarColourHex() {
        #expect(CalendarColor.hex(from: CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)) == "#FF8000")
        #expect(CalendarColor.rgb("#FF8000")?.red == 1)
        #expect(CalendarColor.rgb("nope") == nil)
        #expect(CalendarColor.rgb(nil) == nil)
    }
}

@Suite struct RecentDurationsTests {
    @Test func keepsSixCustomLengthsNewestFirst() {
        var list: [Double] = []
        for seconds in [120.0, 420, 600, 900, 1200, 2400, 3000, 5400] { list = RecentDurations.adding(seconds, to: list) }
        // 600 (10 min) and 900 (15 min) are presets and are not remembered.
        #expect(list == [5400, 3000, 2400, 1200, 420, 120])
        list = RecentDurations.adding(420, to: list)
        #expect(list == [420, 5400, 3000, 2400, 1200, 120])
        list = RecentDurations.adding(90, to: list)
        #expect(list.count == 6 && list.first == 90)
        #expect(RecentDurations.adding(0, to: list) == list)
    }
}
