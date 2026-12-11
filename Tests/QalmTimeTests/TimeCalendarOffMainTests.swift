import Foundation
import QalmCore
import Testing
@testable import QalmTime

/// A calendar source that records the thread of every call, never touching EventKit.
private final class RecordingSource: CalendarEventSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private var _callsOnMain = 0
    private var handler: (@Sendable () -> Void)?
    let registered: AsyncStream<Void>
    private let registeredSignal: AsyncStream<Void>.Continuation
    let removed: AsyncStream<Void>
    private let removedSignal: AsyncStream<Void>.Continuation

    init() {
        (registered, registeredSignal) = AsyncStream<Void>.makeStream()
        (removed, removedSignal) = AsyncStream<Void>.makeStream()
    }

    var calls: Int { lock.withLock { _calls } }
    var callsOnMain: Int { lock.withLock { _callsOnMain } }

    private func record() {
        lock.withLock {
            _calls += 1
            if Thread.isMainThread { _callsOnMain += 1 }
        }
    }

    func events(from: Date, to: Date) -> [CalendarEvent] {
        record()
        return [CalendarEvent(id: "a", title: "A", start: from, end: to, calendarName: "Work")]
    }

    func addChangeHandler(_ handler: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        record()
        lock.withLock { self.handler = handler }
        registeredSignal.yield()
        return { [self] in
            record()
            lock.withLock { self.handler = nil }
            removedSignal.yield()
        }
    }

    /// The store posts a change (from whatever thread the test is on).
    func change() { lock.withLock { handler }?() }
}

@MainActor private final class ManualSchedule {
    private(set) var scheduled = 0
    private var block: (@MainActor () -> Void)?
    var schedule: ChangeCoalescer.Schedule {
        { [self] _, run in
            scheduled += 1
            block = run
            return { [self] in block = nil }
        }
    }
    func fire() { let run = block; block = nil; run?() }
}

/// Runs after everything already queued on the main queue.
@MainActor private func mainQueueDrained() async {
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
}

@MainActor @Suite struct TimeCalendarOffMainTests {
    @Test func fetchingReadsEventKitOffMainAndAnswersOnMain() async {
        let source = RecordingSource()
        let calendar = EventKitCalendar(source: source)
        let answeredOnMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            calendar.fetchEvents(from: .now, to: .now.addingTimeInterval(60)) { events in
                continuation.resume(returning: Thread.isMainThread && events.count == 1)
            }
        }
        #expect(answeredOnMain)
        #expect(source.calls == 1)
        #expect(source.callsOnMain == 0)
    }

    @Test func observingAndCancellingNeverTouchEventKitOnMain() async {
        let source = RecordingSource()
        let calendar = EventKitCalendar(source: source)
        let token = calendar.observeChanges {}
        var registered = source.registered.makeAsyncIterator()
        await registered.next()
        token.cancel()
        var removed = source.removed.makeAsyncIterator()
        await removed.next()
        #expect(source.calls == 2)             // add, remove
        #expect(source.callsOnMain == 0)
    }

    @Test func cancellingRightAfterObservingStillRemovesTheObserver() async {
        let source = RecordingSource()
        let calendar = EventKitCalendar(source: source)
        calendar.observeChanges {}.cancel()     // no wait in between
        var removed = source.removed.makeAsyncIterator()
        await removed.next()
        #expect(source.calls == 2)
        source.change()                        // nothing is listening any more
    }

    @Test func aBurstOfStoreChangesBecomesOneCall() async {
        let source = RecordingSource()
        let manual = ManualSchedule()
        let calendar = EventKitCalendar(source: source, schedule: manual.schedule)
        var fired = 0
        let token = calendar.observeChanges { fired += 1 }
        var registered = source.registered.makeAsyncIterator()
        await registered.next()
        for _ in 0..<5 { source.change() }
        await mainQueueDrained()               // the five hops to main have all run
        #expect(manual.scheduled == 1)
        #expect(fired == 0)
        manual.fire()
        #expect(fired == 1)
        source.change()                        // a later change starts a new wait
        await mainQueueDrained()
        #expect(manual.scheduled == 2)
        manual.fire()
        #expect(fired == 2)
        token.cancel()
    }

    @Test func aStaleFetchResultIsDropped() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.holdDeliveries = true
        h.settings.set(.timeCalendarActivity, true)
        func event(_ id: String, in seconds: Double) -> CalendarEvent {
            let start = h.clock.now.addingTimeInterval(seconds)
            return CalendarEvent(id: id, title: "Meeting \(id)", start: start, end: start.addingTimeInterval(1800),
                                 calendarName: "Work")
        }
        h.calendar.events = [event("old", in: 300)]
        h.power.fire()
        let older = h.calendar.held.count - 1   // the newest fetch so far, still out
        h.calendar.events = [event("new", in: 200)]
        h.calendar.storeChanged()               // a newer fetch starts
        #expect(h.calendar.held.count == older + 2)
        h.calendar.deliverHeld(older + 1)
        #expect(h.activity("calendar.next")?.title == "Meeting new")
        h.calendar.deliverHeld(older)           // the older answer arrives last: ignored
        #expect(h.activity("calendar.next")?.title == "Meeting new")
    }

    @Test func aLateAnswerPostsTheActivityAndRearmsTheOneShot() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.holdDeliveries = true
        h.settings.set(.timeCalendarActivity, true)
        let start = h.clock.now.addingTimeInterval(3600)
        h.calendar.events = [CalendarEvent(id: "a", title: "Late", start: start, end: start.addingTimeInterval(1800),
                                           calendarName: "Work")]
        h.power.fire()
        #expect(h.activity("calendar.next") == nil)
        h.calendar.deliverHeld(h.calendar.held.count - 1)
        #expect(h.scheduler.pending.count == 1)         // armed for the event's boundary
        h.advanceAndFire(3000)
        #expect(h.activity("calendar.next")?.title == "Late")
    }

    @Test func switchingTheCalendarOffDropsAnAnswerStillOut() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.holdDeliveries = true
        h.settings.set(.timeCalendarActivity, true)
        let start = h.clock.now.addingTimeInterval(300)
        h.calendar.events = [CalendarEvent(id: "a", title: "A", start: start, end: start.addingTimeInterval(1800),
                                           calendarName: "Work")]
        h.power.fire()
        let last = h.calendar.held.count - 1
        h.settings.set(.timeCalendarActivity, false)
        h.calendar.deliverHeld(last)
        #expect(h.activity("calendar.next") == nil)
    }

    private func event(_ id: String, in seconds: Double, h: TimeHarness) -> CalendarEvent {
        let start = h.clock.now.addingTimeInterval(seconds)
        return CalendarEvent(id: id, title: id, start: start, end: start.addingTimeInterval(1800), calendarName: "Work")
    }

    @Test func theScheduleIsFetchedThroughTheAsyncPathNotABlockingRead() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.holdDeliveries = true
        h.calendar.events = [event("a", in: 600, h: h)]
        var loaded: [CalendarEvent]?
        h.controller.loadUpcomingSchedule { loaded = $0 }
        #expect(loaded == nil)                        // nothing came back until EventKit answers
        h.calendar.deliverHeld(h.calendar.held.count - 1)
        #expect(loaded?.map(\.id) == ["a"])
    }

    @Test func theCommandBarWaitsForTheScheduleWithoutBlocking() async {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.holdDeliveries = true
        h.calendar.events = [event("a", in: 600, h: h)]
        let provider = TimeCommandProvider(controller: h.controller)
        async let items = provider.itemsAsync(for: "schedule")
        while h.calendar.held.isEmpty { await Task.yield() }     // the fetch is out; the main actor is free
        h.calendar.deliverHeld(0)
        #expect(await items.count == 1)
    }

    @Test func aPanelAnswerThatArrivesAfterANewerRefreshIsDropped() {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        h.calendar.holdDeliveries = true
        let model = TimePanelModel(controller: h.controller)
        h.calendar.events = [event("old", in: 600, h: h)]
        model.setScheduleVisible(true)                 // refresh 1
        h.calendar.events = [event("new", in: 600, h: h)]
        model.refreshSchedule()                        // refresh 2
        #expect(h.calendar.held.count == 2)
        h.calendar.deliverHeld(1)
        #expect(model.events.map(\.id) == ["new"])
        h.calendar.deliverHeld(0)
        #expect(model.events.map(\.id) == ["new"])
        model.setScheduleVisible(false)
    }

    @Test func aChangeHopQueuedBeforeCancelDoesNotStartAWait() {
        let manual = ManualSchedule()
        var fired = 0
        let coalescer = ChangeCoalescer(schedule: manual.schedule) { fired += 1 }
        coalescer.cancel()
        coalescer.noteChange()
        #expect(manual.scheduled == 0)
        #expect(fired == 0)
    }
}
