import Darwin
import Foundation
import QalmCore

/// CPU load from `host_processor_info` tick deltas and the load average from `getloadavg`
/// (spec 4.5 "CPU", class P). `discover()` takes the baseline ticks, so the first sample already
/// has a delta once at least one tick per CPU (about 10 ms) has passed.
final class CPULoadProbe: SensorProbe, @unchecked Sendable {
    static let id = "cpu.load"
    static let isUndocumented = false
    static let title = "CPU load (host_processor_info)"
    static let metricIDs: [MetricID] = [
        "cpu.load.total", "cpu.load.user", "cpu.load.system", "cpu.load.perCore", "cpu.loadAverage",
    ]

    private var previous: [CPUTicks.Core]?

    func discover() -> [MetricDescriptor] {
        var out: [MetricDescriptor] = []
        if let ticks = CPUTicks.read(), !ticks.isEmpty {
            previous = ticks   // baseline, so the first sample already has a delta
            let src = MetricSource.publicAPI("host_processor_info(PROCESSOR_CPU_LOAD_INFO)")
            out += [
                .leaf("cpu.load.total", "CPU load", short: "CPU", unit: .percent, source: src, maxDemand: .fast,
                      range: 0...100, history: true, note: "All \(ticks.count) cores; user + system + nice"),
                .leaf("cpu.load.user", "CPU user", short: "USR", unit: .percent, source: src, maxDemand: .fast,
                      range: 0...100, history: true, note: "Includes nice"),
                .leaf("cpu.load.system", "CPU system", short: "SYS", unit: .percent, source: src, maxDemand: .fast,
                      range: 0...100, history: true),
                .leaf("cpu.load.perCore", "Per-core load", short: "CORE", unit: .percent, source: src, maxDemand: .fast,
                      range: 0...100, note: "Logical CPU order (cpu0 first)"),
            ]
        }
        if Self.loadAverage() != nil {
            out.append(.leaf("cpu.loadAverage", "Load average", short: "LOAD", unit: .none,
                             source: .publicAPI("getloadavg"), maxDemand: .ambient,
                             note: "Runnable threads averaged over 1, 5 and 15 minutes"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        let now = Date()
        var out: [MetricReading] = []
        if let current = CPUTicks.read(), let load = CPUTicks.advance(&previous, to: current) {
            out += [
                .number("cpu.load.total", load.total, at: now),
                .number("cpu.load.user", load.user, at: now),
                .number("cpu.load.system", load.system, at: now),
                .vector("cpu.load.perCore", load.perCore, at: now),
            ]
        }
        if let avg = Self.loadAverage() {
            out.append(.text("cpu.loadAverage", Self.loadAverageText(avg), at: now))
        }
        return out
    }

    static func loadAverage() -> [Double]? {
        var values = [Double](repeating: 0, count: 3)
        guard getloadavg(&values, 3) == 3 else { return nil }
        return values
    }

    /// "1.23 / 2.34 / 3.45".
    static func loadAverageText(_ values: [Double]) -> String {
        values.prefix(3).map { String(format: "%.2f", $0) }.joined(separator: " / ")
    }
}
