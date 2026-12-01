import Foundation
import Metal
import QalmCore

/// Core types from the documented `hw.nperflevels` / `hw.perflevelN.*` sysctls and the GPU name
/// from Metal (spec 4.5 "CPU" and "GPU", class P). Both are read once in `discover()` and repeated
/// from the cache on every sample, so they never go stale.
final class ChipInfoProbe: SensorProbe, @unchecked Sendable {
    static let id = "cpu.chip"
    static let isUndocumented = false
    static let title = "CPU core types and GPU name (sysctl, Metal)"
    static let metricIDs: [MetricID] = ["cpu.topology", "gpu.name"]

    private var topology: String?
    private var gpuName: String?

    func discover() -> [MetricDescriptor] {
        topology = Self.topologyText(Self.readPerfLevels())
        gpuName = MTLCreateSystemDefaultDevice()?.name
        var out: [MetricDescriptor] = []
        if topology != nil {
            out.append(.leaf("cpu.topology", "Core types", short: "TOPO", unit: .none,
                             source: .publicAPI("sysctl hw.nperflevels, hw.perflevelN.name/.physicalcpu/.l2cachesize"),
                             maxDemand: .event))
        }
        if gpuName != nil {
            out.append(.leaf("gpu.name", "GPU", short: "GPU", unit: .none,
                             source: .publicAPI("MTLCreateSystemDefaultDevice().name"), maxDemand: .event))
        }
        return out
    }

    func sample() -> [MetricReading] {
        let now = Date()
        var out: [MetricReading] = []
        if let topology { out.append(.text("cpu.topology", topology, at: now)) }
        if let gpuName { out.append(.text("gpu.name", gpuName, at: now)) }
        return out
    }

    struct PerfLevel: Equatable, Sendable {
        var name: String
        var physicalCPUs: Int
        var l2Bytes: Int64?
    }

    /// perflevel 0 is always the fastest core type (sys/sysctl.h).
    static func readPerfLevels() -> [PerfLevel] {
        guard let count = Sysctl.int32("hw.nperflevels"), count > 0, count < 8 else { return [] }
        return (0..<Int(count)).compactMap { i in
            guard let cpus = Sysctl.int32("hw.perflevel\(i).physicalcpu"), cpus > 0 else { return nil }
            return PerfLevel(name: Sysctl.string("hw.perflevel\(i).name") ?? "Level \(i)", physicalCPUs: Int(cpus),
                             l2Bytes: Sysctl.int64("hw.perflevel\(i).l2cachesize"))
        }
    }

    /// "4 Performance (16 MB L2) + 6 Efficiency (4 MB L2)"; nil when there is nothing to say.
    static func topologyText(_ levels: [PerfLevel]) -> String? {
        guard !levels.isEmpty else { return nil }
        return levels.map { level in
            var s = "\(level.physicalCPUs) \(level.name)"
            if let l2 = level.l2Bytes, l2 > 0 {
                let mb = Double(l2) / 1_048_576
                s += mb >= 1 ? " (\(Int(mb.rounded())) MB L2)" : " (\(Int(Double(l2) / 1024)) KB L2)"
            }
            return s
        }.joined(separator: " + ")
    }
}
