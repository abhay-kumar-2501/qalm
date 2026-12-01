import Foundation
import Testing
@testable import QalmTime

@Suite struct TimerBookLapTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func lapsRecordCumulativeElapsedWhileRunning() {
        var book = TimerBook()
        let ok1 = book.lapStopwatch(now: t0)
        #expect(!ok1)
        book.startStopwatch(now: t0)
        let ok2 = book.lapStopwatch(now: t0.addingTimeInterval(62.5))
        #expect(ok2)
        let ok3 = book.lapStopwatch(now: t0.addingTimeInterval(120))
        #expect(ok3)
        #expect(book.stopwatch?.laps == [62.5, 120])
        #expect(book.stopwatch?.currentLapStart == t0.addingTimeInterval(120))
        book.pauseStopwatch(now: t0.addingTimeInterval(130))
        let ok4 = book.lapStopwatch(now: t0.addingTimeInterval(140))
        #expect(!ok4)
        // Laps survive pause and resume; the current lap start shifts with `started`.
        book.resumeStopwatch(now: t0.addingTimeInterval(200))
        #expect(book.stopwatch?.laps == [62.5, 120])
        #expect(book.stopwatch?.currentLapStart == t0.addingTimeInterval(190))
        book.resetStopwatch()
        book.startStopwatch(now: t0)
        #expect(book.stopwatch?.laps == [])
    }

    @Test func atMostNinetyNineLaps() {
        var book = TimerBook()
        book.startStopwatch(now: t0)
        for i in 1...120 { book.lapStopwatch(now: t0.addingTimeInterval(Double(i))) }
        #expect(book.stopwatch?.laps.count == Stopwatch.maxLaps)
    }

    @Test func aStoredBookWithoutLapsStillLoads() throws {
        let json = #"{"timers":[],"stopwatch":{"started":800000000,"pausedElapsed":12.5}}"#
        let book = try JSONDecoder().decode(TimerBook.self, from: Data(json.utf8))
        #expect(book.stopwatch?.laps == [])
        #expect(book.stopwatch?.pausedElapsed == 12.5)
        #expect(book.stopwatch?.started == Date(timeIntervalSinceReferenceDate: 800_000_000))
    }

    @Test func lapsRoundTrip() throws {
        var book = TimerBook()
        book.startStopwatch(now: t0)
        book.lapStopwatch(now: t0.addingTimeInterval(3))
        let data = try JSONEncoder().encode(book)
        #expect(try JSONDecoder().decode(TimerBook.self, from: data) == book)
    }
}
