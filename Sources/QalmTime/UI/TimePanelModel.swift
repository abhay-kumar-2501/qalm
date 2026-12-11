import Foundation
import Observation
import QalmCore

/// The four tabs of Plan & time, in order (⌘1…⌘4).
enum TimePanelTab: String, CaseIterable, Identifiable, Sendable {
    case timers, stopwatch, focus, schedule

    var id: String { rawValue }

    var title: String {
        switch self {
        case .timers: "Timers"
        case .stopwatch: "Stopwatch"
        case .focus: "Focus"
        case .schedule: "Schedule"
        }
    }

    /// The ⌘ digit.
    var key: Character {
        switch self {
        case .timers: "1"
        case .stopwatch: "2"
        case .focus: "3"
        case .schedule: "4"
        }
    }
}

/// The Plan & time panel's state (M2). It mirrors `TimeController` (book, finished timers),
/// adds what only the panel has (selection, tab, entry text, the dial setter, schedule state)
/// and sends every change through the controller's existing methods.
///
/// It exists only while the panel is open: `attach()` subscribes to the controller and
/// `detach()` drops every subscription, including the calendar store observer, which is held
/// only while the Schedule tab is visible.
@MainActor @Observable final class TimePanelModel {
    @ObservationIgnored let controller: TimeController
    private var settings: any SettingsStoring { controller.context.settings }
    @ObservationIgnored private var controllerToken: ObservationToken?
    @ObservationIgnored private var calendarToken: ObservationToken?
    @ObservationIgnored private var permissionToken: ObservationToken?
    /// Puts text on the pasteboard (marked as qalm's own write by the panel controller).
    @ObservationIgnored var copy: (String) -> Void = { _ in }
    /// Opens Settings › Time.
    @ObservationIgnored var openSettings: () -> Void = {}
    /// Closes the panel (the header's ✕).
    @ObservationIgnored var close: () -> Void = {}

    private(set) var book = TimerBook()
    private(set) var finished: [FinishedTimer] = []
    var selectedTimerID: String?
    var tab: TimePanelTab = .timers {
        didSet { if tab != oldValue { settings.set(.timePanelTab, tab.rawValue) } }
    }

    // Timers
    var entryText = "" {
        didSet { if entryText != oldValue { entryError = nil } }
    }
    private(set) var entryError: String?
    /// The dial setter's pending length in minutes (only shown while no timer exists).
    var setterMinutes = 5
    private(set) var recents: [Double] = []

    // Focus
    private(set) var pomodoroConfig = PomodoroConfig.standard
    private(set) var ledger = FocusLedger()
    private(set) var stats = FocusStatsModel()

    // Schedule
    private(set) var scheduleAccess: ScheduleAccess = .notDetermined
    private(set) var events: [CalendarEvent] = []
    private(set) var isScheduleVisible = false
    var calendarActivityOn = false {
        didSet { if calendarActivityOn != oldValue { settings.set(.timeCalendarActivity, calendarActivityOn) } }
    }

    // Window
    /// The panel is on screen, not covered and the screen is awake (drives `windowActivity`).
    var isActive = false
    /// Low Power Mode (hands step once per second; the stopwatch shows whole seconds).
    var lowPower = false
    /// Reduce Motion, for the stopwatch's precision (views read the environment for the rest).
    var reduceMotion = false

    init(controller: TimeController) {
        self.controller = controller
        tab = TimePanelTab(rawValue: controller.context.settings.get(.timePanelTab)) ?? .timers
        calendarActivityOn = controller.context.settings.get(.timeCalendarActivity)
        refresh()
    }

    var calendar: Calendar { controller.deps.calendarSystem }
    func now() -> Date { controller.now() }

    // MARK: Lifecycle

    func attach() {
        guard controllerToken == nil else { return }
        controllerToken = controller.observe { [weak self] in self?.refresh() }
        refresh()
        if tab == .schedule { setScheduleVisible(true) }
    }

    func detach() {
        controllerToken?.cancel()
        controllerToken = nil
        setScheduleVisible(false)
    }

    var isAttached: Bool { controllerToken != nil }

    /// Re-reads the controller and the stored values the panel shows.
    func refresh() {
        book = controller.book
        finished = controller.finished
        if let id = selectedTimerID, book.timer(id) == nil { selectedTimerID = nil }
        recents = controller.recentDurations
        pomodoroConfig = controller.pomodoroConfig
        let stored = settings.get(.timeFocusLedger)
        if stored != ledger || stats.week.isEmpty {
            ledger = stored
            stats = FocusStatsModel.make(ledger: stored, now: now(), calendar: calendar)
        }
    }

    // MARK: Timers

    /// The timer on the dial: the selected one, else the first.
    var selectedTimer: CountdownTimer? {
        selectedTimerID.flatMap { book.timer($0) } ?? book.timers.first
    }

    func select(_ id: String) { selectedTimerID = id }

    /// Return in the entry row: `5m tea`, `25:00`, `1h30m` … as the command bar's `timer`.
    /// With an empty field and no timers, Return starts the dial setter's length instead.
    func startEntry() {
        let text = entryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty, book.timers.isEmpty, setterMinutes > 0 {
            startSetter()
            return
        }
        switch DurationParser.parse(text) {
        case .failure(let error):
            entryError = error.message
        case .success(let spec):
            if start(name: spec.name, seconds: spec.seconds, remember: true) { entryText = "" }
        }
    }

    func startPreset(minutes: Int) {
        start(name: nil, seconds: Double(minutes) * 60, remember: false)
    }

    func startRecent(_ seconds: Double) {
        start(name: nil, seconds: seconds, remember: true)
    }

    func startSetter() {
        guard setterMinutes > 0 else { return }
        start(name: nil, seconds: Double(setterMinutes) * 60, remember: true)
    }

    @discardableResult
    private func start(name: String?, seconds: Double, remember: Bool) -> Bool {
        switch controller.startTimer(name: name, seconds: seconds) {
        case .success(let timer):
            if remember { controller.rememberDuration(seconds) }
            entryError = nil
            selectedTimerID = timer.id
            refresh()
            return true
        case .failure(let error):
            entryError = error.message
            return false
        }
    }

    func togglePause(_ id: String) { controller.togglePause(id) }
    func addMinute(_ id: String) { controller.addMinute(id) }
    func cancel(_ id: String) { controller.cancel(id) }

    func togglePauseSelected() { selectedTimer.map { togglePause($0.id) } }
    func addMinuteSelected() { selectedTimer.map { addMinute($0.id) } }
    func cancelSelected() { selectedTimer.map { cancel($0.id) } }

    func restartFinished(_ id: String) { controller.restartFinished(id) }
    func extendFinished(_ id: String) { controller.extendFinished(id) }
    func dismissFinished(_ id: String) { controller.dismissFinished(id) }

    // MARK: Stopwatch

    func toggleStopwatch() { controller.toggleStopwatch() }
    func lap() { controller.lapStopwatch() }
    func resetStopwatch() { controller.resetStopwatch() }

    /// Lap or Reset, whichever the left button shows.
    func lapOrReset() {
        if book.stopwatch?.isPaused == false { lap() } else { resetStopwatch() }
    }

    func copyLaps() {
        let laps = book.stopwatch?.laps ?? []
        guard !laps.isEmpty else { return }
        copy(LapStats(laps: laps).copyText)
    }

    /// Hundredths, or whole seconds under Reduce Motion or in Low Power Mode.
    var stopwatchPrecision: Duration { reduceMotion || lowPower ? .seconds(1) : .milliseconds(10) }

    // MARK: Focus

    func startFocus() { controller.startPomodoro() }
    func skipPhase() { controller.skipPomodoroPhase() }
    func stopFocus() { controller.stopPomodoro() }

    /// The four Pomodoro lengths, read and written through the existing setting keys.
    func pomodoroValue(_ key: SettingKey<Int>) -> Int { settings.get(key) }

    func setPomodoroValue(_ key: SettingKey<Int>, _ value: Int) {
        settings.set(key, value)
        pomodoroConfig = controller.pomodoroConfig
    }

    // MARK: Schedule

    /// The Schedule tab appeared or went away. While visible (and granted) the model holds the
    /// calendar store observer and a permission observer; otherwise neither exists.
    func setScheduleVisible(_ visible: Bool) {
        isScheduleVisible = visible
        if visible {
            if permissionToken == nil {
                permissionToken = controller.context.permissions.observe { [weak self] permission, _ in
                    guard permission == .calendar else { return }
                    self?.refreshSchedule()
                }
            }
            refreshSchedule()
        } else {
            calendarToken?.cancel()
            calendarToken = nil
            permissionToken?.cancel()
            permissionToken = nil
        }
    }

    /// Re-reads access and the next events (on appear, on store changes, each minute).
    func refreshSchedule() {
        scheduleAccess = controller.scheduleAccess
        scheduleGeneration += 1   // an answer still out from an earlier call is dropped
        guard isScheduleVisible, scheduleAccess == .granted else {
            calendarToken?.cancel()
            calendarToken = nil
            events = []
            return
        }
        if calendarToken == nil {
            calendarToken = controller.deps.calendar.observeChanges { [weak self] in self?.refreshSchedule() }
        }
        let generation = scheduleGeneration
        controller.loadUpcomingSchedule { [weak self] loaded in
            guard let self, generation == self.scheduleGeneration else { return }
            self.events = loaded
        }
    }

    private var scheduleGeneration = 0

    var holdsCalendarObserver: Bool { calendarToken != nil }

    func requestCalendarAccess() { controller.requestCalendarAccess() }
    func openPrivacySettings() { controller.openCalendarPrivacySettings() }
    func open(_ event: CalendarEvent) { controller.open(event) }
    func openCalendar() { controller.openCalendarApp() }

    /// The event shown on the Up next card: the one in progress, else the next timed one,
    /// else the first all-day one.
    var upNext: CalendarEvent? {
        let t = now()
        let timed = events.filter { !$0.isAllDay }
        return timed.first { $0.start <= t && $0.end > t } ?? timed.first { $0.start > t } ?? events.first
    }

    /// Agenda sections: today, then tomorrow.
    var agenda: [(title: String, events: [CalendarEvent])] {
        let t = now()
        let today = events.filter { calendar.isDate($0.start, inSameDayAs: t) || $0.start < t }
        let tomorrow = events.filter { !(calendar.isDate($0.start, inSameDayAs: t) || $0.start < t) }
        return [("Today", today), ("Tomorrow", tomorrow)].filter { !$0.1.isEmpty }
    }

    // MARK: Footer

    /// The footer's context line for the current tab.
    var footerContext: String {
        switch tab {
        case .timers:
            let running = book.timers.filter { !$0.isPaused }.count
            if book.timers.isEmpty { return "No timers" }
            return running == book.timers.count
                ? (running == 1 ? "1 timer running" : "\(running) timers running")
                : "\(book.timers.count) timers, \(book.timers.count - running) paused"
        case .stopwatch:
            guard let stopwatch = book.stopwatch else { return "Stopwatch reset" }
            let laps = stopwatch.laps.count
            let state = stopwatch.isPaused ? "Paused" : "Running"
            return laps == 0 ? state : "\(state), \(laps == 1 ? "1 lap" : "\(laps) laps")"
        case .focus:
            guard let phase = book.pomodoro else { return "Focus is off" }
            return "\(phase.phase.title), session \(phase.sessionInCycle) of \(phase.cycleLength)"
        case .schedule:
            switch scheduleAccess {
            case .granted: return "Read only. qalm never changes events"
            case .notDetermined: return "Calendar access not asked yet"
            case .denied: return "Calendar access is off"
            }
        }
    }
}
