import Foundation
import QalmCore
import Testing
@testable import QalmTime

/// A flag a token's `@Sendable` cancel closure can set.
final class CancelFlag: @unchecked Sendable {
    var cancelled = false
}

/// A clock tests move by hand.
final class TestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)) { self.now = now }
    func advance(_ seconds: Double) { now = now.addingTimeInterval(seconds) }
}

/// One-shot scheduler tests drive by hand. Nothing runs by itself.
@MainActor final class FakeScheduler: OneShotScheduling {
    final class Entry: @unchecked Sendable {
        let delay: Double
        let body: @MainActor () -> Void
        var cancelled = false
        var fired = false
        init(delay: Double, body: @escaping @MainActor () -> Void) {
            self.delay = delay
            self.body = body
        }
    }

    private(set) var entries: [Entry] = []
    var pending: [Entry] { entries.filter { !$0.cancelled && !$0.fired } }

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        let entry = Entry(delay: seconds, body: body)
        entries.append(entry)
        return ObservationToken { entry.cancelled = true }
    }

    /// Runs the one armed callback.
    func fire() {
        guard let entry = pending.first else { return }
        entry.fired = true
        entry.body()
    }
}

@MainActor final class FakeSettings: SettingsStoring {
    private var values: [String: Any] = [:]
    private var handlers: [String: [(flag: CancelFlag, call: @MainActor (Any) -> Void)]] = [:]
    private(set) var writes: [String] = []

    func get<V>(_ key: SettingKey<V>) -> V {
        (values[key.name] as? V) ?? key.defaultValue
    }

    func set<V>(_ key: SettingKey<V>, _ value: V) {
        if get(key) == value { return }
        values[key.name] = value
        writes.append(key.name)
        for handler in handlers[key.name] ?? [] where !handler.flag.cancelled { handler.call(value) }
    }

    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        let flag = CancelFlag()
        handlers[key.name, default: []].append((flag, { any in
            if let value = any as? V { onChange(value) }
        }))
        return ObservationToken { flag.cancelled = true }
    }

    func observerCount(_ name: String) -> Int {
        (handlers[name] ?? []).filter { !$0.flag.cancelled }.count
    }
}

@MainActor final class FakeHotkeys: HotkeyRegistering {
    private(set) var declared: [HotkeyDescriptor] = []
    private(set) var handlers: [HotkeyID: @MainActor () -> Void] = [:]
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {
        declared.append(descriptor)
        handlers[descriptor.id] = handler
    }
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { [] }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor final class FakePermissions: PermissionChecking {
    var statuses: [Permission: PermissionStatus] = [:]
    private(set) var requests: [Permission] = []
    private(set) var openedSettings: [Permission] = []
    private var handlers: [(flag: CancelFlag, call: @MainActor (Permission, PermissionStatus) -> Void)] = []

    func status(_ permission: Permission) -> PermissionStatus { statuses[permission] ?? .notDetermined }
    func request(_ permission: Permission) { requests.append(permission) }
    func openSystemSettings(for permission: Permission) { openedSettings.append(permission) }

    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken {
        let flag = CancelFlag()
        handlers.append((flag, onChange))
        return ObservationToken { flag.cancelled = true }
    }

    var observerCount: Int { handlers.filter { !$0.flag.cancelled }.count }

    /// The user answered the prompt.
    func answer(_ permission: Permission, _ status: PermissionStatus) {
        statuses[permission] = status
        for handler in handlers where !handler.flag.cancelled { handler.call(permission, status) }
    }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) {}
    func hide() {}
    var isVisible: Bool { false }
}

@MainActor final class FakeConfirm: ConfirmationPresenting {
    func confirm(_ request: ConfirmationRequest) async -> Bool { false }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    func post(_ keystroke: SyntheticKeystroke) throws {}
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> {
        AsyncStream { $0.finish() }
    }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource { .ac }
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    private var handlers: [(flag: CancelFlag, call: @MainActor () -> Void)] = []

    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        let flag = CancelFlag()
        handlers.append((flag, onChange))
        return ObservationToken { flag.cancelled = true }
    }

    var observerCount: Int { handlers.filter { !$0.flag.cancelled }.count }
    /// Simulates a wake or any power change.
    func fire() { for handler in handlers where !handler.flag.cancelled { handler.call() } }
}

@MainActor final class FakeSound: SoundPlaying {
    private(set) var played: [String] = []
    func play(named name: String) { played.append(name) }
}

@MainActor final class FakeNotifier: UserNotifying {
    private(set) var notifications: [(title: String, body: String)] = []
    /// False simulates notifications denied in System Settings.
    var deliverable = true
    func notify(title: String, body: String, onUndeliverable: @escaping @MainActor () -> Void) {
        notifications.append((title, body))
        if !deliverable { onUndeliverable() }
    }
}

@MainActor final class FakeOpener: URLOpening {
    private(set) var opened: [URL] = []
    func open(_ url: URL) { opened.append(url) }
}

@MainActor final class FakeCalendar: CalendarProviding {
    var events: [CalendarEvent] = []
    private(set) var fetches: [(from: Date, to: Date)] = []
    private(set) var observeCalls = 0
    private var handlers: [(flag: CancelFlag, call: @MainActor () -> Void)] = []
    /// When true, `fetchEvents` keeps its answer until `deliverHeld`, like a fetch that is still out.
    var holdDeliveries = false
    private(set) var held: [(events: [CalendarEvent], deliver: @MainActor ([CalendarEvent]) -> Void)] = []

    private func events(from: Date, to: Date) -> [CalendarEvent] {
        fetches.append((from, to))
        return events.filter { $0.start < to && $0.end > from }
    }

    func fetchEvents(from: Date, to: Date, deliver: @escaping @MainActor ([CalendarEvent]) -> Void) {
        let answer = events(from: from, to: to)
        if holdDeliveries { held.append((answer, deliver)) } else { deliver(answer) }
    }

    /// Delivers the held fetch at `index` (the answer as it was when the fetch started).
    func deliverHeld(_ index: Int) { held[index].deliver(held[index].events) }

    func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        observeCalls += 1
        let flag = CancelFlag()
        handlers.append((flag, onChange))
        return ObservationToken { flag.cancelled = true }
    }

    var activeObservers: Int { handlers.filter { !$0.flag.cancelled }.count }
    func storeChanged() { for handler in handlers where !handler.flag.cancelled { handler.call() } }
    /// Whether EventKit was touched at all.
    var wasTouched: Bool { !fetches.isEmpty || observeCalls > 0 }
}

/// A full set of fakes around one `TimeController`.
@MainActor final class TimeHarness {
    let settings = FakeSettings()
    let permissions = FakePermissions()
    let power = FakePower()
    let scheduler = FakeScheduler()
    let activityScheduler = FakeScheduler()
    let center: ActivityCenter
    let sound = FakeSound()
    let notifier = FakeNotifier()
    let notices = RecordingNoticePresenter()
    let opener = FakeOpener()
    let calendar = FakeCalendar()
    let clock = TestClock()
    let hotkeys = FakeHotkeys()
    let context: AppContext
    let controller: TimeController
    let feature: TimeFeature
    private var listener: ObservationToken?
    private(set) var events: [ActivityEvent] = []

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// - Parameter listening: attach an activity listener, as the Island does when it is on.
    init(listening: Bool = true, start: Bool = true) {
        center = ActivityCenter(scheduler: activityScheduler)
        context = AppContext(hotkeys: hotkeys, settings: settings, secrets: FakeSecrets(),
                             permissions: permissions, commandBar: FakeCommandBar(), confirm: FakeConfirm(),
                             keystrokes: FakeKeystrokes(), pasteboardGuard: PasteboardGuard(),
                             fileSearch: FakeFileSearch(), power: power, log: Log(), activities: center, notices: notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
        let clock = clock
        let dependencies = TimeDependencies(scheduler: scheduler, clock: { clock.now }, sound: sound,
                                            notifier: notifier, opener: opener, calendar: calendar,
                                            calendarSystem: Self.utc)
        feature = TimeFeature(context: context, dependencies: dependencies)
        controller = feature.controller
        if listening { listen() }
        if start { controller.start() }
    }

    func listen() {
        listener = center.observe { [weak self] event in self?.events.append(event) }
    }

    func stopListening() {
        listener?.cancel()
        listener = nil
    }

    func activity(_ id: String) -> Activity? { center.current.first { $0.id == id } }
    var activityIDs: [String] { center.current.map(\.id) }

    func advance(_ seconds: Double) { clock.advance(seconds) }

    /// Moves the clock and runs the armed one-shot, as the run loop would.
    func advanceAndFire(_ seconds: Double) {
        clock.advance(seconds)
        scheduler.fire()
    }

    /// Runs an activity action by id.
    func run(_ action: String, on activityID: String) {
        guard let found = activity(activityID)?.actions.first(where: { $0.id == action }) else {
            Issue.record("No action \(action) on \(activityID)")
            return
        }
        found.run()
    }
}

