import Foundation
import QalmCore

/// SoC die and SSD temperatures from the HID event system (spec 4.5 "Thermal"), class U:
/// `IOHIDEventSystemClient` symbols are exported by the public IOKit framework but are not in
/// the headers, so they are looked up with `PrivateSymbol.load` (signatures as verified in
/// SENSORS.md). Only temperature services (page 0xFF00, usage 5, event type 15) are read; the
/// 0xFF08 current/voltage rails are garbage and never touched.
final class HIDThermalProbe: SensorProbe, @unchecked Sendable {
    static let id = "thermal.hid"
    static let isUndocumented = true
    static let title = "SoC and SSD temperatures (IOHIDEventSystemClient)"
    static let metricIDs: [MetricID] = ["thermal.soc.max", "thermal.soc.avg", "thermal.soc.sensors", "thermal.ssd"]
    /// About 1 ms at idle but 16 ms measured under heavy load; 40 ms keeps it from being demoted
    /// exactly when the temperatures matter.
    var budget: TimeInterval { 0.040 }

    typealias ClientCreate = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias ClientSetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    typealias ClientCopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias ServiceCopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    typealias ServiceCopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias EventGetFloatValue = @convention(c) (AnyObject, Int32) -> Double

    private static let temperatureEvent: Int64 = 15                 // kIOHIDEventTypeTemperature
    private static let temperatureField = Int32(15 << 16)           // kIOHIDEventFieldTemperatureLevel
    static let ssdName = "NAND CH0 temp"

    private struct Symbols {
        let copyEvent: ServiceCopyEvent
        let getFloat: EventGetFloatValue
    }

    private var symbols: Symbols?
    private var client: AnyObject?
    /// Services kept from discovery: (name, service). Only `tdie*` and the NAND sensor.
    private var services: [(name: String, service: AnyObject)] = []

    func discover() -> [MetricDescriptor] {
        let io = PrivateSymbol.ioKit
        guard let create = PrivateSymbol.load(framework: io, symbol: "IOHIDEventSystemClientCreate", as: ClientCreate.self),
              let setMatching = PrivateSymbol.load(framework: io, symbol: "IOHIDEventSystemClientSetMatching", as: ClientSetMatching.self),
              let copyServices = PrivateSymbol.load(framework: io, symbol: "IOHIDEventSystemClientCopyServices", as: ClientCopyServices.self),
              let copyProperty = PrivateSymbol.load(framework: io, symbol: "IOHIDServiceClientCopyProperty", as: ServiceCopyProperty.self),
              let copyEvent = PrivateSymbol.load(framework: io, symbol: "IOHIDServiceClientCopyEvent", as: ServiceCopyEvent.self),
              let getFloat = PrivateSymbol.load(framework: io, symbol: "IOHIDEventGetFloatValue", as: EventGetFloatValue.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return [] }
        _ = setMatching(client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary)
        guard let list = copyServices(client)?.takeRetainedValue() as [AnyObject]? else { return [] }
        var kept: [(String, AnyObject)] = []
        for service in list {
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  Self.isDieSensor(name) || name == Self.ssdName else { continue }
            kept.append((name, service))
        }
        guard !kept.isEmpty else { return [] }
        self.client = client
        self.services = kept
        self.symbols = Symbols(copyEvent: copyEvent, getFloat: getFloat)

        let src = MetricSource.undocumentedKey("IOHIDEventSystemClient page 0xFF00 usage 5, PMU tdie*")
        var out: [MetricDescriptor] = []
        if kept.contains(where: { Self.isDieSensor($0.0) }) {
            out += [
                .leaf("thermal.soc.max", "SoC temperature (hottest)", short: "SOC°", unit: .celsius, source: src,
                      maxDemand: .live, range: 20...110, warnAbove: 95, criticalAbove: 105, digits: 1, history: true,
                      note: "Hottest PMU die sensor (tdie). Calibration (tcal) and unpopulated sensors are ignored"),
                .leaf("thermal.soc.avg", "SoC temperature (average)", short: "SOCa", unit: .celsius, source: src,
                      maxDemand: .live, range: 20...110, digits: 1, history: true),
                .leaf("thermal.soc.sensors", "SoC die sensors", short: "DIE°", unit: .celsius, source: src,
                      maxDemand: .live, range: 20...110, digits: 1,
                      note: "PMU tdie1… then PMU2 tdie1…; sensor placement is not documented"),
            ]
        }
        if kept.contains(where: { $0.0 == Self.ssdName }) {
            out.append(.leaf("thermal.ssd", "SSD temperature", short: "SSD°", unit: .celsius,
                             source: .undocumentedKey("IOHIDEventSystemClient \"\(Self.ssdName)\""), maxDemand: .live,
                             range: 20...90, warnAbove: 70, criticalAbove: 80, digits: 0, history: true))
        }
        return out
    }

    func sample() -> [MetricReading] {
        guard let symbols, !services.isEmpty else { return [] }
        var values: [(String, Double)] = []
        values.reserveCapacity(services.count)
        for (name, service) in services {
            guard let event = symbols.copyEvent(service, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { continue }
            values.append((name, symbols.getFloat(event, Self.temperatureField)))
        }
        return Self.readings(values)
    }

    // MARK: Pure

    /// "PMU tdie3", "PMU2 tdie10". `tdev*` and `tcal` are not die sensors.
    static func isDieSensor(_ name: String) -> Bool {
        let parts = name.split(separator: " ")
        guard parts.count == 2, parts[0].hasPrefix("PMU"), parts[1].hasPrefix("tdie") else { return false }
        return Int(parts[1].dropFirst(4)) != nil
    }

    /// Sort key: PMU before PMU2, then the sensor number.
    static func order(_ name: String) -> (String, Int) {
        let parts = name.split(separator: " ")
        return (String(parts.first ?? ""), Int(parts.last?.dropFirst(4) ?? "") ?? 0)
    }

    /// Service readings → max, mean, the per-sensor vector and the SSD temperature. Values under
    /// -20 °C (unpopulated) or above 130 °C are dropped, as are `tcal` and `tdev*`.
    static func readings(_ values: [(String, Double)], now: Date = Date()) -> [MetricReading] {
        let plausible: (Double) -> Bool = { $0.isFinite && $0 >= -20 && $0 <= 130 }
        let dies = values.filter { isDieSensor($0.0) && plausible($0.1) }
            .sorted { order($0.0) < order($1.0) }
            .map(\.1)
        var out: [MetricReading] = []
        if let max = dies.max() {
            out.append(.number("thermal.soc.max", max, at: now))
            out.append(.number("thermal.soc.avg", dies.reduce(0, +) / Double(dies.count), at: now))
            out.append(.vector("thermal.soc.sensors", dies, at: now))
        }
        if let ssd = values.first(where: { $0.0 == ssdName && plausible($0.1) }) {
            out.append(.number("thermal.ssd", ssd.1, at: now))
        }
        return out
    }
}
