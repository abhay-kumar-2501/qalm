import AppKit
import Foundation
import QalmCore

enum TimeError: Error, Equatable {
    case invalid(DurationError)
    case tooMany
    case notRunning

    var message: String {
        switch self {
        case .invalid(let error): error.message
        case .tooMany: "Five timers are already running. Cancel one first"
        case .notRunning: "Timers are switched off in Settings"
        }
    }
}

/// How the `schedule` command may proceed.
enum ScheduleAccess: Equatable {
    case granted, notDetermined, denied
}

/// The brain of `QalmTime`: owns the timer book, posts activities, keeps exactly one one-shot
/// armed for the nearest deadline (timer end, Pomodoro phase end, calendar boundary), and wires
/// the optional calendar activity. `TimeFeature` only creates and starts/stops it; commands,
/// verbs and the settings view talk to it.
///
/// No repeating timer exists anywhere here: the Island renders countdowns itself with
/// `Text(timerInterval:)`, so nothing ticks.
@MainActor final class TimeController {
    let context: AppContext
    let deps: TimeDependencies

    private(set) var book = TimerBook()
    private(set) var finished: [FinishedTimer] = []
    private(set) var isRunning = false

    /// How long cached calendar events are trusted before a refetch (the fetch window is 24 h).
    static let calendarRefetchInterval: TimeInterval = 6 * 3600
    static let calendarWindow: TimeInterval = 24 * 3600

    private var wake: ObservationToken?
    private var observers: [ObservationToken] = []
    private var permissionToken: ObservationToken?
    private var storeToken: ObservationToken?
    private var posted: Set<String> = []
    private var signatures: [String: String] = [:]
    private var events: [CalendarEvent] = []
    private var eventsFetchedAt: Date?
    /// Bumped whenever a fetch starts or the calendar is cleared; a result from an older one is dropped.
    private var fetchGeneration = 0
    /// True while `fetchEvents` is being called, so a fetch that answers at once is told from one that answers later.
    private var fetchAnsweredInline = false
    private var firedSoon: Set<CalendarWindow.SoonMark> = []
    private var changeObservers: [Int: @MainActor () -> Void] = [:]
    private var nextObserverID = 0

    init(context: AppContext, dependencies: TimeDependencies) {
        self.context = context
        self.deps = dependencies
    }

    func now() -> Date { deps.clock() }

    // MARK: Observation

    /// Calls `onChange` after anything in the book or the finished list changed (a command, an
    /// action, a timer running out, a phase ending). The Plan & Time panel holds one of these
    /// only while it is open.
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        let id = nextObserverID
        nextObserverID += 1
        changeObservers[id] = onChange
        return ObservationToken { [weak self] in
            performOnMain { _ = self?.changeObservers.removeValue(forKey: id) }
        }
    }

    /// How many change observers are attached (tests: the panel holds none while closed).
    var changeObserverCount: Int { changeObservers.count }

    private func notifyChanged() {
        for handler in changeObservers.values { handler() }
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        registerVerbs()
        book = context.settings.get(.timeTimers)
        observers.append(context.power.observe { [weak self] in self?.systemChanged() })
        observers.append(context.settings.observe(.timeCalendarActivity) { [weak self] on in
            self?.calendarSettingChanged(on)
        })
        // Timers whose end passed while qalm was not running fire here, once: they leave the book
        // (and the persisted copy) as they fire.
        reconcile(missed: true, refetchCalendar: true)
    }

    func stop() {
        isRunning = false
        wake?.cancel()
        wake = nil
        observers.forEach { $0.cancel() }
        observers = []
        permissionToken?.cancel()
        permissionToken = nil
        storeToken?.cancel()
        storeToken = nil
        for id in posted { context.activities.end(id: id) }
        posted = []
        signatures = [:]
        events = []
        eventsFetchedAt = nil
        fetchGeneration += 1
        firedSoon = []
        finished = []
        context.verbs.unregisterAll(for: .time)
    }

    /// The one-shot fired.
    private func tick() {
        wake = nil
        reconcile()
    }

    /// Wake from sleep, screen unlock, power changes: a one-shot may have fired late or not at all.
    private func systemChanged() {
        reconcile(refetchCalendar: true)
    }

    // MARK: Reconcile

    /// Brings everything in line with the clock: fires what is due, refreshes activities and
    /// the calendar, re-arms the one-shot.
    func reconcile(missed: Bool = false, refetchCalendar: Bool = false) {
        guard isRunning else { return }
        let t = now()
        soundedThisPass = false
        var changed = false
        let due = book.popDue(at: t)
        if !due.isEmpty {
            changed = true
            finish(due, missed: missed)
        }
        if let phase = book.pomodoro, phase.end <= t {
            changed = true
            phaseEnded(phase, now: t)
        }
        if changed { persist() }
        syncRunningActivities(t)
        syncCalendar(t, refetch: refetchCalendar)
        rearm(t)
        if changed { notifyChanged() }
    }

    private func commit() {
        persist()
        let t = now()
        syncRunningActivities(t)
        rearm(t)
        notifyChanged()
    }

    private func persist() {
        context.settings.set(.timeTimers, book)
    }

    // MARK: The one-shot

    private func nextWake(_ t: Date) -> Date? {
        [book.nextDeadlineIncludingPomodoro, calendarBoundary(t)].compactMap { $0 }.min()
    }

    /// The single one-shot, re-armed after every change. Nothing is scheduled when nothing waits.
    private func rearm(_ t: Date) {
        wake?.cancel()
        wake = nil
        guard isRunning, let at = nextWake(t) else { return }
        wake = deps.scheduler.schedule(after: max(0, at.timeIntervalSince(t)), tolerance: .precise) { [weak self] in
            self?.tick()
        }
    }

    /// Whether a one-shot is armed (tests, Diagnostics).
    var hasPendingWake: Bool { wake != nil }

    // MARK: Timers

    @discardableResult
    func startTimer(name: String?, seconds: Double) -> Result<CountdownTimer, TimeError> {
        guard isRunning else { return .failure(.notRunning) }
        if let problem = DurationParser.validate(seconds: seconds) { return .failure(.invalid(problem)) }
        guard let timer = book.start(name: DurationParser.cleanName(name), seconds: seconds, now: now()) else {
            return .failure(.tooMany)
        }
        commit()
        return .success(timer)
    }

    @discardableResult
    func pause(_ id: String) -> Bool {
        guard isRunning, book.pause(id, now: now()) else { return false }
        commit()
        return true
    }

    @discardableResult
    func resume(_ id: String) -> Bool {
        guard isRunning, book.resume(id, now: now()) else { return false }
        commit()
        return true
    }

    func togglePause(_ id: String) {
        if book.timer(id)?.isPaused == true { resume(id) } else { pause(id) }
    }

    @discardableResult
    func addMinute(_ id: String) -> Bool {
        guard isRunning, book.addMinute(id, now: now()) else { return false }
        commit()
        return true
    }

    @discardableResult
    func cancel(_ id: String) -> Bool {
        guard isRunning, book.cancel(id) else { return false }
        commit()
        return true
    }

    /// Cancels every countdown (not the stopwatch or the Pomodoro). Returns how many.
    @discardableResult
    func cancelAllTimers() -> Int {
        guard isRunning else { return 0 }
        let count = book.cancelAll()
        if count > 0 { commit() }
        return count
    }

    // MARK: Stopwatch

    func startStopwatch() {
        guard isRunning else { return }
        book.startStopwatch(now: now())
        commit()
    }

    func toggleStopwatch() {
        guard isRunning else { return }
        guard let stopwatch = book.stopwatch else { return startStopwatch() }
        if stopwatch.isPaused { book.resumeStopwatch(now: now()) } else { book.pauseStopwatch(now: now()) }
        commit()
    }

    func resetStopwatch() {
        guard isRunning, book.resetStopwatch() else { return }
        commit()
    }

    /// Records a lap on the running stopwatch (at most 99).
    @discardableResult
    func lapStopwatch() -> Bool {
        guard isRunning, book.lapStopwatch(now: now()) else { return false }
        commit()
        return true
    }

    // MARK: Pomodoro

    var pomodoroConfig: PomodoroConfig {
        PomodoroConfig(focusMinutes: context.settings.get(.pomodoroFocusMinutes),
                       shortBreakMinutes: context.settings.get(.pomodoroShortBreakMinutes),
                       longBreakMinutes: context.settings.get(.pomodoroLongBreakMinutes),
                       longBreakEvery: context.settings.get(.pomodoroLongBreakEvery)).clamped
    }

    /// Starts a chain from the first focus session. Restarting one that is running counts the
    /// focus cut short as an interrupted session, as Skip and Stop do.
    func startPomodoro() {
        guard isRunning else { return }
        let t = now()
        if let phase = book.pomodoro { recordInterruption(phase, at: t) }
        book.startPomodoro(config: pomodoroConfig, now: t)
        commit()
    }

    func stopPomodoro() {
        guard isRunning, let phase = book.pomodoro else { return }
        recordInterruption(phase, at: now())
        book.stopPomodoro()
        commit()
    }

    /// Moves to the next phase now, without a sound.
    func skipPomodoroPhase() {
        guard isRunning, let phase = book.pomodoro else { return }
        let t = now()
        recordInterruption(phase, at: t)
        book.pomodoro = phase.advanced(config: pomodoroConfig, now: t)
        commit()
    }

    /// A focus phase cut short by Skip or Stop: the part that ran, one interrupted session.
    private func recordInterruption(_ phase: PomodoroState, at t: Date) {
        guard phase.phase == .focus else { return }
        let ran = phase.duration - phase.remaining(at: t)
        updateLedger { $0.recordInterrupted(seconds: ran, at: t, calendar: deps.calendarSystem) }
    }

    private func updateLedger(_ change: (inout FocusLedger) -> Void) {
        var ledger = context.settings.get(.timeFocusLedger)
        change(&ledger)
        context.settings.set(.timeFocusLedger, ledger)
    }

    private func phaseEnded(_ phase: PomodoroState, now t: Date) {
        if phase.phase == .focus {
            updateLedger { $0.recordCompleted(seconds: phase.duration, at: phase.end, calendar: deps.calendarSystem) }
        }
        let next = phase.advanced(config: pomodoroConfig, now: t)
        book.pomodoro = next
        playSound()
        if listeningIsOff {
            let title = phase.phase == .focus ? "Focus session done" : "Break over"
            let body = next.phase == .focus ? "Back to focus." : (next.phase == .longBreak ? "Take a long break." : "Take a short break.")
            notifyOrFallBack(title: title, body: body)
        }
    }

    // MARK: Finished timers

    /// A timer noticed later than this after its end time (asleep, say) says when it finished.
    static let lateAfter: TimeInterval = 60

    /// "3:05 PM", in the user's format.
    /// With the date when it was more than a day before `now` ("Dec 2, 3:05 PM").
    static func clockText(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                          locale: Locale = .autoupdatingCurrent) -> String {
        let old = now.timeIntervalSince(date) > 24 * 3600
        let dateStyle: Date.FormatStyle.DateStyle = old ? .abbreviated : .omitted
        let style = Date.FormatStyle(date: dateStyle, time: .shortened, locale: locale,
                                     calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(style)
    }

    private func finish(_ timers: [CountdownTimer], missed: Bool) {
        let t = now()
        for timer in timers {
            end("timer.running.\(timer.id)")
            let late = t.timeIntervalSince(timer.end) > Self.lateAfter
            let info = FinishedTimer(id: timer.id, name: timer.name, total: timer.total, finishedWhileClosed: missed,
                                     lateEnd: late ? timer.end : nil)
            finished.removeAll { $0.id == timer.id }
            finished.append(info)
            if finished.count > 12 { finished.removeFirst(finished.count - 12) }
            post(finishedActivity(info))
        }
        playSound()
        if listeningIsOff {
            for timer in timers {
                let body: String
                if missed {
                    body = "Finished while qalm was closed"
                } else if t.timeIntervalSince(timer.end) > Self.lateAfter {
                    body = "Finished at \(Self.clockText(timer.end, now: t))"
                } else {
                    body = "Time's up"
                }
                notifyOrFallBack(title: timer.displayName, body: body)
            }
        }
    }

    /// Starts the finished timer's length again and clears its activity.
    func restartFinished(_ id: String) {
        guard let info = finished.first(where: { $0.id == id }) else { return }
        switch startTimer(name: info.name, seconds: info.total) {
        case .success: dismissFinished(id)
        case .failure(let error): context.log.info("Could not restart timer: \(error.message)", category: "time")
        }
    }

    /// A fresh minute on the same name, in place of the timer that finished.
    func extendFinished(_ id: String) {
        guard let info = finished.first(where: { $0.id == id }) else { return }
        switch startTimer(name: info.name, seconds: 60) {
        case .success: dismissFinished(id)
        case .failure(let error): context.log.info("Could not add a minute: \(error.message)", category: "time")
        }
    }

    func dismissFinished(_ id: String) {
        let before = finished.count
        finished.removeAll { $0.id == id }
        end("timer.finished.\(id)")
        if finished.count != before { notifyChanged() }
    }

    // MARK: Recent lengths

    /// The last six custom lengths, newest first (`time.recentDurations`).
    var recentDurations: [Double] { context.settings.get(.timeRecentDurations) }

    /// Remembers a custom length typed or dialled in the panel.
    func rememberDuration(_ seconds: Double) {
        context.settings.set(.timeRecentDurations, RecentDurations.adding(seconds, to: recentDurations))
    }

    /// A finish with the Island off goes to a macOS notification; when macOS will not show it
    /// (notifications denied) the same words appear as a qalm notice and a sound plays, so a
    /// timer never ends unnoticed.
    private func notifyOrFallBack(title: String, body: String) {
        deps.notifier.notify(title: title, body: body) { [weak self] in
            guard let self else { return }
            self.context.notices.show(Notice(id: "time.finished.\(title)", title: title, message: body,
                                             symbol: "timer", urgency: .urgent))
            // The chosen sound already played with the finish; only "None" needs one added.
            if self.context.settings.get(.timeSound).isEmpty { self.deps.sound.play(named: Self.fallbackSound) }
        }
    }

    /// Played by the fallback when the user chose "None": the notice alone is easy to miss.
    static let fallbackSound = "Glass"

    /// Timers (and a Pomodoro phase) that finish together share one sound.
    private var soundedThisPass = false

    private func playSound() {
        guard !soundedThisPass else { return }
        soundedThisPass = true
        let name = context.settings.get(.timeSound)
        if !name.isEmpty { deps.sound.play(named: name) }
    }

    /// True when the activity bus has no listener (the Island is off), so a finish needs a
    /// user notification. An unknown bus implementation counts as listening.
    private var listeningIsOff: Bool {
        (context.activities as? ActivityCenter)?.observerCount == 0
    }

    // MARK: Posting

    private func post(_ activity: Activity) {
        posted.insert(activity.id)
        context.activities.post(activity)
    }

    private func end(_ id: String) {
        signatures.removeValue(forKey: id)
        posted.remove(id)
        context.activities.end(id: id)
    }

    private func syncRunningActivities(_ t: Date) {
        var wanted: [(id: String, signature: String, activity: Activity)] = []
        for timer in book.timers {
            let signature = "\(timer.name ?? "")|\(timer.end.timeIntervalSince1970)|\(timer.pausedRemaining ?? -1)|\(timer.total)"
            wanted.append((timerActivityID(timer.id), signature, timerActivity(timer, at: t)))
        }
        if let phase = book.pomodoro {
            let signature = "\(phase.phase.rawValue)|\(phase.end.timeIntervalSince1970)|\(phase.focusCompleted)"
            wanted.append((Self.pomodoroID, signature, pomodoroActivity(phase, at: t)))
        }
        if let stopwatch = book.stopwatch {
            let signature = "\(stopwatch.started.timeIntervalSince1970)|\(stopwatch.pausedElapsed ?? -1)"
            wanted.append((Self.stopwatchID, signature, stopwatchActivity(stopwatch, at: t)))
        }
        let ids = Set(wanted.map(\.id))
        for id in posted where (id.hasPrefix("timer.running.") || id == Self.stopwatchID) && !ids.contains(id) {
            end(id)
        }
        for item in wanted where signatures[item.id] != item.signature {
            signatures[item.id] = item.signature
            post(item.activity)
        }
    }

    static let pomodoroID = "timer.running.pomodoro"
    static let stopwatchID = "stopwatch.running"
    private func timerActivityID(_ id: String) -> String { "timer.running.\(id)" }

    func timerActivity(_ timer: CountdownTimer, at t: Date) -> Activity {
        let id = timer.id
        let paused = timer.isPaused
        return Activity(
            id: timerActivityID(id), kind: .timer, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "timer", tint: paused ? .muted : .accent, progress: timer.fractionLeft(at: t)),
            readout: paused ? .text("Paused") : .countdown(until: timer.end),
            title: timer.displayName,
            subtitle: paused ? "\(DurationFormat.clock(timer.remaining(at: t))) left" : nil,
            rows: [("Length", DurationFormat.clock(timer.total))],
            actions: [
                paused
                    ? ActivityAction(id: "resume", title: "Resume", symbol: "play.fill") { [weak self] in self?.resume(id) }
                    : ActivityAction(id: "pause", title: "Pause", symbol: "pause.fill") { [weak self] in self?.pause(id) },
                ActivityAction(id: "plusMinute", title: "+1 Min", symbol: "plus.circle") { [weak self] in self?.addMinute(id) },
                ActivityAction(id: "cancel", title: "Cancel", symbol: "xmark") { [weak self] in self?.cancel(id) },
            ])
    }

    func pomodoroActivity(_ phase: PomodoroState, at t: Date) -> Activity {
        Activity(
            id: Self.pomodoroID, kind: .timer, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: phase.phase.isBreak ? "cup.and.saucer.fill" : "timer", tint: .accent,
                                 progress: phase.fractionLeft(at: t)),
            readout: .countdown(until: phase.end),
            title: phase.phase.title,
            rows: [("Session", phase.sessionText)],
            actions: [
                ActivityAction(id: "skip", title: "Skip", symbol: "forward.end.fill") { [weak self] in self?.skipPomodoroPhase() },
                ActivityAction(id: "stop", title: "Stop", symbol: "stop.fill") { [weak self] in self?.stopPomodoro() },
            ])
    }

    func stopwatchActivity(_ stopwatch: Stopwatch, at t: Date) -> Activity {
        let paused = stopwatch.isPaused
        return Activity(
            id: Self.stopwatchID, kind: .timer, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "stopwatch", tint: paused ? .muted : .accent),
            readout: paused ? .text(String(DurationFormat.clock(stopwatch.elapsed(at: t)).prefix(Activity.maxReadoutCharacters)))
                            : .stopwatch(since: stopwatch.started),
            title: "Stopwatch",
            subtitle: paused ? "Paused" : nil,
            actions: [
                paused
                    ? ActivityAction(id: "resume", title: "Resume", symbol: "play.fill") { [weak self] in self?.toggleStopwatch() }
                    : ActivityAction(id: "pause", title: "Pause", symbol: "pause.fill") { [weak self] in self?.toggleStopwatch() },
                ActivityAction(id: "reset", title: "Reset", symbol: "arrow.counterclockwise") { [weak self] in self?.resetStopwatch() },
            ])
    }

    func finishedActivity(_ info: FinishedTimer) -> Activity {
        let id = info.id
        return Activity(
            id: "timer.finished.\(id)", kind: .timer, lifetime: .transient(seconds: 60), urgency: .urgent,
            glyph: ActivityGlyph(symbol: "bell.fill", tint: .caution),
            readout: .text("00:00"),
            title: info.name ?? "Timer",
            subtitle: info.finishedWhileClosed ? "Finished while qalm was closed"
                : info.lateEnd.map { "Finished at \(Self.clockText($0, now: now()))" } ?? "Finished",
            actions: [
                ActivityAction(id: "restart", title: "Restart", symbol: "arrow.counterclockwise") { [weak self] in self?.restartFinished(id) },
                ActivityAction(id: "plusMinute", title: "+1 Min", symbol: "plus.circle") { [weak self] in self?.extendFinished(id) },
                ActivityAction(id: "dismiss", title: "Dismiss", symbol: "xmark") { [weak self] in self?.dismissFinished(id) },
            ])
    }

    // MARK: Calendar

    private var calendarEnabled: Bool { context.settings.get(.timeCalendarActivity) }
    private var calendarGranted: Bool { context.permissions.status(.calendar) == .granted }

    /// The calendar activity runs only while it is switched on and access is granted. Otherwise
    /// no EventKit call is made (spec 6.6 item 14).
    var calendarActive: Bool { isRunning && calendarEnabled && calendarGranted }

    private func calendarBoundary(_ t: Date) -> Date? {
        guard calendarActive else { return nil }
        let refetch = eventsFetchedAt.map { $0.addingTimeInterval(Self.calendarRefetchInterval) }
        return [CalendarWindow.nextBoundary(events, after: t), refetch].compactMap { $0 }.min()
    }

    private func syncCalendar(_ t: Date, refetch: Bool) {
        guard calendarActive else {
            clearCalendar()
            return
        }
        if storeToken == nil {
            storeToken = deps.calendar.observeChanges { [weak self] in self?.calendarStoreChanged() }
        }
        let stale = eventsFetchedAt.map { t.timeIntervalSince($0) >= Self.calendarRefetchInterval } ?? true
        if refetch || stale {
            eventsFetchedAt = t
            fetchGeneration += 1
            let generation = fetchGeneration
            fetchAnsweredInline = true
            deps.calendar.fetchEvents(from: t.addingTimeInterval(-120), to: t.addingTimeInterval(Self.calendarWindow)) { [weak self] fetched in
                guard let self, generation == self.fetchGeneration, self.calendarActive else { return }
                self.events = fetched
                let known = Set(fetched.map(\.id))
                self.firedSoon = self.firedSoon.filter { known.contains($0.eventID) }
                // An answer that came later than the call: show it and re-arm now. (One that came at
                // once is followed by the rest of `syncCalendar` and the caller's `rearm`.)
                guard !self.fetchAnsweredInline else { return }
                let now = self.now()
                self.presentCalendar(now)
                self.rearm(now)
            }
            fetchAnsweredInline = false
        }
        presentCalendar(t)
    }

    /// Posts or ends the `calendar.next` and `calendar.soon` activities for the events in hand.
    private func presentCalendar(_ t: Date) {
        let activeID = "calendar.next"
        if let event = CalendarWindow.active(events, now: t) {
            let signature = "\(event.id)|\(t >= event.start ? "now" : "soon")"
            if signatures[activeID] != signature {
                signatures[activeID] = signature
                post(calendarNextActivity(event, at: t))
            }
        } else if signatures[activeID] != nil {
            end(activeID)
        }
        for mark in CalendarWindow.soonMarks(events, now: t) where !firedSoon.contains(mark) {
            firedSoon.insert(mark)
            if let event = events.first(where: { $0.id == mark.eventID }) {
                post(calendarSoonActivity(event, minutes: mark.minutes))
            }
        }
    }

    private func clearCalendar() {
        storeToken?.cancel()
        storeToken = nil
        if signatures["calendar.next"] != nil || posted.contains("calendar.next") { end("calendar.next") }
        if posted.contains("calendar.soon") { end("calendar.soon") }
        events = []
        eventsFetchedAt = nil
        fetchGeneration += 1
        firedSoon = []
    }

    private func calendarStoreChanged() {
        reconcile(refetchCalendar: true)
    }

    /// The switch changed. Switching on is the user's request, so a never-asked permission is
    /// requested now (and only now); a denied one is left alone and explained in Settings.
    private func calendarSettingChanged(_ on: Bool) {
        guard isRunning else { return }
        if on {
            if context.permissions.status(.calendar) == .notDetermined {
                context.permissions.request(.calendar)
                awaitCalendarAnswer()
            }
        } else {
            permissionToken?.cancel()
            permissionToken = nil
        }
        reconcile(refetchCalendar: true)
    }

    /// Watches for the answer to the permission prompt, then stops watching. (The permission
    /// centre polls while it has observers, so this is detached as soon as there is an answer.)
    private func awaitCalendarAnswer() {
        permissionToken?.cancel()
        permissionToken = context.permissions.observe { [weak self] permission, _ in
            guard permission == .calendar else { return }
            self?.calendarAnswered()
        }
    }

    private func calendarAnswered() {
        permissionToken?.cancel()
        permissionToken = nil
        reconcile(refetchCalendar: true)
    }

    /// The wing text once the event has started (8 characters at most).
    static let nowReadout = "Now"

    func calendarNextActivity(_ event: CalendarEvent, at t: Date) -> Activity {
        var rows: [(label: String, value: String)] = [
            ("Time", "\(ScheduleList.timeText(event.start, calendar: deps.calendarSystem))–\(ScheduleList.timeText(event.end, calendar: deps.calendarSystem))"),
        ]
        if let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty,
           MeetingLinks.urls(in: location).isEmpty {
            rows.append(("Where", location))
        }
        if let link = event.meetingLink, let service = MeetingLinks.serviceName(link) { rows.append(("Join", service)) }
        return Activity(
            id: "calendar.next", kind: .calendar, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "calendar", tint: .accent),
            readout: t < event.start ? .countdown(until: event.start) : .text(Self.nowReadout),
            title: event.title, rows: rows,
            actions: [ActivityAction(id: "open", title: "Open", symbol: "arrow.up.right.square") { [weak self] in
                self?.open(event)
            }])
    }

    func calendarSoonActivity(_ event: CalendarEvent, minutes: Int) -> Activity {
        Activity(id: "calendar.soon", kind: .calendar, lifetime: .transient(seconds: 4),
                 glyph: ActivityGlyph(symbol: "calendar.badge.clock", tint: .accent),
                 readout: .text("in \(minutes)m"), title: event.title)
    }

    // MARK: My Schedule

    var scheduleAccess: ScheduleAccess {
        switch context.permissions.status(.calendar) {
        case .granted: .granted
        case .notDetermined: .notDetermined
        case .denied: .denied
        }
    }

    /// The next ten events of today and tomorrow, delivered on the main actor once EventKit has
    /// answered off the main thread. Empty, with no EventKit call, unless access is granted.
    func loadUpcomingSchedule(deliver: @escaping @MainActor ([CalendarEvent]) -> Void) {
        guard scheduleAccess == .granted else { deliver([]); return }
        let t = now()
        let span = ScheduleList.span(now: t, calendar: deps.calendarSystem)
        let system = deps.calendarSystem
        deps.calendar.fetchEvents(from: span.from, to: span.to) { events in
            deliver(ScheduleList.select(events, now: t, calendar: system))
        }
    }

    /// User-initiated (a Return on the "Allow calendar access" row): shows the system prompt.
    func requestCalendarAccess() {
        guard context.permissions.status(.calendar) == .notDetermined else { return }
        context.permissions.request(.calendar)
        awaitCalendarAnswer()
    }

    func openCalendarPrivacySettings() {
        context.permissions.openSystemSettings(for: .calendar)
    }

    /// Return on an event: its meeting link when it has one, otherwise Calendar.
    func open(_ event: CalendarEvent) {
        deps.opener.open(event.meetingLink ?? Self.calendarAppURL)
    }

    func openCalendarApp() {
        deps.opener.open(Self.calendarAppURL)
    }

    static let calendarAppURL = URL(fileURLWithPath: "/System/Applications/Calendar.app")

    // MARK: Menu

    /// One line per running timer, the stopwatch and the Pomodoro, for the status menu.
    func menuLines() -> [String] {
        let t = now()
        var lines: [String] = []
        for timer in book.timers {
            let left = DurationFormat.clock(timer.remaining(at: t))
            lines.append("\(timer.displayName)  \(left)\(timer.isPaused ? " (paused)" : "")")
        }
        if let phase = book.pomodoro {
            lines.append("\(phase.phase.title)  \(DurationFormat.clock(phase.remaining(at: t)))")
        }
        if let stopwatch = book.stopwatch {
            lines.append("Stopwatch  \(DurationFormat.clock(stopwatch.elapsed(at: t)))\(stopwatch.isPaused ? " (paused)" : "")")
        }
        return lines
    }
}

/// The last six custom timer lengths, newest first.
enum RecentDurations {
    static let limit = 6
    /// Lengths the preset chips already offer, which are not remembered.
    static let presetMinutes = [1, 3, 5, 10, 15, 25, 45]

    static func adding(_ seconds: Double, to list: [Double]) -> [Double] {
        guard seconds > 0, seconds.isFinite else { return list }
        if seconds.truncatingRemainder(dividingBy: 60) == 0, presetMinutes.contains(Int(seconds / 60)) { return list }
        return Array(([seconds] + list.filter { $0 != seconds }).prefix(limit))
    }
}
