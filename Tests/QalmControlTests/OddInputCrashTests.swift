import Foundation
import Testing
@testable import QalmControl

/// `nan`, `inf` and huge numbers typed into the command bar must give no row (or a clamped
/// one), never a crash.
struct OddDurationTests {
    @Test(arguments: ["nan", "inf", "-inf", "infinity", "1e20", "1e400", "0.0001", "", "0.001s", "10081",
                      "99999999999999999999999999h", "169h"])
    func notDurations(_ text: String) {
        #expect(DurationParser.seconds(text) == nil, "\(text)")
    }

    @Test func aNumberTooBigForADoubleIsNotADuration() {
        let digits = String(repeating: "9", count: 400)
        #expect(DurationParser.seconds(digits) == nil)
        #expect(DurationParser.seconds(digits + "h") == nil)
    }

    @Test func theLongestHoldIsSevenDays() {
        let week: TimeInterval = 604_800   // typed: a bare Int literal made the Optional<Double> comparison fail
        #expect(DurationParser.seconds("168h") == week)
        #expect(DurationParser.seconds("10080") == week)
        #expect(DurationParser.maxSeconds == week)
        #expect(DurationParser.seconds("1s") == 1)
    }

    @Test func describeNeverTraps() {
        for value in [Double.nan, .infinity, -.infinity, 1e20, -1e20, .greatestFiniteMagnitude, 0] {
            #expect(!DurationParser.describe(value).isEmpty)
        }
        #expect(DurationParser.describe(.nan) == "0 seconds")
        #expect(DurationParser.describe(.infinity) == "0 seconds")
        #expect(DurationParser.describe(1e20) == DurationParser.describe(DurationParser.maxSeconds))
    }

    @Test func parsingOddCommandsGivesNothingNotACrash() {
        for text in ["nan", "inf", "for inf", "1e20", "for 1e400"] {
            #expect(AwakeCommand.parse(arguments: text) == nil, "\(text)")
        }
    }

    @Test func theCountdownRangeIsNeverInverted() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(KeepAwakeModule.countdown(until: now, now: now) == now...now)
        #expect(KeepAwakeModule.countdown(until: now.addingTimeInterval(-5), now: now) == now...now)
        let end = now.addingTimeInterval(60)
        #expect(KeepAwakeModule.countdown(until: end, now: now) == now...end)
    }
}

@MainActor struct FarFutureKeepAwakeTests {
    @Test func remainingTextNeverTrapsOnAFarFutureEnd() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        for until in [Date.distantFuture, now.addingTimeInterval(1e300), now.addingTimeInterval(.infinity)] {
            #expect(!KeepAwakeDurations.remainingText(until: until, now: now).isEmpty)
        }
    }

    @Test(arguments: ["awake 200h", "awake 10081", "awake for 169h", "awake display 169h"])
    func aTooLongHoldShowsAHint(_ query: String) async throws {
        let h = ControlHarness()
        let items = await rows(h.provider("control.awake"), query)
        #expect(try #require(items.first).title == "Keep awake goes up to 7 days")
    }

    @Test func nonsenseStillShowsNothing() async {
        let h = ControlHarness()
        #expect(await rows(h.provider("control.awake"), "awake banana").isEmpty)
        #expect(await rows(h.provider("control.awake"), "awake nan").isEmpty)
        #expect(await rows(h.provider("control.awake"), "awake 8d").isEmpty)
    }

    @Test func theEndLabelNamesTheDayBeyondTomorrow() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let us = Locale(identifier: "en_US")
        let now = Date(timeIntervalSinceReferenceDate: 12 * 3600)   // Mon 1 Jan 2001, noon UTC
        func word(_ hours: Double) -> String {
            ControlPanelModel.dayWord(now.addingTimeInterval(hours * 3600), now: now, calendar: calendar, locale: us)
        }
        #expect(word(2) == "")
        #expect(word(24) == " tomorrow")
        #expect(word(72) == " Thu")
        #expect(word(10 * 24) == " Jan 11")
    }
}

@MainActor struct OddVolumeInputTests {
    @Test(arguments: ["nan", "inf", "-inf", "1e400", "NaN%", "infinity"])
    func volumeRowIsAbsent(_ argument: String) async {
        let h = ControlHarness()
        #expect(await rows(h.provider("control.audio"), "volume \(argument)").isEmpty, "\(argument)")
    }

    @Test func hugeAndTinyNumbersClamp() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.audio")
        #expect(try #require(await rows(provider, "volume 1e20").first).title == "Set volume to 100%")
        #expect(try #require(await rows(provider, "volume -1e20").first).title == "Set volume to 0%")
    }
}
