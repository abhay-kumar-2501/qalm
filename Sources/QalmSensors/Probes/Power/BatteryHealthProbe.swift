import Foundation
import IOKit.ps
import QalmCore

/// Slow-changing battery values from the `AppleSmartBattery` registry entry (spec 4.5 "Battery
/// and power", class U): health, capacities, cycles, cell health, failure status, daily charge
/// range, lifetime extremes, gauge chip and charger state. Read key by key; `Serial` is never read.
/// Also refreshed on the IOPowerSources notification so charger changes show at once.
final class BatteryHealthProbe: SensorProbe, @unchecked Sendable {
    static let id = "battery.registry"
    static let isUndocumented = true
    static let title = "Battery health and charger (AppleSmartBattery)"
    static let metricIDs: [MetricID] = [
        "battery.health", "battery.cycles", "battery.designCycles", "battery.designCapacity", "battery.maxCapacity",
        "battery.rawCharge", "battery.cellHealth", "battery.failureStatus", "battery.dailySoc", "battery.lifetime",
        "battery.gauge", "battery.chargerData", "battery.notChargingReason",
    ]
    static let keys = ["AppleRawMaxCapacity", "AppleRawCurrentCapacity", "DesignCapacity", "CycleCount",
                       "DesignCycleCount9C", "BatteryData", "PermanentFailureStatus", "BatteryCellDisconnectCount",
                       "DeviceName", "ChargerData", "NotChargingReason"]

    /// Reads the registry keys on a fresh handle, so the event path shares no state with `sample()`.
    /// Injected so tests can record which thread the read runs on.
    private let readFresh: @Sendable ([String]) -> [String: Any]
    /// Power-source events are read here, never on the main run loop that delivers them.
    private let queue = DispatchQueue(label: "qalm.sensors.battery.health", qos: .utility)
    private let battery = BatteryRegistryEntry()
    private let events = EventGate()
    private var runLoopSource: CFRunLoopSource?
    private var emitBox: Unmanaged<EmitBox>?
    var hasEvents: Bool { true }

    init(readFresh: @escaping @Sendable ([String]) -> [String: Any] = { BatteryRegistryEntry().read($0) }) {
        self.readFresh = readFresh
    }

    func discover() -> [MetricDescriptor] {
        guard battery.exists else { return [] }
        let present = Set(Self.read(battery.read(Self.keys)).map(\.id))
        func src(_ key: String) -> MetricSource { .undocumentedKey("IORegistry AppleSmartBattery.\(key)") }
        let all: [MetricDescriptor] = [
            .leaf("battery.health", "Battery health", short: "HLTH", unit: .percent,
                  source: .derived("AppleRawMaxCapacity ÷ DesignCapacity"), maxDemand: .slow, range: 0...100,
                  warnBelow: 80, criticalBelow: 70, digits: 1,
                  note: "Raw full-charge capacity over design capacity. System Settings rounds a different figure (NominalChargeCapacity), so the two can differ by a few percent"),
            .leaf("battery.cycles", "Cycle count", short: "CYC", unit: .count, source: src("CycleCount"), maxDemand: .slow),
            .leaf("battery.designCycles", "Design cycle count", short: "DCYC", unit: .count,
                  source: src("DesignCycleCount9C"), maxDemand: .slow),
            .leaf("battery.designCapacity", "Design capacity", short: "DCAP", unit: .milliampereHours,
                  source: src("DesignCapacity"), maxDemand: .slow),
            .leaf("battery.maxCapacity", "Full-charge capacity", short: "FCAP", unit: .milliampereHours,
                  source: src("AppleRawMaxCapacity"), maxDemand: .slow),
            .leaf("battery.rawCharge", "Charge (raw)", short: "mAh", unit: .milliampereHours,
                  source: src("AppleRawCurrentCapacity"), maxDemand: .slow, history: true),
            .leaf("battery.cellHealth", "Cell health", short: "QMAX", unit: .none, source: src("BatteryData.Qmax, WeightedRa"),
                  maxDemand: .slow, note: "Qmax is each cell's measured capacity; Ra its weighted resistance (unit inferred as mΩ)"),
            .leaf("battery.failureStatus", "Failure status", short: "FAIL", unit: .none,
                  source: src("PermanentFailureStatus, BatteryCellDisconnectCount"), maxDemand: .slow),
            .leaf("battery.dailySoc", "Today's charge range", short: "SOC", unit: .none,
                  source: src("BatteryData.DailyMinSoc, DailyMaxSoc"), maxDemand: .slow),
            .leaf("battery.lifetime", "Lifetime extremes", short: "LIFE", unit: .none, source: src("BatteryData.LifetimeData"),
                  maxDemand: .event, note: "Recorded by the gas gauge over the pack's life. Average temperature unit inferred (0.1 °C); fields with unknown units are left out"),
            .leaf("battery.gauge", "Gas gauge", short: "GAUG", unit: .none, source: src("DeviceName, BatteryData.ChemID"),
                  maxDemand: .event),
            .leaf("battery.chargerData", "Charger", short: "CHGR", unit: .none, source: src("ChargerData"), maxDemand: .slow,
                  note: "Charging current and per-cell target voltage requested by the charger"),
            .leaf("battery.notChargingReason", "Why not charging", short: "NCHG", unit: .none,
                  source: src("ChargerData.NotChargingReason, ChargerInhibitReason"), maxDemand: .event,
                  note: "Shown only when non-zero. Apple does not document the codes; the raw value and its set bits are shown"),
        ]
        // The reason leaf is listed whenever ChargerData exists, though it reads only when non-zero.
        let hasCharger = present.contains("battery.chargerData")
        return all.filter { present.contains($0.id) || ($0.id == "battery.notChargingReason" && hasCharger) }
    }

    func sample() -> [MetricReading] {
        Self.read(battery.read(Self.keys))
    }

    // MARK: Pure

    static func read(_ d: [String: Any], now: Date = Date()) -> [MetricReading] {
        var out: [MetricReading] = []
        let rawMax = BatteryValues.int(d["AppleRawMaxCapacity"])
        let design = BatteryValues.int(d["DesignCapacity"])
        if let rawMax, let design, design > 0, rawMax > 0 {
            out.append(.number("battery.health", min(100, Double(rawMax) / Double(design) * 100), at: now))
        }
        if let v = BatteryValues.int(d["CycleCount"]), v >= 0 { out.append(.number("battery.cycles", Double(v), at: now)) }
        if let v = BatteryValues.int(d["DesignCycleCount9C"]), v > 0 {
            out.append(.number("battery.designCycles", Double(v), at: now))
        }
        if let design, design > 0 { out.append(.number("battery.designCapacity", Double(design), at: now)) }
        if let rawMax, rawMax > 0 { out.append(.number("battery.maxCapacity", Double(rawMax), at: now)) }
        if let v = BatteryValues.int(d["AppleRawCurrentCapacity"]), v >= 0 {
            out.append(.number("battery.rawCharge", Double(v), at: now))
        }
        let data = BatteryValues.dict(d["BatteryData"]) ?? [:]
        if let text = cellHealthText(qmax: BatteryValues.ints(data["Qmax"]), ra: BatteryValues.ints(data["WeightedRa"])) {
            out.append(.text("battery.cellHealth", text, at: now))
        }
        if let pf = BatteryValues.int(d["PermanentFailureStatus"]) {
            let disconnects = BatteryValues.int(d["BatteryCellDisconnectCount"]) ?? 0
            out.append(.text("battery.failureStatus", failureText(status: pf, cellDisconnects: disconnects), at: now))
        }
        if let lo = BatteryValues.int(data["DailyMinSoc"]), let hi = BatteryValues.int(data["DailyMaxSoc"]),
           (0...100).contains(lo), (0...100).contains(hi) {
            out.append(.text("battery.dailySoc", "\(lo)–\(hi)%", at: now))
        }
        if let life = BatteryValues.dict(data["LifetimeData"]), let text = lifetimeText(life) {
            out.append(.text("battery.lifetime", text, at: now))
        }
        if let name = d["DeviceName"] as? String, !name.isEmpty {
            let chem = BatteryValues.int(data["ChemID"]).map { " · ChemID \($0)" } ?? ""
            out.append(.text("battery.gauge", name + chem, at: now))
        }
        if let charger = BatteryValues.dict(d["ChargerData"]) {
            out.append(.text("battery.chargerData", chargerText(charger), at: now))
            let reason = BatteryValues.int(charger["NotChargingReason"]) ?? BatteryValues.int(d["NotChargingReason"]) ?? 0
            let inhibit = BatteryValues.int(charger["ChargerInhibitReason"]) ?? 0
            if let text = notChargingText(reason: reason, inhibit: inhibit) {
                out.append(.text("battery.notChargingReason", text, at: now))
            }
        }
        return out
    }

    /// "Qmax 4926/4893/4864 mAh · Ra 63/72/78 mΩ".
    static func cellHealthText(qmax: [Int]?, ra: [Int]?) -> String? {
        var parts: [String] = []
        if let qmax { parts.append("Qmax " + qmax.map(String.init).joined(separator: "/") + " mAh") }
        if let ra { parts.append("Ra " + ra.map(String.init).joined(separator: "/") + " mΩ") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func failureText(status: Int, cellDisconnects: Int) -> String {
        let head = status == 0 ? "No permanent failure" : String(format: "Permanent failure 0x%X", status)
        return cellDisconnects > 0 ? "\(head) · \(cellDisconnects) cell disconnects" : head
    }

    /// "2–37 °C (avg 21.6 °C) · charge max 5.32 A · discharge max 3.19 A · pack 10.21–13.37 V".
    static func lifetimeText(_ l: [String: Any]) -> String? {
        var parts: [String] = []
        if let lo = BatteryValues.int(l["MinimumTemperature"]), let hi = BatteryValues.int(l["MaximumTemperature"]) {
            var t = "\(lo)–\(hi) °C"
            if let avg = BatteryValues.int(l["AverageTemperature"]) { t += String(format: " (avg %.1f °C)", Double(avg) / 10) }
            parts.append(t)
        }
        if let c = BatteryValues.int(l["MaximumChargeCurrent"]) {
            parts.append(String(format: "charge max %.2f A", Double(c) / 1000))
        }
        if let c = BatteryValues.int(l["MaximumDischargeCurrent"]) {
            parts.append(String(format: "discharge max %.2f A", Double(abs(c)) / 1000))
        }
        if let lo = BatteryValues.int(l["MinimumPackVoltage"]), let hi = BatteryValues.int(l["MaximumPackVoltage"]) {
            parts.append(String(format: "pack %.2f–%.2f V", Double(lo) / 1000, Double(hi) / 1000))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "2848 mA at 4238 mV/cell · thermally limited 0 s · slow-charge reason 0".
    static func chargerText(_ c: [String: Any]) -> String {
        var parts: [String] = []
        if let ma = BatteryValues.int(c["ChargingCurrent"]), let mv = BatteryValues.int(c["ChargingVoltage"]) {
            parts.append("\(ma) mA at \(mv) mV/cell")
        }
        if let s = BatteryValues.int(c["TimeChargingThermallyLimited"]) { parts.append("thermally limited \(s) s") }
        if let r = BatteryValues.int(c["SlowChargingReason"]) { parts.append("slow-charge reason \(r)") }
        if let id = BatteryValues.int(c["ChargerID"]) { parts.append("charger ID \(id)") }
        return parts.isEmpty ? "No charger data" : parts.joined(separator: " · ")
    }

    /// Meanings Apple has not documented are not guessed; this table only covers what is
    /// certain from the codes themselves.
    static let knownReasons: [Int: String] = [:]

    /// nil when both codes are 0 (charging normally or idle for an ordinary reason). Otherwise the
    /// raw codes with their set bits, plus a meaning when one is known.
    static func notChargingText(reason: Int, inhibit: Int) -> String? {
        guard reason != 0 || inhibit != 0 else { return nil }
        var parts: [String] = []
        if reason != 0 {
            var s = String(format: "NotChargingReason 0x%X (bits %@)", reason, bits(reason))
            if let meaning = knownReasons[reason] { s += ": \(meaning)" }
            parts.append(s)
        }
        if inhibit != 0 {
            parts.append(String(format: "ChargerInhibitReason 0x%X (bits %@)", inhibit, bits(inhibit)))
        }
        if knownReasons[reason] == nil { parts.append("meaning not documented by Apple") }
        return parts.joined(separator: " · ")
    }

    static func bits(_ v: Int) -> String {
        (0..<64).filter { v & (1 << $0) != 0 }.map(String.init).joined(separator: ",")
    }

    // MARK: Events

    private final class EmitBox {
        let emit: @Sendable ([MetricReading]) -> Void
        let probe: BatteryHealthProbe
        init(_ emit: @escaping @Sendable ([MetricReading]) -> Void, _ probe: BatteryHealthProbe) {
            self.emit = emit
            self.probe = probe
        }
    }

    /// The charger leaves; only these change with the power source.
    private static let chargerIDs: Set<MetricID> = ["battery.chargerData", "battery.notChargingReason", "battery.rawCharge"]

    /// What the IOPS run-loop callback does: it arrives on the main run loop, so it only hops to the
    /// probe's queue, where the registry is read (a fresh handle, so no probe state is shared).
    func powerSourcesChanged(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard let epoch = events.enqueue() else { return }   // one is already queued and will read the newest state
        queue.async { [self] in
            guard events.begin(epoch) else { return }        // stopped meanwhile: emit nothing
            let readings = Self.read(readFresh(Self.keys))
            emit(readings.filter { Self.chargerIDs.contains($0.id) })
        }
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard emitBox == nil else { return }
        let box = Unmanaged.passRetained(EmitBox(emit, self))
        emitBox = box
        if let rls = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let box = Unmanaged<EmitBox>.fromOpaque(context).takeUnretainedValue()
            box.probe.powerSourcesChanged(box.emit)
        }, box.toOpaque())?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), rls, .commonModes)
            runLoopSource = rls
        }
    }

    func stopEvents() {
        events.stop()
        if let rls = runLoopSource {
            CFRunLoopSourceInvalidate(rls)  // thread-safe; no new callback after this
            runLoopSource = nil
        }
        // The callback runs on the main run loop and may be mid-flight, so release the box on main,
        // after it has returned (same pattern as PowerSourceNotification).
        if let box = emitBox {
            emitBox = nil
            if Thread.isMainThread { box.release() } else { DispatchQueue.main.async { box.release() } }
        }
    }
}
