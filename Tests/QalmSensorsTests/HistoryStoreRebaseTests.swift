import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmSensors

/// CE-3: history keeps correct dates past 49.7 days (the UInt32 millisecond offsets re-base), and
/// a wall clock stepping back starts the history over instead of mixing up its order.
@MainActor @Suite struct HistoryStoreRebaseTests {
    /// A wall clock the test sets.
    final class WallClock: Sendable {
        private let value: Mutex<Date>
        init(_ date: Date) { value = Mutex(date) }
        var date: Date {
            get { value.withLock { $0 } }
            set { value.withLock { $0 = newValue } }
        }
        var closure: @Sendable () -> Date { { [self] in date } }
    }

    let id: MetricID = "cpu.load.total"
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(_ store: HistoryStore, _ value: Double, at date: Date) {
        store.record(.number(id, value, at: date), descriptor: descriptor(id))
    }

    private func close(_ a: Date?, _ b: Date) -> Bool {
        guard let a else { return false }
        return abs(a.timeIntervalSince(b)) < 0.002
    }

    @Test func fiftyDaysInTheDatesAreRight() {
        let clock = WallClock(start)
        let store = HistoryStore(start: start, now: clock.closure)
        let day: TimeInterval = 86_400
        // A sample once a day for 50 days (the store re-bases on the way), then two recent ones.
        for d in 0..<50 { record(store, Double(d), at: start.addingTimeInterval(Double(d) * day)) }
        let late = start.addingTimeInterval(50 * day)
        record(store, 1, at: late.addingTimeInterval(-120))
        record(store, 2, at: late)
        clock.date = late
        let history = store.history(id)
        #expect(history.map(\.value) == [1, 2])
        #expect(close(history.first?.date, late.addingTimeInterval(-120)))
        #expect(close(history.last?.date, late))
    }

    @Test func samplesAcrossTheRebaseKeepTheirDatesAndOrder() {
        let clock = WallClock(start)
        let store = HistoryStore(start: start, now: clock.closure)
        let edge = start.addingTimeInterval(TimeInterval(HistoryStore.rebaseMilliseconds) / 1000)
        let before = edge.addingTimeInterval(-60)
        let after = edge.addingTimeInterval(60)
        record(store, 10, at: before)
        record(store, 20, at: after)
        clock.date = after
        let history = store.history(id)
        #expect(history.map(\.value) == [10, 20])
        #expect(close(history.first?.date, before))
        #expect(close(history.last?.date, after))
        #expect(store.start > start)                    // the origin moved up
    }

    @Test func aClockSteppingBackStartsOver() {
        let clock = WallClock(start)
        let store = HistoryStore(start: start, now: clock.closure)
        let t = start.addingTimeInterval(3_600)
        record(store, 1, at: t)
        let stepped = t.addingTimeInterval(-1_800)      // the clock goes back half an hour
        record(store, 2, at: stepped)
        clock.date = stepped
        let history = store.history(id)
        #expect(history.map(\.value) == [2])
        #expect(close(history.first?.date, stepped))
    }

    @Test func aSlightlyLateReadingIsNotAClockStep() {
        let clock = WallClock(start)
        let store = HistoryStore(start: start, now: clock.closure)
        let t = start.addingTimeInterval(600)
        record(store, 1, at: t)
        record(store, 2, at: t.addingTimeInterval(-3))  // a slow-lane read dated at its start
        clock.date = t
        #expect(store.history(id).map(\.value) == [1, 2])
    }

    @Test func ringRebaseDropsOnlyWhatIsBeforeTheNewOrigin() {
        var ring = HistoryRing(capacity: 4)
        for (i, ms) in [100, 200, 300, 400, 500].enumerated() { ring.append(Double(i), milliseconds: UInt32(ms)) }
        ring.rebase(by: 250)
        let kept = ring.samples(since: 0)
        #expect(kept.map { $0.value } == [2, 3, 4])
        #expect(kept.map { $0.milliseconds } == [50, 150, 250])
    }
}
