import Foundation
import QalmCore
import Synchronization
@testable import QalmSensors

// Fakes for the hub tests: no hardware, no real timers, no files outside a temp directory.

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac { didSet { fire() } }
    var isLowPowerMode = false { didSet { fire() } }
    var isScreenAsleepOrLocked = false { didSet { fire() } }
    var thermalState: ProcessInfo.ThermalState = .nominal { didSet { fire() } }
    private var observers: [UUID: @MainActor () -> Void] = [:]

    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        let key = UUID()
        observers[key] = onChange
        return ObservationToken { [weak self] in
            MainActor.assumeIsolated { _ = self?.observers.removeValue(forKey: key) }
        }
    }

    private func fire() { observers.values.forEach { $0() } }
}

@MainActor final class MemorySettings: SettingsStoring {
    private var values: [String: any Sendable] = [:]
    private var observers: [String: [UUID: (any Sendable) -> Void]] = [:]

    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }

    func set<V>(_ key: SettingKey<V>, _ value: V) {
        values[key.name] = value
        observers[key.name]?.values.forEach { $0(value) }
    }

    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        let id = UUID()
        observers[key.name, default: [:]][id] = { value in
            MainActor.assumeIsolated { if let v = value as? V { onChange(v) } }
        }
        return ObservationToken { [weak self] in
            MainActor.assumeIsolated { _ = self?.observers[key.name]?.removeValue(forKey: id) }
        }
    }
}

/// Timers that never fire on their own; tests call `fire(_:)`.
final class ManualTimers: SensorTimerScheduling, @unchecked Sendable {
    final class Timer: SensorTimer, @unchecked Sendable {
        let interval: TimeInterval
        let leeway: TimeInterval
        let fire: @Sendable () -> Void
        private(set) var cancelled = false
        init(interval: TimeInterval, leeway: TimeInterval, fire: @escaping @Sendable () -> Void) {
            self.interval = interval
            self.leeway = leeway
            self.fire = fire
        }
        func cancel() { cancelled = true }
    }

    private(set) var created: [Timer] = []
    var live: [Timer] { created.filter { !$0.cancelled } }

    func repeating(interval: TimeInterval, leeway: TimeInterval,
                   _ fire: @escaping @Sendable () -> Void) -> any SensorTimer {
        let timer = Timer(interval: interval, leeway: leeway, fire: fire)
        created.append(timer)
        return timer
    }

    /// Fires every live timer with this interval once.
    func fire(interval: TimeInterval) {
        live.filter { $0.interval == interval }.forEach { $0.fire() }
    }
}

/// A clock tests can advance; probes can advance it inside `sample()` to fake slow reads.
final class FakeClock: Sendable {
    private let value = Mutex<TimeInterval>(1_000)
    var now: TimeInterval { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 += seconds } }
    var closure: SensorClock { { [self] in now } }
}

/// A scriptable probe. Its static identity is fixed per subclass below; behaviour per instance.
class ScriptedProbe: SensorProbe, @unchecked Sendable {
    class var id: String { "test.public" }
    class var isUndocumented: Bool { false }
    class var title: String { "Scripted" }
    class var metricIDs: [MetricID] { [] }

    var descriptors: [MetricDescriptor]
    var values: () -> [MetricReading]
    var events: Bool
    var slowRead: (() -> Void)?
    var minInterval: TimeInterval = 0
    var budgetValue: TimeInterval = 0.020
    var onDemandModes: [MetricID: OnDemandRead] = [:]
    var onDemandValues: () -> [MetricReading] = { [] }
    var revealed: [MetricID: MetricReading] = [:]
    private(set) var samples = 0
    private(set) var onDemandReads = 0
    private(set) var eventStarts = 0
    private(set) var eventStops = 0
    private(set) var emit: (@Sendable ([MetricReading]) -> Void)?

    init(descriptors: [MetricDescriptor], events: Bool = false, values: @escaping () -> [MetricReading]) {
        self.descriptors = descriptors
        self.events = events
        self.values = values
    }

    var hasEvents: Bool { events }
    var minimumInterval: TimeInterval { minInterval }
    var budget: TimeInterval { budgetValue }
    func discover() -> [MetricDescriptor] { descriptors }
    func sample() -> [MetricReading] {
        samples += 1
        slowRead?()
        return values()
    }
    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        eventStarts += 1
        self.emit = emit
    }
    func stopEvents() {
        eventStops += 1
        emit = nil
    }
    var onDemand: [MetricID: OnDemandRead] { onDemandModes }
    func readOnDemand() -> [MetricReading] {
        onDemandReads += 1
        return onDemandValues()
    }
    func reveal(_ id: MetricID) -> MetricReading? { revealed[id] }
}

final class OnDemandProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.onDemand" }
    override class var metricIDs: [MetricID] { ["system.powerLog", "network.quality"] }
}

final class PublicProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.public" }
}
final class UndocumentedProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.undocumented" }
    override class var isUndocumented: Bool { true }
    override class var metricIDs: [MetricID] { ["memory.used", "thermal.soc.max", "thermal.gpu"] }
}
final class EventProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.events" }
}

/// Counts constructions, so "never constructed" can be asserted.
final class Counter: Sendable {
    private let value = Mutex(0)
    func increment() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
}

func descriptor(_ id: MetricID, unit: MetricUnit = .percent, maxDemand: SampleDemand = .fast,
                source: MetricSource = .publicAPI("test"), history: Bool = true) -> MetricDescriptor {
    .leaf(id, id.rawValue, short: "T", unit: unit, source: source, maxDemand: maxDemand, history: history)
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-sensors-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Builds a hub with inline execution and manual timers.
@MainActor struct HubFixture {
    let power = FakePower()
    let settings = MemorySettings()
    let timers = ManualTimers()
    let clock = FakeClock()
    let directory = temporaryDirectory()

    init(backgroundHistory: Bool = false, undocumented: Bool = true) {
        settings.set(SettingKey<Bool>.telemetryKeepHistory, backgroundHistory)
        settings.set(SettingKey<Bool>.sensorsUndocumented, undocumented)
    }

    func hub(_ factories: [ProbeFactory], build: String = "25F84", osMajor: Int = 26,
             slowLane: (any SensorExecutor)? = nil) -> LiveSensorHub {
        let directory = self.directory
        return LiveSensorHub(power: power, settings: settings, log: Log(), factories: factories,
                             executor: InlineExecutor(), slowLane: slowLane, timers: timers,
                             quarantine: { Quarantine(directory: directory, build: build) },
                             clock: clock.closure, osMajor: osMajor, force: NoTrackpadForce())
    }
}
