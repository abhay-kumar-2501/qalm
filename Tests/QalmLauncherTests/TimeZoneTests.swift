import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

/// Tuesday 1 Dec 2026, 10:00 UTC. London is on GMT (UTC+0), Tokyo 19:00 the same day.
private let fixedNow = Date(timeIntervalSince1970: 1_796_119_200)
private let london = TimeZone(identifier: "Europe/London")!
private let index = TimePlaceIndex()

private func answers(_ text: String, local: TimeZone = london) -> [TimeZoneAnswer] {
    guard let query = TimeZoneParser.parse(text, index: index) else { return [] }
    return TimeZoneAnswers.answers(for: query, now: fixedNow, local: local)
}

struct TimeZoneParserTests {
    @Test func fixtureClock() {
        #expect(ISO8601DateFormatter().string(from: fixedNow) == "2026-12-01T10:00:00Z")
    }

    @Test(arguments: [
        ("3pm", TimeZoneQuery.Time.clock(hour: 15, minute: 0), 1),
        ("3 pm", .clock(hour: 15, minute: 0), 2),
        ("3:30 pm", .clock(hour: 15, minute: 30), 2),
        ("3:30pm", .clock(hour: 15, minute: 30), 1),
        ("12am", .clock(hour: 0, minute: 0), 1),
        ("12pm", .clock(hour: 12, minute: 0), 1),
        ("15:30", .clock(hour: 15, minute: 30), 1),
        ("0:05", .clock(hour: 0, minute: 5), 1),
        ("noon", .clock(hour: 12, minute: 0), 1),
        ("midnight", .clock(hour: 0, minute: 0), 1),
        ("now", .now, 1),
    ])
    func times(text: String, time: TimeZoneQuery.Time, used: Int) throws {
        let parsed = try #require(TimeZoneParser.parseTime(TimeZoneParser.tokenize(text + " tokyo")))
        #expect(parsed.0 == time)
        #expect(parsed.1 == used)
    }

    @Test(arguments: ["3", "13pm", "0am", "25:00", "3:7pm", "3:60", "pm", "tokyo", "1:2:3"])
    func notTimes(text: String) {
        #expect(TimeZoneParser.parseTime(TimeZoneParser.tokenize(text + " tokyo")) == nil)
    }

    @Test func everyGrammarForm() throws {
        let tokyo = index.lookup("tokyo")
        #expect(tokyo.first?.identifier == "Asia/Tokyo")
        #expect(TimeZoneParser.parse("time in tokyo", index: index) == TimeZoneQuery(time: .now, from: nil, to: tokyo))
        #expect(TimeZoneParser.parse("Tokyo time", index: index) == TimeZoneQuery(time: .now, from: nil, to: tokyo))
        #expect(TimeZoneParser.parse("3pm tokyo", index: index) == TimeZoneQuery(time: .clock(hour: 15, minute: 0), from: tokyo, to: nil))
        let newYork = index.lookup("new york")
        #expect(TimeZoneParser.parse("3pm tokyo in new york", index: index)
                == TimeZoneQuery(time: .clock(hour: 15, minute: 0), from: tokyo, to: newYork))
        #expect(TimeZoneParser.parse("3pm tokyo to new york", index: index)?.to == newYork)
        #expect(TimeZoneParser.parse("3:30 pm in tokyo", index: index)
                == TimeZoneQuery(time: .clock(hour: 15, minute: 30), from: nil, to: tokyo))
        #expect(TimeZoneParser.parse("now in tokyo", index: index) == TimeZoneQuery(time: .now, from: nil, to: tokyo))
    }

    @Test func placesFromCitiesAbbreviationsAndAliases() {
        #expect(index.lookup("buenos aires").first?.identifier == "America/Argentina/Buenos_Aires")
        #expect(index.lookup("New  York").first?.name == "New York")
        #expect(index.lookup("JST").first?.identifier == "Asia/Tokyo")
        #expect(index.lookup("pst").first?.identifier == "America/Los_Angeles")
        #expect(index.lookup("utc").first?.identifier == "UTC")
        #expect(index.lookup("sf").first?.name == "San Francisco")
        #expect(index.lookup("nyc").first?.identifier == "America/New_York")
        #expect(index.lookup("uk").first?.identifier == "Europe/London")
        #expect(index.lookup("india").first?.name == "India")
        #expect(index.lookup("bay area").first?.identifier == "America/Los_Angeles")
        #expect(index.lookup("narnia").isEmpty)
        #expect(TimePlaceIndex.aliases.count >= 40)
        #expect(index.maxWords >= 3)
    }

    @Test(arguments: [
        "3 tokyo", "3pm", "time in", "time", "tokyo", "3pm tokyo foo", "time in narnia", "25:00 tokyo",
        "13pm tokyo", "3pm tokyo in", "foo time", "12 km in mi", "2+2", "3pm in", "in tokyo", "safari",
        "time in tokyo please", "3pm tokyo in narnia",
    ])
    func partialParsesYieldNothing(text: String) {
        #expect(TimeZoneParser.parse(text, index: index) == nil, "\(text)")
    }

    @Test func longInputIsRejectedCheaply() {
        #expect(TimeZoneParser.parse("3pm " + String(repeating: "a", count: 100), index: index) == nil)
        #expect(!TimeZoneParser.couldBeTimeQuery(["safari", "notes"]))
        #expect(TimeZoneParser.couldBeTimeQuery(["3pm", "tokyo"]))
        #expect(TimeZoneParser.couldBeTimeQuery(["tokyo", "time"]))
    }
}

struct TimeZoneAnswerTests {
    @Test func clockFollowsTheLocale() throws {
        let query = try #require(TimeZoneParser.parse("3pm tokyo", index: index))
        let de = try #require(TimeZoneAnswers.answers(for: query, now: fixedNow, local: london,
                                                      locale: Locale(identifier: "de_DE")).first)
        #expect(de.card.leftValue == "15:00")
        #expect(de.card.rightValue == "06:00")
        #expect(de.title == "06:00 London")
        #expect(de.card.alternates.first == CommandFact("12-hour", "6:00 am"))
        let us = try #require(TimeZoneAnswers.answers(for: query, now: fixedNow, local: london,
                                                      locale: Locale(identifier: "en_US")).first)
        #expect(us.card.rightValue == "6:00 am")
        #expect(us.card.alternates.first == CommandFact("24-hour", "06:00"))
    }

    @Test func threePmTokyoInLondon() throws {
        let answer = try #require(answers("3pm tokyo").first)
        #expect(answer.card.leftValue == "3:00 pm")
        #expect(answer.card.leftCaption == "Tokyo · JST")
        #expect(answer.card.rightValue == "6:00 am")
        #expect(answer.card.rightCaption == "London · GMT · same day")
        #expect(answer.card.footnotes == ["Tokyo UTC+9", "London UTC+0"])
        #expect(answer.card.alternates == [
            CommandFact("24-hour", "06:00"),
            CommandFact("ISO 8601", "2026-12-01T06:00:00Z"),
            CommandFact("Both times", "Tue 3:00 pm JST / 6:00 am GMT"),
        ])
        #expect(answer.title == "6:00 am London")
        #expect(answer.copyText == "6:00 am")
    }

    @Test func timeInAPlace() throws {
        let card = try #require(answers("time in tokyo").first?.card)
        #expect(card.leftValue == "10:00 am")
        #expect(card.leftCaption == "London · GMT")
        #expect(card.rightValue == "7:00 pm")
        #expect(card.rightCaption == "Tokyo · JST · same day")
        #expect(answers("tokyo time").first?.card == card)
    }

    @Test func dayOffsets() throws {
        #expect(answers("11pm london in tokyo").first?.card.rightValue == "8:00 am")
        #expect(answers("11pm london in tokyo").first?.card.rightCaption == "Tokyo · JST · tomorrow")
        let back = try #require(answers("9am tokyo to new york").first?.card)
        #expect(back.rightValue == "7:00 pm")
        #expect(back.rightCaption == "New York · EST · yesterday")
        #expect(answers("midnight tokyo").first?.card.rightCaption.hasSuffix("yesterday") == true)
        #expect(answers("midnight tokyo").first?.card.rightValue == "3:00 pm")
    }

    @Test func localTimeConvertedToAPlace() throws {
        let card = try #require(answers("3:30 pm in india").first?.card)
        #expect(card.leftValue == "3:30 pm")
        #expect(card.leftCaption == "London · GMT")
        #expect(card.rightValue == "9:00 pm")
        #expect(card.rightCaption == "India · IST · same day")
        #expect(card.footnotes.last == "India UTC+5:30")
    }

    @Test func aliasesAndAbbreviationsAnswer() {
        #expect(answers("15:30 sf").first?.card.leftCaption == "San Francisco · PST")
        #expect(answers("15:30 sf").first?.card.rightValue == "11:30 pm")
        #expect(answers("noon nyc").first?.card.rightValue == "5:00 pm")
        #expect(answers("3 pm jst").first?.card.leftCaption == "Tokyo · JST")
        #expect(answers("now in tokyo").first?.card.rightValue == "7:00 pm")
    }

    @Test func ambiguousPlacesGiveAtMostThreeCards() {
        let usa = answers("3pm usa")
        #expect(usa.count == 3)
        #expect(usa.map { $0.card.leftCaption.components(separatedBy: " · ")[0] } == ["New York", "Chicago", "Denver"])
        #expect(Set(usa.map(\.key)).count == 3)
        #expect(answers("time in australia").count == 3)
    }

    @Test func otherLocalZones() throws {
        let card = try #require(answers("3pm tokyo", local: TimeZone(identifier: "America/Los_Angeles")!).first?.card)
        #expect(card.rightValue == "10:00 pm")
        #expect(card.rightCaption == "Los Angeles · PST · yesterday")
        #expect(TimeZoneAnswers.localName(TimeZone(identifier: "GMT")!) == "Local")
    }

    @Test func formatting() {
        #expect(TimeZoneAnswers.utcOffset(TimeZone(identifier: "Asia/Kathmandu")!, at: fixedNow) == "UTC+5:45")
        #expect(TimeZoneAnswers.utcOffset(TimeZone(identifier: "America/New_York")!, at: fixedNow) == "UTC-5")
        #expect(TimeZoneAnswers.dayOffsetText(2) == "+2 days")
        #expect(TimeZoneAnswers.abbreviation(TimeZone(identifier: "Europe/Berlin")!, at: fixedNow) == "CET")
        #expect(TimeZoneAnswers.abbreviation(TimeZone(identifier: "Australia/Sydney")!, at: fixedNow) == "AEDT")
        #expect(TimePlaceIndex.cityName("America/Argentina/Buenos_Aires") == "Buenos Aires")
    }
}

@MainActor struct TimeZonesProviderTests {
    private func provider(name: NSPasteboard.Name, paster: ResultPaster? = nil, index: TimePlaceIndex? = nil) -> TimeZonesProvider {
        TimeZonesProvider(pasteboardGuard: PasteboardGuard(), pasteboardName: name, paster: paster,
                          now: { fixedNow }, localZone: { london }, index: index)
    }

    @Test func returnCopiesTheConvertedTime() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let item = try #require(await collect(provider(name: name), "3pm tokyo").first?.first)
        #expect(item.id == "launcher.timezones:Asia/Tokyo>Europe/London")
        #expect(item.resolvedGroup == .answers)
        #expect(item.preview?.answer?.rightValue == "6:00 am")
        #expect(isDismiss(await item.action(command("3pm tokyo"))))
        #expect(NSPasteboard(name: name).string(forType: .string) == "6:00 am")
    }

    @Test func shiftReturnPastesThroughThePaster() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let keys = MockKeystrokes()
        let paster = ResultPaster(keystrokes: keys, pasteboardGuard: PasteboardGuard(), pasteboardName: name, delay: .milliseconds(1))
        let item = try #require(await collect(provider(name: name, paster: paster), "time in tokyo").first?.first)
        #expect(item.secondaryInfo == [ResultPaster.info])
        let host = MockHost()
        #expect(isDismiss(await item.secondary[0].action(command("time in tokyo", host: host))))
        #expect(host.hideCount == 1)
        #expect(keys.posted == [.paste])
        #expect(NSPasteboard(name: name).string(forType: .string) == "7:00 pm")
    }

    @Test func thePlaceTableIsBuiltOnlyForPossibleTimeQueries() async {
        let provider = provider(name: privatePasteboardName())
        for text in ["", "safari", "12 km in mi", "2+2", "notes app"] {
            #expect(await collect(provider, text).isEmpty)
        }
        #expect(!provider.isIndexBuilt)
        #expect(await collect(provider, "3pm narnia").isEmpty)
        #expect(provider.isIndexBuilt)
        provider.drop()
        #expect(!provider.isIndexBuilt)
    }
}
