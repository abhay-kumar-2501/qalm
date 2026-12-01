import Darwin
import Foundation
import QalmCore

/// Memory capacity and breakdown from `host_statistics64(HOST_VM_INFO64)` with Activity Monitor's
/// formulas, swap from the documented `vm.swapusage` sysctl, and compression and swap-out rates
/// from counter deltas (spec 4.5 "Memory", class P).
final class MemoryStatsProbe: SensorProbe, @unchecked Sendable {
    static let id = "memory.vm"
    static let isUndocumented = false
    static let title = "Memory usage and swap (host_statistics64, vm.swapusage)"
    static let metricIDs: [MetricID] = [
        "memory.total", "memory.app", "memory.wired", "memory.compressed", "memory.cached", "memory.free",
        "memory.used", "memory.swapUsed", "memory.swapTotal", "memory.compressions", "memory.swapOuts",
    ]

    /// The counters the leaves need, in pages (counts) or events (cumulative).
    struct VMCounts: Equatable, Sendable {
        var free: UInt64 = 0
        var speculative: UInt64 = 0
        var wired: UInt64 = 0
        var anonymous: UInt64 = 0
        var external: UInt64 = 0
        var purgeable: UInt64 = 0
        var compressor: UInt64 = 0
        var compressions: UInt64 = 0
        var swapOuts: UInt64 = 0
    }

    struct Breakdown: Equatable, Sendable {
        var app: Double, wired: Double, compressed: Double, cached: Double, free: Double, used: Double
    }

    struct Swap: Equatable, Sendable {
        var total: UInt64
        var used: UInt64
    }

    private static let host = mach_host_self()
    private var pageSize: UInt64 = 16_384
    private var total: Double?
    private var previous: (counts: VMCounts, time: UInt64)?

    func discover() -> [MetricDescriptor] {
        var size: vm_size_t = 0
        if host_page_size(Self.host, &size) == KERN_SUCCESS, size > 0 { pageSize = UInt64(size) }
        let memory = ProcessInfo.processInfo.physicalMemory
        total = memory > 0 ? Double(memory) : nil
        var out: [MetricDescriptor] = []
        if let total {
            out.append(.leaf("memory.total", "Installed memory", short: "RAM", unit: .bytes,
                             source: .publicAPI("ProcessInfo.physicalMemory"), maxDemand: .event))
            if let counts = Self.readCounts() {
                previous = (counts, clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
                let src = MetricSource.publicAPI("host_statistics64(HOST_VM_INFO64)")
                let range = 0...total
                out += [
                    .leaf("memory.used", "Memory used", short: "MEM", unit: .bytes, source: src, maxDemand: .live,
                          range: range, history: true, note: "App + wired + compressed, as Activity Monitor"),
                    .leaf("memory.app", "App memory", short: "APP", unit: .bytes, source: src, maxDemand: .live,
                          range: range, history: true, note: "Anonymous pages minus purgeable"),
                    .leaf("memory.wired", "Wired memory", short: "WIRE", unit: .bytes, source: src, maxDemand: .live,
                          range: range),
                    .leaf("memory.compressed", "Compressed", short: "COMP", unit: .bytes, source: src, maxDemand: .live,
                          range: range, history: true, note: "Physical memory the compressor occupies"),
                    .leaf("memory.cached", "Cached files", short: "CACH", unit: .bytes, source: src, maxDemand: .live,
                          range: range, note: "File-backed plus purgeable pages"),
                    .leaf("memory.free", "Free memory", short: "FREE", unit: .bytes, source: src, maxDemand: .live,
                          range: range, note: "Free minus speculative pages, as vm_stat"),
                    .leaf("memory.compressions", "Compressions", short: "CMPR", unit: .perSecond, source: src,
                          maxDemand: .live, digits: 0, history: true, note: "Pages compressed per second"),
                    .leaf("memory.swapOuts", "Swap-outs", short: "SWPO", unit: .perSecond, source: src,
                          maxDemand: .live, digits: 0, history: true, note: "Pages written to swap per second"),
                ]
            }
        }
        if Self.readSwap() != nil {
            let src = MetricSource.publicAPI("sysctl vm.swapusage")
            out += [
                .leaf("memory.swapUsed", "Swap used", short: "SWAP", unit: .bytes, source: src, maxDemand: .live, history: true),
                .leaf("memory.swapTotal", "Swap size", short: "SWPT", unit: .bytes, source: src, maxDemand: .live,
                      note: "macOS grows and shrinks the swap files on demand"),
            ]
        }
        return out
    }

    func sample() -> [MetricReading] {
        let date = Date()
        var out: [MetricReading] = []
        if let total { out.append(.number("memory.total", total, at: date)) }
        if let counts = Self.readCounts() {
            let b = Self.breakdown(counts, pageSize: pageSize)
            out += [
                .number("memory.used", b.used, at: date), .number("memory.app", b.app, at: date),
                .number("memory.wired", b.wired, at: date), .number("memory.compressed", b.compressed, at: date),
                .number("memory.cached", b.cached, at: date), .number("memory.free", b.free, at: date),
            ]
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            if let previous, let rates = Self.rates(previous: previous.counts, current: counts,
                                                    seconds: Double(now &- previous.time) / 1e9) {
                out += [.number("memory.compressions", rates.compressions, at: date),
                        .number("memory.swapOuts", rates.swapOuts, at: date)]
            }
            previous = (counts, now)
        }
        if let swap = Self.readSwap() {
            out += [.number("memory.swapUsed", Double(swap.used), at: date),
                    .number("memory.swapTotal", Double(swap.total), at: date)]
        }
        return out
    }

    // MARK: Pure conversions

    /// Activity Monitor: app = internal − purgeable, cached = external + purgeable, compressed =
    /// compressor pages, used = app + wired + compressed; free = free − speculative (vm_stat).
    static func breakdown(_ c: VMCounts, pageSize: UInt64) -> Breakdown {
        let page = Double(pageSize)
        let app = Double(c.anonymous > c.purgeable ? c.anonymous - c.purgeable : 0) * page
        let wired = Double(c.wired) * page
        let compressed = Double(c.compressor) * page
        let cached = Double(c.external + c.purgeable) * page
        let free = Double(c.free > c.speculative ? c.free - c.speculative : 0) * page
        return Breakdown(app: app, wired: wired, compressed: compressed, cached: cached, free: free,
                         used: app + wired + compressed)
    }

    /// Per-second rates between two reads; nil when no time passed or a counter went backwards.
    static func rates(previous: VMCounts, current: VMCounts, seconds: Double) -> (compressions: Double, swapOuts: Double)? {
        guard seconds > 0, current.compressions >= previous.compressions, current.swapOuts >= previous.swapOuts else { return nil }
        return (Double(current.compressions - previous.compressions) / seconds,
                Double(current.swapOuts - previous.swapOuts) / seconds)
    }

    /// `struct xsw_usage` from raw sysctl bytes: total, avail, used (u64), pagesize (u32), encrypted.
    static func decodeSwap(_ bytes: [UInt8]) -> Swap? {
        guard bytes.count >= 24 else { return nil }
        func u64(_ offset: Int) -> UInt64 {
            bytes[offset..<offset + 8].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        }
        let total = u64(0), used = u64(16)
        guard used <= total || total == 0 else { return nil }
        return Swap(total: total, used: used)
    }

    // MARK: Reads

    static func readCounts() -> VMCounts? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return VMCounts(free: UInt64(stats.free_count), speculative: UInt64(stats.speculative_count),
                        wired: UInt64(stats.wire_count), anonymous: UInt64(stats.internal_page_count),
                        external: UInt64(stats.external_page_count), purgeable: UInt64(stats.purgeable_count),
                        compressor: UInt64(stats.compressor_page_count), compressions: stats.compressions,
                        swapOuts: stats.swapouts)
    }

    static func readSwap() -> Swap? {
        var size = MemoryLayout<xsw_usage>.size
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("vm.swapusage", &bytes, &size, nil, 0) == 0 else { return nil }
        return decodeSwap(Array(bytes.prefix(size)))
    }
}
