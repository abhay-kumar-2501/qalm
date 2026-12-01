import Foundation
import Testing
@testable import QalmTime

@Suite struct TimerBookTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func startsATimerWithAnAbsoluteEnd() throws {
        var book = TimerBook()
        let r1 = book.start(name: "tea", seconds: 300, now: t0)
        let timer = try #require(r1)
        #expect(timer.end == t0.addingTimeInterval(300))
        #expect(timer.total == 300)
        #expect(timer.name == "tea")
        #expect(timer.displayName == "tea")
        #expect(book.timers == [timer])
        #expect(book.nextDeadline == timer.end)
    }

    @Test func unnamedTimerIsCalledTimer() throws {
        var book = TimerBook()
        let r2 = book.start(name: nil, seconds: 10, now: t0)
        let timer = try #require(r2)
        #expect(timer.displayName == "Timer")
    }

    @Test func refusesASixthTimerAndBadLengths() {
        var book = TimerBook()
        for i in 0..<5 {
            let started = book.start(name: "t\(i)", seconds: 60, now: t0)
            #expect(started != nil)
        }
        #expect(book.isFull)
        let r3 = (book.start(name: "sixth", seconds: 60, now: t0) == nil)
        #expect(r3)
        #expect(book.timers.count == 5)
        var other = TimerBook()
        let r4 = (other.start(name: nil, seconds: 0, now: t0) == nil)
        #expect(r4)
        let r5 = (other.start(name: nil, seconds: -5, now: t0) == nil)
        #expect(r5)
        let r6 = (other.start(name: nil, seconds: .infinity, now: t0) == nil)
        #expect(r6)
    }

    @Test func idsAreUnique() {
        var book = TimerBook()
        for _ in 0..<5 { book.start(name: nil, seconds: 60, now: t0) }
        #expect(Set(book.timers.map(\.id)).count == 5)
    }

    @Test func pauseKeepsTheRemainingTimeAndResumeMovesTheEnd() throws {
        var book = TimerBook()
        let r7 = book.start(name: nil, seconds: 300, now: t0)
        let id = try #require(r7).id
        let r8 = (book.pause(id, now: t0.addingTimeInterval(100)))
        #expect(r8)
        #expect(book.timer(id)?.pausedRemaining == 200)
        #expect(book.timer(id)?.isPaused == true)
        let r9 = (!book.pause(id, now: t0.addingTimeInterval(110)))
        #expect(r9)
        #expect(book.nextDeadline == nil)
        #expect(book.due(at: t0.addingTimeInterval(10_000)).isEmpty)
        let later = t0.addingTimeInterval(1000)
        let r10 = (book.resume(id, now: later))
        #expect(r10)
        #expect(book.timer(id)?.end == later.addingTimeInterval(200))
        #expect(book.timer(id)?.isPaused == false)
        let r11 = (!book.resume(id, now: later))
        #expect(r11)
    }

    @Test func addMinuteExtendsRunningAndPausedTimers() throws {
        var book = TimerBook()
        let r12 = book.start(name: nil, seconds: 300, now: t0)
        let running = try #require(r12).id
        let r13 = book.start(name: nil, seconds: 120, now: t0)
        let paused = try #require(r13).id
        book.pause(paused, now: t0.addingTimeInterval(20))
        let r14 = (book.addMinute(running, now: t0))
        #expect(r14)
        let r15 = (book.addMinute(paused, now: t0))
        #expect(r15)
        #expect(book.timer(running)?.end == t0.addingTimeInterval(360))
        #expect(book.timer(running)?.total == 360)
        #expect(book.timer(paused)?.pausedRemaining == 160)
        #expect(book.timer(paused)?.total == 180)
        let r16 = (!book.addMinute("nope", now: t0))
        #expect(r16)
    }

    @Test func cancelAndCancelAll() throws {
        var book = TimerBook()
        let r17 = book.start(name: "a", seconds: 60, now: t0)
        let a = try #require(r17).id
        book.start(name: "b", seconds: 60, now: t0)
        book.start(name: "c", seconds: 60, now: t0)
        let r18 = (book.cancel(a))
        #expect(r18)
        let r19 = (!book.cancel(a))
        #expect(r19)
        #expect(book.timers.count == 2)
        let r20 = (book.cancelAll() == 2)
        #expect(r20)
        #expect(book.timers.isEmpty)
        let r21 = (book.cancelAll() == 0)
        #expect(r21)
    }

    @Test func restartResetsToTheFullLengthAndRuns() throws {
        var book = TimerBook()
        let r22 = book.start(name: nil, seconds: 300, now: t0)
        let id = try #require(r22).id
        book.pause(id, now: t0.addingTimeInterval(250))
        let later = t0.addingTimeInterval(400)
        let r23 = (book.restart(id, now: later))
        #expect(r23)
        #expect(book.timer(id)?.end == later.addingTimeInterval(300))
        #expect(book.timer(id)?.isPaused == false)
        let r24 = (!book.restart("nope", now: later))
        #expect(r24)
    }

    @Test func nextDeadlineIsTheNearestRunningEnd() throws {
        var book = TimerBook()
        book.start(name: "long", seconds: 600, now: t0)
        let r25 = book.start(name: "short", seconds: 60, now: t0)
        let short = try #require(r25).id
        #expect(book.nextDeadline == t0.addingTimeInterval(60))
        book.pause(short, now: t0)
        #expect(book.nextDeadline == t0.addingTimeInterval(600))
    }

    @Test func dueIncludesTheBoundaryAndPopDueRemovesOnce() {
        var book = TimerBook()
        book.start(name: "b", seconds: 120, now: t0, id: "b")
        book.start(name: "a", seconds: 60, now: t0, id: "a")
        book.start(name: "c", seconds: 600, now: t0, id: "c")
        #expect(book.due(at: t0.addingTimeInterval(59.9)).isEmpty)
        #expect(book.due(at: t0.addingTimeInterval(60)).map(\.id) == ["a"])
        #expect(book.due(at: t0.addingTimeInterval(500)).map(\.id) == ["a", "b"])
        let popped = book.popDue(at: t0.addingTimeInterval(500))
        #expect(popped.map(\.id) == ["a", "b"])
        #expect(book.timers.map(\.id) == ["c"])
        let r26 = (book.popDue(at: t0.addingTimeInterval(500)).isEmpty)
        #expect(r26)
    }

    @Test func remainingAndFraction() throws {
        var book = TimerBook()
        let r27 = book.start(name: nil, seconds: 200, now: t0)
        let id = try #require(r27).id
        let timer = try #require(book.timer(id))
        #expect(timer.remaining(at: t0.addingTimeInterval(50)) == 150)
        #expect(timer.fractionLeft(at: t0.addingTimeInterval(50)) == 0.75)
        #expect(timer.remaining(at: t0.addingTimeInterval(500)) == 0)
        #expect(timer.fractionLeft(at: t0.addingTimeInterval(500)) == 0)
        #expect(timer.fractionLeft(at: t0.addingTimeInterval(-50)) == 1)
    }

    // MARK: Stopwatch

    @Test func stopwatchRunsPausesAndResumesWithoutLosingTime() throws {
        var book = TimerBook()
        book.startStopwatch(now: t0)
        #expect(book.stopwatch?.elapsed(at: t0.addingTimeInterval(30)) == 30)
        let r28 = (book.pauseStopwatch(now: t0.addingTimeInterval(30)))
        #expect(r28)
        let r29 = (!book.pauseStopwatch(now: t0.addingTimeInterval(40)))
        #expect(r29)
        #expect(book.stopwatch?.elapsed(at: t0.addingTimeInterval(500)) == 30)
        let resumeAt = t0.addingTimeInterval(500)
        let r30 = (book.resumeStopwatch(now: resumeAt))
        #expect(r30)
        let r31 = (!book.resumeStopwatch(now: resumeAt))
        #expect(r31)
        let sw = try #require(book.stopwatch)
        #expect(sw.started == resumeAt.addingTimeInterval(-30))
        #expect(sw.elapsed(at: resumeAt.addingTimeInterval(10)) == 40)
    }

    @Test func stopwatchReset() {
        var book = TimerBook()
        let r32 = (!book.resetStopwatch())
        #expect(r32)
        book.startStopwatch(now: t0)
        let r33 = (book.resetStopwatch())
        #expect(r33)
        #expect(book.stopwatch == nil)
    }

    // MARK: Persistence

    @Test func roundTripsThroughJSON() throws {
        var book = TimerBook()
        book.start(name: "tea", seconds: 300, now: t0, id: "a")
        let r34 = book.start(name: nil, seconds: 90, now: t0, id: "b")
        let paused = try #require(r34).id
        book.pause(paused, now: t0.addingTimeInterval(30))
        book.startStopwatch(now: t0)
        book.pauseStopwatch(now: t0.addingTimeInterval(5))
        book.startPomodoro(config: .standard, now: t0)
        let data = try JSONEncoder().encode(book)
        let back = try JSONDecoder().decode(TimerBook.self, from: data)
        #expect(back == book)
    }

    @Test func decodesABookWithoutOptionalFields() throws {
        let json = #"{"timers":[]}"#
        let book = try JSONDecoder().decode(TimerBook.self, from: Data(json.utf8))
        #expect(book.isEmpty)
        #expect(book.stopwatch == nil)
        #expect(book.pomodoro == nil)
    }

    @Test func nextDeadlineIncludingPomodoro() {
        var book = TimerBook()
        #expect(book.nextDeadlineIncludingPomodoro == nil)
        book.start(name: nil, seconds: 3600, now: t0)
        book.startPomodoro(config: .standard, now: t0)
        #expect(book.nextDeadlineIncludingPomodoro == t0.addingTimeInterval(1500))
    }
}
