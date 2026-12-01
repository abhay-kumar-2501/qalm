import Foundation
import IOKit
import IOKit.storage
import QalmCore

/// Disk throughput and latency from the `Statistics` dictionary of every `IOBlockStorageDriver`
/// (spec 4.5 "Storage", class U: the dictionary is registry state, its key names are public constants).
/// Counters are cumulative; the probe keeps the previous sum and reports deltas. The first sample
/// has totals but no rate.
final class StorageThroughputProbe: SensorProbe, @unchecked Sendable {
    static let id = "storage.throughput"
    static let isUndocumented = true
    static let title = "Disk throughput (IOBlockStorageDriver)"
    static let metricIDs: [MetricID] = [
        "storage.read", "storage.write", "storage.latency", "storage.totalRead", "storage.totalWritten",
    ]

    /// Cumulative counters summed over every driver. Time is in nanoseconds.
    struct Counters: Equatable {
        var bytesRead: UInt64 = 0, bytesWritten: UInt64 = 0
        var opsRead: UInt64 = 0, opsWritten: UInt64 = 0
        var timeRead: UInt64 = 0, timeWritten: UInt64 = 0
    }

    struct Rates: Equatable {
        var readBytesPerSecond: Double
        var writeBytesPerSecond: Double
        /// Milliseconds per operation; 0 when the disk did no operations in the interval.
        var latencyMilliseconds: Double
    }

    private var previous: (counters: Counters, at: TimeInterval)?

    func discover() -> [MetricDescriptor] {
        guard Self.readCounters() != nil else { return [] }
        let src = MetricSource.undocumentedKey("IORegistry IOBlockStorageDriver.Statistics")
        return [
            .leaf("storage.read", "Disk read", short: "READ", unit: .bytesPerSecond, source: src, maxDemand: .fast,
                  history: true, note: "All block storage drivers, including mounted disk images"),
            .leaf("storage.write", "Disk write", short: "WRIT", unit: .bytesPerSecond, source: src, maxDemand: .fast,
                  history: true),
            .leaf("storage.latency", "Disk latency", short: "LAT", unit: .milliseconds, source: src, maxDemand: .fast,
                  digits: 2, history: true, note: "Time spent per operation; 0 while the disk is idle"),
            .leaf("storage.totalRead", "Read since boot", short: "RTOT", unit: .bytes, source: src, maxDemand: .live,
                  note: "Counts from boot; drives unplugged since then are no longer included"),
            .leaf("storage.totalWritten", "Written since boot", short: "WTOT", unit: .bytes, source: src, maxDemand: .live),
        ]
    }

    func sample() -> [MetricReading] {
        guard let counters = Self.readCounters() else { return [] }
        let clock = ProcessInfo.processInfo.systemUptime
        let out = Self.readings(counters: counters, previous: previous, now: clock, date: Date())
        previous = (counters, clock)
        return out
    }

    /// Readings for one sample. Pure.
    static func readings(counters: Counters, previous: (counters: Counters, at: TimeInterval)?, now: TimeInterval,
                         date: Date) -> [MetricReading] {
        var out: [MetricReading] = [
            .number("storage.totalRead", Double(counters.bytesRead), at: date),
            .number("storage.totalWritten", Double(counters.bytesWritten), at: date),
        ]
        if let previous, let r = rates(previous: previous.counters, current: counters, interval: now - previous.at) {
            out += [
                .number("storage.read", r.readBytesPerSecond, at: date),
                .number("storage.write", r.writeBytesPerSecond, at: date),
                .number("storage.latency", r.latencyMilliseconds, at: date),
            ]
        }
        return out
    }

    /// Delta math. nil when the interval is not positive or any counter went backwards (a drive was
    /// unplugged, so the sum shrank); the caller then just takes the new counters as its baseline.
    static func rates(previous p: Counters, current c: Counters, interval: TimeInterval) -> Rates? {
        guard interval > 0,
              c.bytesRead >= p.bytesRead, c.bytesWritten >= p.bytesWritten,
              c.opsRead >= p.opsRead, c.opsWritten >= p.opsWritten,
              c.timeRead >= p.timeRead, c.timeWritten >= p.timeWritten else { return nil }
        let ops = (c.opsRead - p.opsRead) + (c.opsWritten - p.opsWritten)
        let nanos = (c.timeRead - p.timeRead) + (c.timeWritten - p.timeWritten)
        let latency = ops == 0 ? 0 : Double(nanos) / Double(ops) / 1_000_000
        return Rates(readBytesPerSecond: Double(c.bytesRead - p.bytesRead) / interval,
                     writeBytesPerSecond: Double(c.bytesWritten - p.bytesWritten) / interval,
                     latencyMilliseconds: latency)
    }

    /// Adds one `Statistics` dictionary to `counters`; missing keys count as 0.
    static func add(statistics s: [String: Any], to counters: inout Counters) {
        func u(_ key: String) -> UInt64 { (s[key] as? NSNumber)?.uint64Value ?? 0 }
        counters.bytesRead &+= u(kIOBlockStorageDriverStatisticsBytesReadKey)
        counters.bytesWritten &+= u(kIOBlockStorageDriverStatisticsBytesWrittenKey)
        counters.opsRead &+= u(kIOBlockStorageDriverStatisticsReadsKey)
        counters.opsWritten &+= u(kIOBlockStorageDriverStatisticsWritesKey)
        counters.timeRead &+= u(kIOBlockStorageDriverStatisticsTotalReadTimeKey)
        counters.timeWritten &+= u(kIOBlockStorageDriverStatisticsTotalWriteTimeKey)
    }

    static func readCounters() -> Counters? {
        var counters = Counters()
        var found = false
        IORegistry.forEach(className: "IOBlockStorageDriver") { service in
            if let s = IORegistry.property(service, kIOBlockStorageDriverStatisticsKey) as? [String: Any] {
                add(statistics: s, to: &counters)
                found = true
            }
        }
        return found ? counters : nil
    }
}
