import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

/// Tuesday 1 Dec 2026, 10:00 UTC.
private let fixedNow = Date(timeIntervalSince1970: 1_796_119_200)
private let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

private func answer(_ text: String) -> DateMathAnswer? {
    DateMathParser.parse(text).flatMap { DateMathAnswers.answer(for: $0, now: fixedNow, calendar: utcCalendar) }
}

struct DateMathParserTests {
    @Test func grammar() {
        #expect(DateMathParser.parse("days until 25 dec") == .daysUntil(.day(day: 25, month: 12, year: nil)))
        #expect(DateMathParser.parse("Days till Dec 25 2027") == .daysUntil(.day(day: 25, month: 12, year: 2027)))
        #expect(DateMathParser.parse("days since 2026-01-01") == .daysSince(.day(day: 1, month: 1, year: 2026)))
        #expect(DateMathParser.parse("today + 3 weeks") == .offset(.today, amount: 3, unit: .week))
        #expect(DateMathParser.parse("today+3 weeks") == .offset(.today, amount: 3, unit: .week))
        #expect(DateMathParser.parse("tomorrow - 1 day") == .offset(.tomorrow, amount: -1, unit: .day))
        #expect(DateMathParser.parse("today-10 days") == .offset(.today, amount: -10, unit: .day))
        #expect(DateMathParser.parse("2027-12-25 - 10 days") == .offset(.day(day: 25, month: 12, year: 2027), amount: -10, unit: .day))
        #expect(DateMathParser.parse("25th december 2027 + 2 months") == .offset(.day(day: 25, month: 12, year: 2027), amount: 2, unit: .month))
        #expect(DateMathParser.parse("weekday 25 dec") == .weekday(.day(day: 25, month: 12, year: nil)))
        #expect(DateMathParser.parse("weekday of sept 3") == .weekday(.day(day: 3, month: 9, year: nil)))
        #expect(DateMathParser.parse("week number") == .weekNumber(.today))
        #expect(DateMathParser.parse("week number 2027-01-01") == .weekNumber(.day(day: 1, month: 1, year: 2027)))
        #expect(DateMathParser.parse("yesterday + 1 year") == .offset(.yesterday, amount: 1, unit: .year))
    }

    @Test(arguments: [
        "days until", "days until narnia", "today + three days", "31 feb + 1 day", "weekday", "today plus 3 days",
        "2+2", "3 days in weeks", "days until 30 feb 2027", "days until 29 feb 2027", "today + 3", "+ 3 days",
        "week", "week numbers", "days until 25 dec 27", "today + 3 fortnights", "12 km in mi", "safari",
        "days until 2027-13-01", "weekday 32 jan",
    ])
    func rejects(text: String) {
        #expect(DateMathParser.parse(text) == nil, "\(text)")
    }
}

struct DateMathAnswerTests {
    @Test func daysUntil() throws {
        let result = try #require(answer("days until 25 dec"))
        #expect(result.card.leftValue == "25 Dec 2026")
        #expect(result.card.leftCaption == "Friday")
        #expect(result.card.rightValue == "24 days")
        #expect(result.card.rightCaption == "Until then")
        #expect(result.card.footnotes == ["3 weeks 3 days", "Today is Tue 1 Dec 2026"])
        #expect(result.card.alternates.prefix(3) == [
            CommandFact("ISO date", "2026-12-25"), CommandFact("Weekday", "Friday"), CommandFact("Week number", "52"),
        ])
        #expect(result.title == "24 days")
    }

    @Test func yearlessDatesLeanTheRightWay() throws {
        #expect(answer("days until 1 jan")?.card.rightValue == "31 days")          // next year
        #expect(answer("days until 1 jan")?.card.leftValue == "1 Jan 2027")
        #expect(answer("days since 25 dec")?.card.rightValue == "341 days")       // last year
        #expect(answer("days since 2026-01-01")?.card.rightValue == "334 days")
        #expect(answer("days until today")?.card.rightValue == "0 days")
        #expect(answer("days until tomorrow")?.card.rightValue == "1 day")
        #expect(answer("days until 29 feb")?.card.leftValue == "29 Feb 2028")
        #expect(answer("days until 29 feb")?.card.rightValue == "455 days")
        #expect(answer("days until 2026-11-01")?.card.rightValue == "-30 days")
    }

    @Test func offsets() {
        #expect(answer("today + 3 weeks")?.card.rightValue == "22 Dec 2026")
        #expect(answer("today + 3 weeks")?.card.rightCaption == "Tuesday")
        #expect(answer("today + 3 weeks")?.card.leftValue == "1 Dec 2026 + 3 weeks")
        #expect(answer("dec 25 2027 - 10 days")?.card.rightValue == "15 Dec 2027")
        #expect(answer("tomorrow+1 day")?.card.rightValue == "3 Dec 2026")
        #expect(answer("2026-01-31 + 1 month")?.card.rightValue == "28 Feb 2026")
        #expect(answer("today - 1 year")?.card.rightValue == "1 Dec 2025")
        #expect(answer("today + 3 weeks")?.card.footnotes == ["In 21 days"])
    }

    @Test func weekdaysAndWeekNumbers() {
        #expect(answer("weekday 25 dec")?.card.rightValue == "Friday")
        #expect(answer("weekday of 2027-01-01")?.card.rightValue == "Friday")
        #expect(answer("week number")?.card.rightValue == "Week 49")
        #expect(answer("week number")?.card.rightCaption == "ISO 8601 week")
        #expect(answer("week number 2027-01-01")?.card.rightValue == "Week 53")
    }

    @Test func textHelpers() {
        #expect(DateMathAnswers.weeksText(24) == "3 weeks 3 days")
        #expect(DateMathAnswers.weeksText(7) == "1 week")
        #expect(DateMathAnswers.weeksText(-15) == "-2 weeks 1 day")
        #expect(DateMathAnswers.daysText(-1) == "-1 day")
    }
}

@MainActor struct DateMathProviderTests {
    @Test func returnCopiesTheAnswer() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let provider = DateMathProvider(pasteboardGuard: PasteboardGuard(), pasteboardName: name,
                                        now: { fixedNow }, calendar: { utcCalendar })
        let item = try #require(await collect(provider, "days until 25 dec").first?.first)
        #expect(item.id == "launcher.dates:result")
        #expect(item.resolvedGroup == .answers)
        #expect(item.preview?.answer?.rightValue == "24 days")
        #expect(isDismiss(await item.action(command("days until 25 dec"))))
        #expect(NSPasteboard(name: name).string(forType: .string) == "24 days")
        #expect(await collect(provider, "safari").isEmpty)
        #expect(await collect(provider, "=days until 25 dec").isEmpty)
    }
}
