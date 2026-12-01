import Foundation
import QalmCore
@testable import QalmIsland

/// In-memory settings: no file, no Application Support.
@MainActor final class InMemorySettings: SettingsStoring {
    private var values: [String: any Sendable] = [:]
    private var observers: [String: [UInt64: @MainActor () -> Void]] = [:]
    private var next: UInt64 = 0

    func get<V>(_ key: SettingKey<V>) -> V {
        (values[key.name] as? V) ?? key.defaultValue
    }

    func set<V>(_ key: SettingKey<V>, _ value: V) {
        if get(key) == value { return }
        values[key.name] = value
        for handler in (observers[key.name] ?? [:]).values { handler() }
    }

    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        next += 1
        let id = next
        observers[key.name, default: [:]][id] = { [unowned self] in onChange(self.get(key)) }
        let name = key.name
        return ObservationToken { [weak self] in
            Task { @MainActor in self?.observers[name]?.removeValue(forKey: id) }
        }
    }

    var observerCount: Int { observers.values.reduce(0) { $0 + $1.count } }
}

/// A numeric descriptor with the fields the readout looks at.
func readoutDescriptor(_ id: String, unit: MetricUnit, title: String? = nil, short: String? = nil,
                       range: ClosedRange<Double>? = nil, fraction: Int = 0,
                       warnAbove: Double? = nil, criticalAbove: Double? = nil,
                       warnBelow: Double? = nil, criticalBelow: Double? = nil) -> MetricDescriptor {
    MetricDescriptor(id: MetricID(id), category: .system, title: title ?? id, shortLabel: short ?? "TEST",
                     unit: unit, source: .publicAPI("test"), maxDemand: .ambient, range: range,
                     warnAbove: warnAbove, criticalAbove: criticalAbove,
                     warnBelow: warnBelow, criticalBelow: criticalBelow, fractionDigits: fraction)
}

/// The four metrics of the default readouts, with realistic ranges.
func defaultDescriptors() -> [MetricID: MetricDescriptor] {
    let list = [
        readoutDescriptor("power.systemLoad", unit: .watts, title: "System load", short: "LOAD", range: 0...100, fraction: 1),
        readoutDescriptor("battery.power", unit: .watts, title: "Battery power", short: "BATW", range: -100...100, fraction: 1),
        readoutDescriptor("thermal.soc.max", unit: .celsius, title: "SoC temperature", short: "SOC", range: 0...120,
                          warnAbove: 85, criticalAbove: 100),
        readoutDescriptor("battery.percent", unit: .percent, title: "Battery", short: "BAT", range: 0...100,
                          warnBelow: 20, criticalBelow: 10),
        readoutDescriptor("cpu.load.total", unit: .percent, title: "CPU load", short: "CPU", range: 0...100),
        readoutDescriptor("memory.pressure", unit: .percent, title: "Memory pressure", short: "MEM", range: 0...100),
    ]
    return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
}
