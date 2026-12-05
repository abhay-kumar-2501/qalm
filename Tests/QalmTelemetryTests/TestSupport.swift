import AppKit
import Foundation
import QalmCore
@testable import QalmTelemetry

// Fakes for the telemetry tests. Nothing here touches the real pasteboard, Keychain, system
// settings or the network.

@MainActor final class MemorySettings: SettingsStoring {
    private var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { (values[key.name] as? V) ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

@MainActor final class RecordingPasteboard: PasteboardWriting {
    private(set) var texts: [String] = []
    private(set) var images: [Data] = []
    func write(text: String) { texts.append(text) }
    func write(png: Data) { images.append(png) }
}

@MainActor final class RecordingActivities: ActivityPosting {
    private(set) var posted: [Activity] = []
    private(set) var ended: [String] = []
    var current: [Activity] { posted }
    func post(_ activity: Activity) { posted.append(activity) }
    func end(id: String) { ended.append(id) }
    func observe(_ onChange: @escaping @MainActor (ActivityEvent) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeConfirm: ConfirmationPresenting {
    var answer = true
    private(set) var requests: [ConfirmationRequest] = []
    func confirm(_ request: ConfirmationRequest) async -> Bool {
        requests.append(request)
        return answer
    }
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
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    private(set) var providers: [any CommandProvider] = []
    func register(_ provider: any CommandProvider) { providers.append(provider) }
    func unregister(providerID: String) { providers.removeAll { $0.id == providerID } }
    func show(prefill: String?) {}
    func hide() {}
    var isVisible: Bool { false }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor final class FakePermissions: PermissionChecking {
    func status(_ permission: Permission) -> PermissionStatus { .granted }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    func post(_ keystroke: SyntheticKeystroke) throws {}
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

struct FakeDisplayModes: DisplayModeProviding {
    var result: [DisplayDescription] = []
    func displays() -> [DisplayDescription] { result }
}

/// A runner that returns a canned output, or waits until cancelled.
final class FakeRunner: ProcessRunning, @unchecked Sendable {
    enum Behaviour { case output(ProcessOutput), hang, throwing(any Error) }
    private let lock = NSLock()
    private var _behaviour: Behaviour
    private var _calls: [(String, [String])] = []
    private var _cancelled = 0

    init(_ behaviour: Behaviour) { _behaviour = behaviour }

    var calls: [(String, [String])] { lock.withLock { _calls } }
    var cancelledCount: Int { lock.withLock { _cancelled } }

    func run(executable: String, arguments: [String]) async throws -> ProcessOutput {
        let behaviour = lock.withLock { () -> Behaviour in
            _calls.append((executable, arguments))
            return _behaviour
        }
        switch behaviour {
        case .output(let output): return output
        case .throwing(let error): throw error
        case .hang:
            do {
                while true { try await Task.sleep(for: .milliseconds(5)) }
            } catch {
                lock.withLock { _cancelled += 1 }
                return ProcessOutput(status: 15, standardOutput: Data())
            }
        }
    }
}

@MainActor struct Harness {
    let hotkeys = FakeHotkeys()
    let commandBar = FakeCommandBar()
    let confirm = FakeConfirm()
    let activities = RecordingActivities()
    let settings = MemorySettings()
    let hub: FakeSensorHub
    let context: AppContext

    init(catalog: [MetricDescriptor] = []) {
        let hub = FakeSensorHub(catalog: catalog)
        self.hub = hub
        context = AppContext(hotkeys: hotkeys, settings: settings, secrets: FakeSecrets(), permissions: FakePermissions(),
                             commandBar: commandBar, confirm: confirm, keystrokes: FakeKeystrokes(),
                             pasteboardGuard: PasteboardGuard(), fileSearch: FakeFileSearch(), power: FakePower(),
                             log: Log(), sensors: hub, activities: activities, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
    }
}

/// Descriptors for a small catalogue that covers every card kind.
enum Catalog {
    static func descriptor(_ id: MetricID, _ unit: MetricUnit = .none, digits: Int = 1, range: ClosedRange<Double>? = nil,
                           warnAbove: Double? = nil, criticalAbove: Double? = nil, warnBelow: Double? = nil,
                           criticalBelow: Double? = nil, identifying: Bool = false, history: Bool = true,
                           source: MetricSource = .publicAPI("Fake")) -> MetricDescriptor {
        let base = FakeSensorHub.descriptor(id, unit: unit, range: range, warnAbove: warnAbove, criticalAbove: criticalAbove,
                                            warnBelow: warnBelow, criticalBelow: criticalBelow, keepsHistory: history,
                                            isIdentifying: identifying)
        return MetricDescriptor(id: base.id, category: base.category, title: base.title, shortLabel: base.shortLabel,
                                unit: base.unit, source: source, maxDemand: base.maxDemand, range: base.range,
                                warnAbove: base.warnAbove, criticalAbove: base.criticalAbove, warnBelow: base.warnBelow,
                                criticalBelow: base.criticalBelow, fractionDigits: digits, keepsHistory: base.keepsHistory,
                                isIdentifying: base.isIdentifying, note: nil)
    }

    static let power = descriptor("battery.power", .watts, source: .undocumentedKey("AppleSmartBattery PowerTelemetryData.BatteryPower"))
    static let percent = descriptor("battery.percent", .percent, digits: 0, range: 0...100, warnBelow: 20, criticalBelow: 10)
    static let cpu = descriptor("cpu.load.total", .percent, digits: 0, range: 0...100)
    static let cores = descriptor("cpu.load.perCore", .percent, digits: 0, range: 0...100)
    static let serial = descriptor("system.serial", .none, identifying: true, history: false)
    static let model = descriptor("system.model", .none, history: false)
    static let chip = descriptor("system.chip", .none, history: false)
    static let vpn = descriptor("network.vpn", .none, history: false)

    static var small: [MetricDescriptor] { [power, percent, cpu, cores, serial, model, chip, vpn] }
}
