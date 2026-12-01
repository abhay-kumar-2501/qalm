import Foundation
import QalmCore

/// Live electrical values from the `AppleSmartBattery` registry entry (spec 4.5 "Battery and
/// power", class U): pack and cell voltages, current, battery power, system power in and load,
/// adapter loss, and the battery temperature (category Thermal). Read key by key; cheap.
final class BatteryElectricalProbe: SensorProbe, @unchecked Sendable {
    static let id = "battery.electrical"
    static let isUndocumented = true
    static let title = "Battery and system power (AppleSmartBattery)"
    static let metricIDs: [MetricID] = [
        "battery.voltage", "battery.amperage", "battery.cellVoltages", "battery.cellImbalance", "battery.power",
        "power.systemIn", "power.systemLoad", "power.adapterLoss", "thermal.battery",
    ]
    static let keys = ["Voltage", "InstantAmperage", "Amperage", "BatteryData", "PowerTelemetryData",
                       "VirtualTemperature", "Temperature"]

    private let battery = BatteryRegistryEntry()

    func discover() -> [MetricDescriptor] {
        guard battery.exists else { return [] }
        let present = Set(Self.read(battery.read(Self.keys)).map(\.id))
        func src(_ key: String) -> MetricSource { .undocumentedKey("IORegistry AppleSmartBattery.\(key)") }
        let all: [MetricDescriptor] = [
            .leaf("battery.voltage", "Battery voltage", short: "VOLT", unit: .volts, source: src("Voltage"),
                  maxDemand: .live, range: 9...13.5, digits: 2, history: true),
            .leaf("battery.amperage", "Battery current", short: "AMP", unit: .milliamperes, source: src("InstantAmperage"),
                  maxDemand: .live, digits: 0, history: true, note: "Positive while charging, negative on battery"),
            .leaf("battery.cellVoltages", "Cell voltages", short: "CELL", unit: .volts, source: src("BatteryData.CellVoltage"),
                  maxDemand: .live, range: 3...4.5, digits: 3),
            .leaf("battery.cellImbalance", "Cell imbalance", short: "IMBL", unit: .millivolts,
                  source: .derived("max − min of BatteryData.CellVoltage"), maxDemand: .live,
                  warnAbove: 50, criticalAbove: 100, digits: 0, history: true,
                  note: "Spread between the highest and lowest cell; a growing spread is a sign of wear"),
            .leaf("battery.power", "Battery power", short: "BATW", unit: .watts, source: .derived("Voltage × InstantAmperage"),
                  maxDemand: .live, digits: 2, history: true, note: "Positive while charging, negative while discharging"),
            .leaf("power.systemIn", "Power from adapter", short: "IN W", unit: .watts,
                  source: src("PowerTelemetryData.SystemPowerIn"), maxDemand: .live, digits: 2, history: true,
                  note: "Adapter voltage and current are SystemVoltageIn and SystemCurrentIn (here about 20 V)"),
            .leaf("power.systemLoad", "System power", short: "SYSW", unit: .watts,
                  source: src("PowerTelemetryData.SystemLoad"), maxDemand: .live, digits: 2, history: true,
                  note: "What the whole Mac is drawing, on adapter or battery"),
            .leaf("power.adapterLoss", "Adapter loss", short: "LOSS", unit: .watts,
                  source: src("PowerTelemetryData.AdapterEfficiencyLoss"), maxDemand: .live, digits: 2),
            .leaf("thermal.battery", "Battery temperature", short: "BAT°", unit: .celsius, source: src("VirtualTemperature"),
                  maxDemand: .ambient, range: 0...60, warnAbove: 40, criticalAbove: 45, digits: 1, history: true,
                  note: "VirtualTemperature, which agrees with the gas-gauge sensors. The pack sensor (Temperature) reads high while charging"),
        ]
        return all.filter { present.contains($0.id) }
    }

    func sample() -> [MetricReading] {
        Self.read(battery.read(Self.keys))
    }

    /// Pure conversion from the registry keys (raw units: mV, mA, mW, 0.01 °C).
    static func read(_ d: [String: Any], now: Date = Date()) -> [MetricReading] {
        var out: [MetricReading] = []
        let mV = BatteryValues.int(d["Voltage"])
        let mA = BatteryValues.int(d["InstantAmperage"]) ?? BatteryValues.int(d["Amperage"])
        if let mV, mV > 0 { out.append(.number("battery.voltage", Double(mV) / 1000, at: now)) }
        if let mA { out.append(.number("battery.amperage", Double(mA), at: now)) }
        if let cells = BatteryValues.ints(BatteryValues.dict(d["BatteryData"])?["CellVoltage"]),
           cells.allSatisfy({ $0 > 0 }) {
            out.append(.vector("battery.cellVoltages", cells.map { Double($0) / 1000 }, at: now))
            if cells.count > 1, let hi = cells.max(), let lo = cells.min() {
                out.append(.number("battery.cellImbalance", Double(hi - lo), at: now))
            }
        }
        if let mV, mV > 0, let mA {
            out.append(.number("battery.power", Double(mV) * Double(mA) / 1_000_000, at: now))
        }
        if let t = BatteryValues.dict(d["PowerTelemetryData"]) {
            let fields: [(MetricID, String)] = [
                ("power.systemIn", "SystemPowerIn"), ("power.systemLoad", "SystemLoad"),
                ("power.adapterLoss", "AdapterEfficiencyLoss"),
            ]
            for (id, key) in fields {
                if let mW = BatteryValues.int(t[key]), mW >= 0, mW <= 200_000 {
                    out.append(.number(id, Double(mW) / 1000, at: now))
                }
            }
        }
        if let raw = BatteryValues.int(d["VirtualTemperature"]) ?? BatteryValues.int(d["Temperature"]) {
            let c = Double(raw) / 100
            if (-20...130).contains(c) { out.append(.number("thermal.battery", c, at: now)) }
        }
        return out
    }
}
