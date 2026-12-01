import Darwin
import Foundation
import QalmCore

/// The five processes using the most CPU, from `proc_listallpids` + `proc_pid_rusage` deltas
/// (spec 4.5 "CPU" `cpu.top`, open point 9). Class U: libproc.h is in the SDK but calls itself
/// "private interfaces ... subject to change".
///
/// Process names only (`proc_name`, at most 32 characters): never arguments or paths. Only the
/// user's own processes are readable without root (about 430 of 600 on the target Mac); root
/// daemons such as WindowServer are missing, and the note says so.
///
/// Cost measured on the target Mac (M4, about 600 processes, a build running): 1.5 to 2.1 ms per
/// sample. Budget 50 ms, at most live tier, and at most every 2 s (spec: 0.5 Hz).
final class CPUTopProbe: SensorProbe, @unchecked Sendable {
    static let id = "cpu.top"
    static let isUndocumented = true
    static let title = "Top processes by CPU (libproc)"
    static let metricIDs: [MetricID] = ["cpu.top"]
    static let count = 5

    var budget: TimeInterval { 0.050 }
    var minimumInterval: TimeInterval { 2 }

    struct Key: Hashable, Sendable {
        var pid: pid_t
        /// Start time, so a reused pid never yields a bogus delta.
        var start: UInt64
    }

    struct Entry: Equatable, Sendable {
        var name: String
        /// Percent of one core (as `top`): 100 = one core fully busy.
        var percent: Double
    }

    private var previous: [Key: UInt64] = [:]
    private var previousTime: UInt64 = 0
    private let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (info.numer, max(info.denom, 1))
    }()

    func discover() -> [MetricDescriptor] {
        guard !Self.listPIDs().isEmpty, Self.cpuTime(getpid()) != nil else { return [] }
        previous = Self.snapshot()
        previousTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return [.leaf("cpu.top", "Top processes", short: "TOP", unit: .none,
                      source: .undocumentedKey("libproc proc_listallpids + proc_pid_rusage"), maxDemand: .live,
                      note: "Five busiest of your own processes over the last interval, in % of one core; system processes owned by root are not readable without root")]
    }

    /// Shorter intervals turn a few scheduler ticks into wild percentages.
    static let minimumElapsedNanos: Double = 0.5e9

    func sample() -> [MetricReading] {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsed = Double(now &- previousTime)
        if !previous.isEmpty, elapsed < Self.minimumElapsedNanos { return [] }   // keep the baseline
        let current = Self.snapshot()
        let baseline = previous
        previous = current
        previousTime = now
        guard !baseline.isEmpty else { return [] }
        let nanosPerTick = Double(timebase.numer) / Double(timebase.denom)
        let top = Self.top(previous: baseline, current: current, elapsedNanos: elapsed, nanosPerTick: nanosPerTick,
                           count: Self.count) { Self.name($0) }
        return [.text("cpu.top", Self.text(top), at: Date())]
    }

    /// The `count` largest positive deltas, as percent of one core. Pure, so it is unit-tested.
    static func top(previous: [Key: UInt64], current: [Key: UInt64], elapsedNanos: Double, nanosPerTick: Double,
                    count: Int, name: (pid_t) -> String?) -> [Entry] {
        guard elapsedNanos > 0 else { return [] }
        var deltas: [(Key, UInt64)] = []
        for (key, cpu) in current {
            guard let old = previous[key], cpu > old else { continue }
            deltas.append((key, cpu - old))
        }
        deltas.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.pid < $1.0.pid }
        return deltas.prefix(count).compactMap { key, ticks in
            guard let n = name(key.pid), !n.isEmpty else { return nil }
            return Entry(name: n, percent: Double(ticks) * nanosPerTick / elapsedNanos * 100)
        }
    }

    /// "swift-frontend 98% · WindowServer 12% · …", or "No activity".
    static func text(_ entries: [Entry]) -> String {
        guard !entries.isEmpty else { return "No activity" }
        return entries.map { "\($0.name) \(Int($0.percent.rounded()))%" }.joined(separator: " · ")
    }

    /// CPU time of every readable process.
    static func snapshot() -> [Key: UInt64] {
        let pids = listPIDs()
        var out: [Key: UInt64] = [:]
        out.reserveCapacity(pids.count)
        for pid in pids {
            if let usage = cpuTime(pid) { out[Key(pid: pid, start: usage.start)] = usage.cpu }
        }
        return out
    }

    static func listPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let got = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        return pids.prefix(Int(got)).filter { $0 > 0 }
    }

    /// User + system time in Mach absolute-time units, and the start time. nil for processes the
    /// user may not inspect.
    static func cpuTime(_ pid: pid_t) -> (cpu: UInt64, start: UInt64)? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard result == 0 else { return nil }
        return (info.ri_user_time &+ info.ri_system_time, info.ri_proc_start_abstime)
    }

    /// The short process name (no arguments, no path).
    static func name(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
