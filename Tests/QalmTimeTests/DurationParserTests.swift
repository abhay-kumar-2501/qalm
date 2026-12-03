import Foundation
import Testing
@testable import QalmTime

@Suite struct DurationParserTests {
    private func spec(_ text: String) -> TimerSpec? {
        if case .success(let spec) = DurationParser.parse(text) { return spec }
        return nil
    }

    private func error(_ text: String) -> DurationError? {
        if case .failure(let error) = DurationParser.parse(text) { return error }
        return nil
    }

    @Test(arguments: [
        ("5m", 300.0), ("5m tea", 300), ("25:00", 1500), ("1h30m", 5400), ("10s test", 10), ("90", 5400),
        ("1:30:00", 5400), ("5", 300), ("45s", 45), ("2h", 7200), ("1h 30m", 5400), ("5 min", 300),
        ("5 minutes", 300), ("1.5h", 5400), ("0.5m", 30), ("90s", 90), ("1:05", 65), ("90:00", 5400),
        ("24h", 86400), ("24:00:00", 86400), ("1h30", 5400), ("5m30", 330), ("10 sec", 10), ("3 hours", 10800),
        ("5M", 300), ("1H30M", 5400),
    ])
    func parsesDurations(text: String, seconds: Double) {
        #expect(spec(text)?.seconds == seconds)
    }

    @Test func colonPairIsMinutesAndSecondsLikeClockAndSiri() {
        #expect(spec("1:30")?.seconds == 90)
        #expect(spec("0:45")?.seconds == 45)
        #expect(spec("1:30:00")?.seconds == 5400)
        #expect(DurationError.unrecognised.message.contains("1:30 (min:sec)"))
    }

    @Test func commaAndLocaleDecimals() {
        #expect(spec("1,5h")?.seconds == 5400)
        #expect(spec("1.5h")?.seconds == 5400)
        #expect(spec("0,5m tea")?.seconds == 30)
        #expect(spec("0,5m tea")?.name == "tea")
        if let mark = Locale.current.decimalSeparator {
            #expect(spec("2\(mark)5m")?.seconds == 150)
        }
    }

    @Test func extractsNames() {
        #expect(spec("5m tea")?.name == "tea")
        #expect(spec("25:00 deep work block")?.name == "deep work block")
        #expect(spec("10s test")?.name == "test")
        #expect(spec("90 laundry")?.name == "laundry")
        #expect(spec("5m")?.name == nil)
        #expect(spec("5m    ")?.name == nil)
    }

    @Test func nameMayStartWithADigitOrALetterThatLooksLikeAUnit() {
        #expect(spec("5m 2 cups")?.name == "2 cups")
        #expect(spec("5m 2 cups")?.seconds == 300)
        #expect(spec("5 meeting")?.seconds == 300)
        #expect(spec("5 meeting")?.name == "meeting")
        #expect(spec("1h 30m pasta")?.name == "pasta")
    }

    @Test func longNamesAreCut() {
        let name = String(repeating: "x", count: 200)
        #expect(spec("5m \(name)")?.name?.count == DurationParser.maxNameLength)
    }

    @Test func rejectsZeroAndNegative() {
        #expect(error("0") == .notPositive)
        #expect(error("0m") == .notPositive)
        #expect(error("0:00") == .notPositive)
        #expect(error("0s tea") == .notPositive)
        #expect(error("-5m") == .notPositive)
        #expect(error("-1") == .notPositive)
    }

    @Test func rejectsOverTwentyFourHours() {
        #expect(error("25h") == .tooLong)
        #expect(error("1441") == .tooLong)
        #expect(error("24:00:01") == .tooLong)
        #expect(error("86401s") == .tooLong)
        #expect(spec("24h")?.seconds == 86400)
    }

    @Test func rejectsGarbage() {
        #expect(error("") == .empty)
        #expect(error("   ") == .empty)
        #expect(error("tea") == .unrecognised)
        #expect(error("tea 5m") == .unrecognised)
        #expect(error("5:75") == .unrecognised)
        #expect(error("1:75:00") == .unrecognised)
        #expect(error("5:") == .unrecognised)
        #expect(error(":30") == .unrecognised)
        #expect(error("5:00pm") == .unrecognised)
        #expect(error("1:2:3:4") == .unrecognised)
        #expect(error("m5") == .unrecognised)
    }

    @Test func wholeStringVariantRefusesTrailingText() {
        #expect(DurationParser.parseDuration("5m") == .success(300))
        #expect(DurationParser.parseDuration("5m tea") == .failure(.unrecognised))
        #expect(DurationParser.parseDuration("0") == .failure(.notPositive))
    }

    @Test func validatesSeconds() {
        #expect(DurationParser.validate(seconds: 1) == nil)
        #expect(DurationParser.validate(seconds: 0) == .notPositive)
        #expect(DurationParser.validate(seconds: -3) == .notPositive)
        #expect(DurationParser.validate(seconds: .nan) == .notPositive)
        #expect(DurationParser.validate(seconds: 86400) == nil)
        #expect(DurationParser.validate(seconds: 86400.5) == .tooLong)
    }

    @Test func formatsClockText() {
        #expect(DurationFormat.clock(300) == "5:00")
        #expect(DurationFormat.clock(5400) == "1:30:00")
        #expect(DurationFormat.clock(0) == "0:00")
        #expect(DurationFormat.clock(0.2) == "0:01")
        #expect(DurationFormat.clock(59.4) == "1:00")
        #expect(DurationFormat.clock(-4) == "0:00")
        #expect(DurationFormat.clock(3599) == "59:59")
    }
}
