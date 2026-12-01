import Darwin
import Foundation
import QalmCore

/// This process's own cost (spec 4.5 "This app", class P): memory footprint, CPU time and thread
/// count, as one text leaf ("Memory 41.2 MB · CPU 1.84 s · 12 threads"). A text leaf because it has
/// three fields (rule 7); the footprint is `TASK_VM_INFO.phys_footprint`, the number Activity
/// Monitor shows as "Memory". CPU time is `getrusage(RUSAGE_SELF)` user + system. Threads come from
/// `task_threads`. All of it is the public Mach/POSIX API on the caller's own task.
final class SystemAppFootprintProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.appFootprint"
    static let isUndocumented = false
    static let title = "This app's CPU and memory"
    static let metricIDs: [MetricID] = ["system.appFootprint"]

    func discover() -> [MetricDescriptor] {
        guard Self.footprintBytes() != nil else { return [] }
        return [.leaf("system.appFootprint", "This app's footprint", short: "SELF", unit: .none,
                      source: .publicAPI("task_info(TASK_VM_INFO), getrusage, task_threads"), maxDemand: .slow,
                      note: "Memory footprint, CPU time since launch and thread count")]
    }

    func sample() -> [MetricReading] {
        guard let bytes = Self.footprintBytes() else { return [] }
        return [.text("system.appFootprint", Self.format(footprintBytes: bytes, cpuSeconds: Self.cpuSeconds(),
                                                        threads: Self.threadCount()))]
    }

    // MARK: Formatting (pure)

    static func format(footprintBytes: UInt64, cpuSeconds: Double, threads: Int?) -> String {
        var parts = ["Memory \(megabytes(footprintBytes))", "CPU \(cpu(cpuSeconds))"]
        if let threads { parts.append("\(threads) thread\(threads == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// "41.2 MB" below 1 GB (decimal, as Finder prints), "1.52 GB" above.
    static func megabytes(_ bytes: UInt64) -> String {
        let b = Double(bytes)
        return b >= 1_000_000_000 ? String(format: "%.2f GB", b / 1_000_000_000) : String(format: "%.1f MB", b / 1_000_000)
    }

    /// "1.84 s", "3 min 05 s", "2 h 07 min".
    static func cpu(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 60 { return String(format: "%.2f s", s) }
        let whole = Int(s)
        if whole < 3600 { return String(format: "%d min %02d s", whole / 60, whole % 60) }
        return String(format: "%d h %02d min", whole / 3600, whole % 3600 / 60)
    }

    // MARK: Reads

    static func footprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + system
    }

    static func threadCount() -> Int? {
        var list: thread_act_array_t?
        var count = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return nil }
        for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)),
                      vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
        return Int(count)
    }
}
