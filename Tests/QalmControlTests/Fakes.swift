import AppKit
import Foundation
import QalmCore
@testable import QalmControl

// MARK: - AppContext fakes

@MainActor final class MemorySettings: SettingsStoring {
    private var values: [String: any Sendable] = [:]
    private var observers: [String: [(id: Int, run: @MainActor () -> Void)]] = [:]
    private var nextID = 0

    func get<V>(_ key: SettingKey<V>) -> V { (values[key.name] as? V) ?? key.defaultValue }

    func set<V>(_ key: SettingKey<V>, _ value: V) {
        guard get(key) != value else { return }
        values[key.name] = value
        observers[key.name]?.forEach { $0.run() }
    }

    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        observers[key.name, default: []].append((id, { [weak self] in
            guard let self else { return }
            onChange(self.get(key))
        }))
        return ObservationToken { [weak self] in
            MainActor.assumeIsolated { self?.observers[key.name]?.removeAll { $0.id == id } }
        }
    }

    func observerCount(_ name: String) -> Int { observers[name]?.count ?? 0 }
}

@MainActor final class FakeHotkeys: HotkeyRegistering {
    private(set) var descriptors: [HotkeyDescriptor] = []
    private var handlers: [HotkeyID: @MainActor () -> Void] = [:]
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {
        descriptors.append(descriptor)
        handlers[descriptor.id] = handler
    }
    func fire(_ id: HotkeyID) { handlers[id]?() }
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { descriptors.map { ($0, .unbound) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor final class MockPermissions: PermissionChecking {
    var statuses: [Permission: PermissionStatus] = [:]
    func status(_ permission: Permission) -> PermissionStatus { statuses[permission] ?? .granted }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class MockConfirm: ConfirmationPresenting {
    var answer = false
    var requests: [ConfirmationRequest] = []
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        requests.append(request)
        return answer
    }
}

@MainActor final class MockKeystrokes: KeystrokePosting {
    var posted: [SyntheticKeystroke] = []
    var error: (any Error)?
    var hostVisibleAtPost: (@MainActor () -> Bool)?
    var visibleWhenPosted: [Bool] = []
    func post(_ keystroke: SyntheticKeystroke) throws {
        visibleWhenPosted.append(hostVisibleAtPost?() ?? false)
        if let error { throw error }
        posted.append(keystroke)
    }
}

@MainActor final class MockHost: CommandBarHosting {
    var isVisible = true
    var hideCount = 0
    var prefills: [String?] = []
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) { isVisible = true; prefills.append(prefill) }
    func hide() { isVisible = false; hideCount += 1 }
}

@MainActor final class MockScripts: ScriptRunning {
    var outcomes: [String: ScriptOutcome] = [:]
    var ran: [String] = []
    func run(_ source: String) -> ScriptOutcome {
        ran.append(source)
        return outcomes[source] ?? .ok("")
    }
}

@MainActor final class MockProcesses: ProcessLaunching {
    var launched: [(String, [String])] = []
    func launch(_ path: String, arguments: [String]) throws { launched.append((path, arguments)) }
}

@MainActor final class MockNotifier: UserNotifying {
    var reports: [(title: String, message: String, permission: Permission?)] = []
    func report(title: String, message: String, settingsFor permission: Permission?) {
        reports.append((title, message, permission))
    }
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode: Bool { false }
    var isScreenAsleepOrLocked: Bool { false }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

/// Records posts and ends; `current` holds what is live.
@MainActor final class RecordingActivities: ActivityPosting {
    private(set) var posted: [Activity] = []
    private(set) var ended: [String] = []
    private(set) var current: [Activity] = []
    func post(_ activity: Activity) {
        posted.append(activity)
        current.removeAll { $0.id == activity.id }
        current.append(activity)
    }
    func end(id: String) {
        ended.append(id)
        current.removeAll { $0.id == id }
    }
    func observe(_ onChange: @escaping @MainActor (ActivityEvent) -> Void) -> ObservationToken { ObservationToken {} }
    func isLive(_ id: String) -> Bool { current.contains { $0.id == id } }
}

// MARK: - Control fakes

/// Manual clock and one-shot scheduler: `advance(by:)` moves time and fires what is due.
@MainActor final class ManualClock: OneShotScheduling {
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var pending: [(id: Int, at: Date, body: @MainActor () -> Void)] = []
    private var nextID = 0
    private(set) var scheduledDelays: [Double] = []

    var pendingCount: Int { pending.count }

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        scheduledDelays.append(seconds)
        pending.append((id, now.addingTimeInterval(seconds), body))
        return ObservationToken { [weak self] in
            MainActor.assumeIsolated { self?.pending.removeAll { $0.id == id } }
        }
    }

    /// Fires every pending callback now, due or not (a timer firing early).
    func fireAll() {
        let entries = pending
        pending.removeAll()
        entries.forEach { $0.body() }
    }

    /// Moves the clock; fires due callbacks in order (they may schedule more).
    func advance(by seconds: Double, firing: Bool = true) {
        now = now.addingTimeInterval(seconds)
        guard firing else { return }
        while let index = pending.indices.filter({ pending[$0].at <= now }).min(by: { pending[$0].at < pending[$1].at }) {
            let entry = pending.remove(at: index)
            entry.body()
        }
    }
}

@MainActor final class FakeAssertions: PowerAssertionHolding {
    private(set) var held: Bool?          // nil: none; else display flag
    private(set) var acquireCount = 0
    private(set) var releaseCount = 0
    var refuse = false
    var isHeld: Bool { held != nil }
    func acquire(display: Bool, reason: String) -> Bool {
        acquireCount += 1
        guard !refuse else { return false }
        held = display
        return true
    }
    func release() {
        if held != nil { releaseCount += 1 }
        held = nil
    }
}

@MainActor final class FakeBattery: BatteryMonitoring {
    var isOnBattery = false
    var percent: Int? = 80
    private var handlers: [Int: @MainActor () -> Void] = [:]
    private var nextID = 0
    var observerCount: Int { handlers.count }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        handlers[id] = onChange
        return ObservationToken { [weak self] in MainActor.assumeIsolated { _ = self?.handlers.removeValue(forKey: id) } }
    }
    /// Simulates a power notification.
    func set(onBattery: Bool, percent: Int?) {
        isOnBattery = onBattery
        self.percent = percent
        handlers.values.forEach { $0() }
    }
}

@MainActor final class FakeAudio: AudioSystem {
    struct State {
        var volume: Double?
        var muted: Bool?
        var muteSettable = true
        var volumeSettable = true
    }
    var deviceList: [AudioDevice] = []
    var defaults: [AudioScope: UInt32] = [:]
    var state: [String: State] = [:]          // "<id>.<scope>"
    private(set) var writes: [String] = []
    var refuseDefault = false

    static func key(_ id: UInt32, _ scope: AudioScope) -> String { "\(id).\(scope.rawValue)" }

    func devices() -> [AudioDevice] { deviceList }
    func defaultDevice(_ scope: AudioScope) -> UInt32? { defaults[scope] }
    func setDefaultDevice(_ id: UInt32, _ scope: AudioScope) -> Bool {
        writes.append("default.\(scope.rawValue)=\(id)")
        guard !refuseDefault else { return false }
        defaults[scope] = id
        return true
    }
    func volume(of id: UInt32, _ scope: AudioScope) -> Double? { state[Self.key(id, scope)]?.volume }
    func setVolume(_ value: Double, of id: UInt32, _ scope: AudioScope) -> Bool {
        let k = Self.key(id, scope)
        guard state[k]?.volume != nil, state[k]?.volumeSettable == true else { return false }
        writes.append("volume.\(k)=\(value)")
        state[k]?.volume = value
        return true
    }
    func isMuted(_ id: UInt32, _ scope: AudioScope) -> Bool? { state[Self.key(id, scope)]?.muted }
    func canSetMute(_ id: UInt32, _ scope: AudioScope) -> Bool {
        let s = state[Self.key(id, scope)]
        return s?.muted != nil && s?.muteSettable == true
    }
    func setMuted(_ muted: Bool, _ id: UInt32, _ scope: AudioScope) -> Bool {
        let k = Self.key(id, scope)
        guard canSetMute(id, scope) else { return false }
        writes.append("mute.\(k)=\(muted)")
        state[k]?.muted = muted
        return true
    }

    /// Speakers (1, output), USB mic without a mute control (2, input), headset (3, both).
    static func standard() -> FakeAudio {
        let audio = FakeAudio()
        audio.deviceList = [
            AudioDevice(id: 1, name: "MacBook Air Speakers", uid: "spk", hasOutput: true, hasInput: false),
            AudioDevice(id: 2, name: "USB Mic", uid: "usb", hasOutput: false, hasInput: true),
            AudioDevice(id: 3, name: "AirPods Pro", uid: "pods", hasOutput: true, hasInput: true),
            AudioDevice(id: 4, name: "Aggregate", uid: "agg", hasOutput: false, hasInput: false),
        ]
        audio.defaults = [.output: 1, .input: 3]
        audio.state = [
            key(1, .output): State(volume: 0.5, muted: false),
            key(3, .output): State(volume: 0.3, muted: false),
            key(3, .input): State(volume: 0.8, muted: false),
            key(2, .input): State(volume: 0.6, muted: nil),
        ]
        return audio
    }
}

@MainActor final class FakeGamma: GammaControlling {
    var displayList = [DimDisplay(id: 1, name: "Built-in Display", isMain: true),
                       DimDisplay(id: 2, name: "LG UltraFine", isMain: false)]
    var pointer: UInt32? = 1
    /// Current factor per display; absent = ColorSync default.
    private(set) var factors: [UInt32: Double] = [:]
    private(set) var applyCount = 0
    /// `restoreAll` calls.
    private(set) var restoreCount = 0
    /// Displays restored one at a time, in order.
    private(set) var restoredDisplays: [UInt32] = []
    var refuse = false

    func displays() -> [DimDisplay] { displayList }
    func displayUnderPointer() -> UInt32? { pointer }
    func apply(factor: Double, to display: UInt32) -> Bool {
        applyCount += 1
        guard !refuse else { return false }
        factors[display] = factor
        return true
    }
    func restore(_ display: UInt32) {
        restoredDisplays.append(display)
        factors.removeValue(forKey: display)
    }
    func restoreAll() {
        restoreCount += 1
        factors.removeAll()
    }
    /// What the window server does on wake or a display change.
    func reset() { factors.removeAll() }
}

/// Records what the feature asks of the panel window; opens no window.
@MainActor final class FakePanelPresenter: ControlPanelPresenting {
    private(set) var isVisible = false
    var onClosed: (@MainActor () -> Void)?
    private(set) var shows: [ControlPanelPlacement] = []
    private(set) var closeCount = 0
    private(set) var dismissCount = 0
    private(set) var tearDownCount = 0

    func show(_ placement: ControlPanelPlacement) {
        isVisible = true
        shows.append(placement)
    }

    func close() {
        guard isVisible else { return }
        isVisible = false
        closeCount += 1
        onClosed?()
    }

    func dismiss() {
        dismissCount += 1
        close()
    }

    func tearDown() {
        close()
        tearDownCount += 1
    }
}

// MARK: - Harness

@MainActor final class ControlHarness {
    let settings = MemorySettings()
    let hotkeys = FakeHotkeys()
    let permissions = MockPermissions()
    let confirm = MockConfirm()
    let keys = MockKeystrokes()
    let host = MockHost()
    let scripts = MockScripts()
    let processes = MockProcesses()
    let notifier = MockNotifier()
    let power = FakePower()
    let activities = RecordingActivities()
    let notices = RecordingNoticePresenter()
    let verbs: VerbRegistry
    let clock = ManualClock()
    let assertions = FakeAssertions()
    let battery = FakeBattery()
    let audio = FakeAudio.standard()
    let gamma = FakeGamma()
    let center = NotificationCenter()
    let workspaceCenter = NotificationCenter()
    let hub = FakeSensorHub()
    let panel = FakePanelPresenter()
    let dark = Flag()
    let context: AppContext
    let feature: ControlFeature

    init(micGainStore: any MicGainStoring = InMemoryMicGainStore()) {
        verbs = VerbRegistry(settings: settings)
        context = AppContext(hotkeys: hotkeys, settings: settings, secrets: FakeSecrets(),
                             permissions: permissions, commandBar: host, confirm: confirm,
                             keystrokes: keys, pasteboardGuard: PasteboardGuard(),
                             fileSearch: FakeFileSearch(), power: power, log: Log(),
                             sensors: hub, activities: activities, verbs: verbs, notices: notices, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
        let clock = clock
        let panel = panel
        let dark = dark
        let deps = ControlDependencies(
            assertions: assertions, battery: battery, audio: audio, gamma: gamma, scheduler: clock,
            scripts: scripts, processes: processes, notifier: notifier, now: { clock.now },
            notificationCenter: center, workspaceCenter: workspaceCenter,
            systemSettleDelay: .milliseconds(1),
            isDarkMode: { dark.value },
            makePanel: { _ in panel },
            micGainStore: micGainStore,
            // A status stays until the panel closes (the clearing is tested with its own model).
            statusSleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        feature = ControlFeature(context: context, dependencies: deps)
    }

    /// Starts the feature and opens the panel; returns its model.
    @discardableResult func openPanel(part: ControlPart? = nil) -> ControlPanelModel {
        if !feature.isRunning { feature.start() }
        feature.showPanel(.centered, part: part)
        return feature.panelModel!
    }

    func provider(_ id: String) -> any CommandProvider {
        feature.commandProviders.first { $0.id == id }!
    }

    func commandContext(_ text: String = "") -> CommandContext {
        CommandContext(query: CommandQuery(text: text, sequence: 1), host: host, targetApp: nil)
    }
}

/// Collects every snapshot a provider yields for a query.
@MainActor func collect(_ provider: any CommandProvider, _ text: String) async -> [[CommandItem]] {
    var snapshots: [[CommandItem]] = []
    for await items in provider.results(for: CommandQuery(text: text, sequence: 1)) {
        snapshots.append(items)
    }
    return snapshots
}

/// The rows of the first snapshot (empty when none).
@MainActor func rows(_ provider: any CommandProvider, _ text: String) async -> [CommandItem] {
    await collect(provider, text).first ?? []
}

@MainActor final class Flag {
    var value = false
}

func isDismiss(_ outcome: CommandOutcome) -> Bool {
    if case .dismiss = outcome { return true }
    return false
}
