import AppKit
import EventKit
import Foundation
import QalmCore
import UserNotifications

// MARK: Settings keys

extension SettingKey where Value == TimerBook {
    /// Running timers, the stopwatch and the Pomodoro, as absolute dates (spec 10.1).
    static var timeTimers: SettingKey<TimerBook> { SettingKey<TimerBook>("time.timers", default: TimerBook()) }
}

extension SettingKey where Value == FocusLedger {
    /// Focus time per day, the last 90 days (Plan & time, Focus tab).
    static var timeFocusLedger: SettingKey<FocusLedger> { SettingKey<FocusLedger>("time.focusLedger", default: FocusLedger()) }
}

extension SettingKey where Value == [Double] {
    /// The last six custom timer lengths in seconds, newest first (Plan & time, Timers tab).
    static var timeRecentDurations: SettingKey<[Double]> { SettingKey<[Double]>("time.recentDurations", default: []) }
}

extension SettingKey where Value == String {
    /// The Plan & time tab shown last: `timers`, `stopwatch`, `focus` or `schedule`.
    static var timePanelTab: SettingKey<String> { SettingKey<String>("time.panel.tab", default: "timers") }

    /// System sound played when a timer finishes; `""` is none.
    static var timeSound: SettingKey<String> { SettingKey<String>("time.sound", default: "Glass") }
}

extension SettingKey where Value == Int {
    static var pomodoroFocusMinutes: SettingKey<Int> { SettingKey<Int>("time.pomodoro.focusMinutes", default: 25) }
    static var pomodoroShortBreakMinutes: SettingKey<Int> { SettingKey<Int>("time.pomodoro.shortBreakMinutes", default: 5) }
    static var pomodoroLongBreakMinutes: SettingKey<Int> { SettingKey<Int>("time.pomodoro.longBreakMinutes", default: 15) }
    static var pomodoroLongBreakEvery: SettingKey<Int> { SettingKey<Int>("time.pomodoro.longBreakEvery", default: 4) }
}

extension SettingKey where Value == Bool {
    /// Opt-in `calendar.next` activity (default off, spec C14).
    static var timeCalendarActivity: SettingKey<Bool> { SettingKey<Bool>("time.calendarActivity", default: false) }
}

/// Calendar colours as `#RRGGBB` strings, so `CalendarEvent` stays a plain value.
enum CalendarColor {
    static func hex(from color: CGColor) -> String? {
        guard let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }

    /// Parses `#RRGGBB` (or `RRGGBB`); nil for anything else.
    static func rgb(_ hex: String?) -> (red: Double, green: Double, blue: Double)? {
        guard var text = hex?.trimmingCharacters(in: .whitespaces) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}

// MARK: Seams

/// Plays the finish sound. Injected so tests are silent.
@MainActor protocol SoundPlaying: AnyObject {
    /// `name` is a system sound name such as `Glass`; empty means none.
    func play(named name: String)
}

/// Delivers a user notification when nobody is listening on the activity bus.
@MainActor protocol UserNotifying: AnyObject {
    /// `onUndeliverable` runs (on the main actor) when macOS will not show the notification:
    /// permission denied or no bundle. The caller then falls back to an in-app notice.
    func notify(title: String, body: String, onUndeliverable: @escaping @MainActor () -> Void)
}

/// Opens a meeting link or Calendar.
@MainActor protocol URLOpening: AnyObject {
    func open(_ url: URL)
}

/// Read-only calendar access. The live implementation creates its `EKEventStore` on first use,
/// and the controller calls it only while access is granted (spec 6.6 item 14).
@MainActor protocol CalendarProviding: AnyObject {
    /// Blocks the caller while EventKit answers. Only for the command bar and the panel; the
    /// calendar activity uses `fetchEvents`.
    func events(from: Date, to: Date) -> [CalendarEvent]
    /// Fetches off the main thread and calls `deliver` on the main actor with the result. A fake
    /// may deliver at once (the default does).
    func fetchEvents(from: Date, to: Date, deliver: @escaping @MainActor ([CalendarEvent]) -> Void)
    /// Calls `onChange` when the event store reports changes (`EKEventStoreChanged`).
    func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken
}

extension CalendarProviding {
    func fetchEvents(from: Date, to: Date, deliver: @escaping @MainActor ([CalendarEvent]) -> Void) {
        deliver(events(from: from, to: to))
    }
}

/// Everything the time controller needs from the outside world, so tests can replace all of it.
@MainActor struct TimeDependencies {
    var scheduler: any OneShotScheduling
    var clock: @Sendable () -> Date
    var sound: any SoundPlaying
    var notifier: any UserNotifying
    var opener: any URLOpening
    var calendar: any CalendarProviding
    var calendarSystem: Calendar

    static func live() -> TimeDependencies {
        TimeDependencies(scheduler: RunLoopScheduler(), clock: { Date() }, sound: SystemSoundPlayer(),
                         notifier: SystemNotifier(), opener: WorkspaceOpener(), calendar: EventKitCalendar(),
                         calendarSystem: .current)
    }
}

// MARK: Live implementations

/// Names of the sounds in `/System/Library/Sounds`, for the Settings picker.
enum TimeSounds {
    static let names = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop",
                        "Purr", "Sosumi", "Submarine", "Tink"]
}

@MainActor final class SystemSoundPlayer: SoundPlaying {
    private var current: NSSound?

    func play(named name: String) {
        guard !name.isEmpty, let sound = NSSound(named: NSSound.Name(name)) else { return }
        current = sound
        sound.play()
    }
}

@MainActor final class WorkspaceOpener: URLOpening {
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

/// User notifications for a finished timer while the Island is off. Authorization is asked the
/// first time a notification is needed, and nothing touches `UNUserNotificationCenter` in a
/// process without a bundle identifier (it traps there, as in unbundled test runs).
@MainActor final class SystemNotifier: UserNotifying {
    func notify(title: String, body: String, onUndeliverable: @escaping @MainActor () -> Void) {
        guard Bundle.main.bundleIdentifier != nil else { onUndeliverable(); return }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                let granted = (try? await center.requestAuthorization(options: [.alert])) ?? false
                status = granted ? .authorized : .denied
            }
            guard status == .authorized || status == .provisional else { onUndeliverable(); return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: "qalm.time.\(UUID().uuidString)", content: content, trigger: nil)
            do { try await center.add(request) } catch { onUndeliverable() }
        }
    }
}

/// What `EventKitCalendar` needs from EventKit. Called only on its queue, so the store is created,
/// read and observed off the main thread.
protocol CalendarEventSource: AnyObject, Sendable {
    func events(from: Date, to: Date) -> [CalendarEvent]
    /// Calls `handler` (on any thread) when the store changes; returns the call that stops it.
    func addChangeHandler(_ handler: @escaping @Sendable () -> Void) -> @Sendable () -> Void
}

/// The real `EKEventStore`, created on first use.
final class EventKitSource: CalendarEventSource, @unchecked Sendable {
    private var store: EKEventStore?

    private func ensureStore() -> EKEventStore {
        if let store { return store }
        let created = EKEventStore()
        store = created
        return created
    }

    func events(from: Date, to: Date) -> [CalendarEvent] {
        let store = ensureStore()
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            if event.status == .canceled { return nil }
            if event.attendees?.first(where: { $0.isCurrentUser })?.participantStatus == .declined { return nil }
            let start = event.startDate ?? from
            let id = "\(event.eventIdentifier ?? event.title ?? "event")@\(Int(start.timeIntervalSince1970))"
            return CalendarEvent(id: id, title: event.title ?? "Untitled", start: start,
                                 end: event.endDate ?? start, isAllDay: event.isAllDay,
                                 calendarName: event.calendar?.title ?? "", location: event.location,
                                 notes: event.notes, url: event.url,
                                 colorHex: event.calendar?.cgColor.flatMap(CalendarColor.hex(from:)))
        }
    }

    func addChangeHandler(_ handler: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: ensureStore(), queue: nil) { _ in handler() }
        nonisolated(unsafe) let unsafeObserver = observer
        return { NotificationCenter.default.removeObserver(unsafeObserver) }
    }
}

/// Turns a burst of "the store changed" calls into one `fire` after `delay`. The first call starts
/// the wait; the rest during it are absorbed. Nothing is scheduled while nothing changes.
@MainActor final class ChangeCoalescer {
    /// Schedules a block after a delay and returns its cancel. Injectable so tests fire it by hand.
    typealias Schedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> @MainActor () -> Void

    static let liveSchedule: Schedule = { delay, block in
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            block()
        }
        return { task.cancel() }
    }

    private let delay: Duration
    private let schedule: Schedule
    private let fire: @MainActor () -> Void
    private var cancelPending: (@MainActor () -> Void)?

    init(delay: Duration = .seconds(1), schedule: @escaping Schedule = ChangeCoalescer.liveSchedule,
         fire: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.schedule = schedule
        self.fire = fire
    }

    func noteChange() {
        guard cancelPending == nil else { return }
        cancelPending = schedule(delay) { [weak self] in
            self?.cancelPending = nil
            self?.fire()
        }
    }

    func cancel() {
        cancelPending?()
        cancelPending = nil
    }
}

/// EventKit behind `CalendarProviding`. Every EventKit call (creating the store, fetching, observing)
/// runs on one serial queue, never on the main thread; results come back to the main actor, and
/// bursts of store changes arrive as one call a second later. Nothing exists until `events`,
/// `fetchEvents` or `observeChanges` is first called, and the controller only calls those with
/// access granted.
@MainActor final class EventKitCalendar: CalendarProviding {
    private let source: any CalendarEventSource
    private let queue = DispatchQueue(label: "dev.qalm.time.eventkit", qos: .utility)
    private let coalesceDelay: Duration
    private let coalesceSchedule: ChangeCoalescer.Schedule

    init(source: any CalendarEventSource = EventKitSource(), coalesce: Duration = .seconds(1),
         schedule: @escaping ChangeCoalescer.Schedule = ChangeCoalescer.liveSchedule) {
        self.source = source
        self.coalesceDelay = coalesce
        self.coalesceSchedule = schedule
    }

    func events(from: Date, to: Date) -> [CalendarEvent] {
        let source = self.source
        return queue.sync { source.events(from: from, to: to) }
    }

    func fetchEvents(from: Date, to: Date, deliver: @escaping @MainActor ([CalendarEvent]) -> Void) {
        let source = self.source
        queue.async {
            let fetched = source.events(from: from, to: to)
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(fetched) } }
        }
    }

    /// Only touched on `queue`: the call that removes the store observer once it is installed.
    private final class Removal: @unchecked Sendable {
        var remove: (@Sendable () -> Void)?
    }

    func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        let coalescer = ChangeCoalescer(delay: coalesceDelay, schedule: coalesceSchedule, fire: onChange)
        let removal = Removal()
        let source = self.source
        queue.async {
            // Registration and removal run on this one queue, in order, so a cancel never races it.
            removal.remove = source.addChangeHandler {
                DispatchQueue.main.async { MainActor.assumeIsolated { coalescer.noteChange() } }
            }
        }
        return ObservationToken { [queue] in
            queue.async {
                removal.remove?()
                removal.remove = nil
            }
            performOnMain { coalescer.cancel() }
        }
    }
}
