import Dispatch
import Foundation
import QalmCore

/// Memory pressure from the sysctls `kern.memorystatus_level` (percent of memory available, so
/// pressure = 100 − level) and `kern.memorystatus_vm_pressure_level`, refreshed on the public
/// `DispatchSource.makeMemoryPressureSource` events (spec 4.5 "Memory").
///
/// Class U: neither sysctl is in the SDK headers (`sys/sysctl.h` documents `hw.perflevelN.*` and
/// `vm.swapusage`, not these) or in a man page, so they are undocumented names. The dispatch
/// source is public but only says when the level changes, never what it is now, so it cannot
/// stand alone as a public fallback.
final class MemoryPressureProbe: SensorProbe, @unchecked Sendable {
    static let id = "memory.pressure"
    static let isUndocumented = true
    static let title = "Memory pressure (kern.memorystatus)"
    static let metricIDs: [MetricID] = ["memory.pressure", "memory.pressureLevel"]

    static let levelName = "kern.memorystatus_level"
    static let pressureLevelName = "kern.memorystatus_vm_pressure_level"

    private var source: (any DispatchSourceMemoryPressure)?
    private let queue = DispatchQueue(label: "dev.qalm.sensors.memory-pressure")

    var hasEvents: Bool { true }

    func discover() -> [MetricDescriptor] {
        var out: [MetricDescriptor] = []
        if Self.pressure(memorystatusLevel: Sysctl.int32(Self.levelName)) != nil {
            out.append(.leaf("memory.pressure", "Memory pressure", short: "PRES", unit: .percent,
                             source: .undocumentedKey("sysctl kern.memorystatus_level (100 − value)"), maxDemand: .live,
                             range: 0...100, history: true,
                             note: "100 minus the percentage of memory the kernel considers available"))
        }
        if Self.levelText(Sysctl.int32(Self.pressureLevelName)) != nil {
            out.append(.leaf("memory.pressureLevel", "Memory pressure level", short: "MPRL", unit: .none,
                             source: .undocumentedKey("sysctl kern.memorystatus_vm_pressure_level"), maxDemand: .live,
                             note: "Normal, Warning or Critical; changes arrive through the memory-pressure dispatch source"))
        }
        return out
    }

    func sample() -> [MetricReading] { Self.read() }

    static func read(at date: Date = Date()) -> [MetricReading] {
        var out: [MetricReading] = []
        if let p = pressure(memorystatusLevel: Sysctl.int32(levelName)) { out.append(.number("memory.pressure", p, at: date)) }
        if let t = levelText(Sysctl.int32(pressureLevelName)) { out.append(.text("memory.pressureLevel", t, at: date)) }
        return out
    }

    // MARK: Pure conversions

    /// 100 − `kern.memorystatus_level`; nil outside 0...100.
    static func pressure(memorystatusLevel value: Int32?) -> Double? {
        guard let value, (0...100).contains(value) else { return nil }
        return Double(100 - value)
    }

    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical (the
    /// `DISPATCH_MEMORYPRESSURE_*` bits).
    static func levelText(_ value: Int32?) -> String? {
        switch value {
        case 1: "Normal"
        case 2: "Warning"
        case 4: "Critical"
        default: nil
        }
    }

    /// The dispatch event's level word (the most severe bit set).
    static func levelText(_ event: DispatchSource.MemoryPressureEvent) -> String? {
        if event.contains(.critical) { return "Critical" }
        if event.contains(.warning) { return "Warning" }
        if event.contains(.normal) { return "Normal" }
        return nil
    }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        source.setEventHandler { [weak source] in
            var readings = Self.read()
            // The sysctl can lag the event by a moment; the event's own level wins.
            if let event = source?.data, let text = Self.levelText(event) {
                readings.removeAll { $0.id == "memory.pressureLevel" }
                readings.append(.text("memory.pressureLevel", text))
            }
            if !readings.isEmpty { emit(readings) }
        }
        source.resume()
        self.source = source
    }

    func stopEvents() {
        source?.cancel()
        source = nil
    }
}
