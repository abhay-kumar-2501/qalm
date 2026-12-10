import Foundation
import IOKit
import QalmCore

/// GPU utilization and memory from the undocumented `PerformanceStatistics` dictionary of the
/// `IOAccelerator` entry, and the core count from its `gpu-core-count` key (spec 4.5 "GPU",
/// class U). Matches Activity Monitor's GPU History.
final class GPUStatsProbe: SensorProbe, @unchecked Sendable {
    static let id = "gpu.accelerator"
    static let isUndocumented = true
    static let title = "GPU utilization (IOAccelerator)"
    static let metricIDs: [MetricID] = [
        "gpu.utilization", "gpu.renderer", "gpu.tiler", "gpu.memoryInUse", "gpu.memoryAllocated", "gpu.cores",
    ]

    static let statisticsKey = "PerformanceStatistics"
    static let keys: [(id: MetricID, key: String)] = [
        ("gpu.utilization", "Device Utilization %"),
        ("gpu.renderer", "Renderer Utilization %"),
        ("gpu.tiler", "Tiler Utilization %"),
        ("gpu.memoryInUse", "In use system memory"),
        ("gpu.memoryAllocated", "Alloc system memory"),
    ]

    /// The accelerator entry, kept for the probe's lifetime and released in `deinit`.
    private var entry: io_registry_entry_t = 0
    private var cores: Double?

    deinit {
        if entry != 0 { IOObjectRelease(entry) }
    }

    func discover() -> [MetricDescriptor] {
        var found: io_registry_entry_t = 0
        IORegistry.forEach(className: "IOAccelerator") { service in
            guard found == 0, IORegistry.property(service, Self.statisticsKey) is [String: Any] else { return }
            IOObjectRetain(service)
            found = service
        }
        guard found != 0 else { return [] }
        entry = found
        if let n = IORegistry.number(found, "gpu-core-count"), n > 0 { cores = n }
        let stats = Self.statistics(entry)
        let present = Set(Self.read(stats).map(\.id))
        let src = MetricSource.undocumentedKey("IORegistry IOAccelerator PerformanceStatistics")
        let all: [MetricDescriptor] = [
            .leaf("gpu.utilization", "GPU utilization", short: "GPU", unit: .percent, source: src, maxDemand: .fast,
                  range: 0...100, history: true, note: "Device Utilization %, as Activity Monitor's GPU History"),
            .leaf("gpu.renderer", "GPU renderer", short: "REND", unit: .percent, source: src, maxDemand: .fast,
                  range: 0...100, history: true),
            .leaf("gpu.tiler", "GPU tiler", short: "TILE", unit: .percent, source: src, maxDemand: .fast,
                  range: 0...100, history: true),
            .leaf("gpu.memoryInUse", "GPU memory in use", short: "GMEM", unit: .bytes, source: src, maxDemand: .live,
                  history: true, note: "System memory the GPU is using now (unified memory)"),
            .leaf("gpu.memoryAllocated", "GPU memory allocated", short: "GALC", unit: .bytes, source: src,
                  maxDemand: .live, note: "System memory allocated for the GPU"),
        ]
        var out = all.filter { present.contains($0.id) }
        if cores != nil {
            out.append(.leaf("gpu.cores", "GPU cores", short: "GPUC", unit: .count,
                             source: .undocumentedKey("IORegistry IOAccelerator gpu-core-count"), maxDemand: .event))
        }
        return out
    }

    func sample() -> [MetricReading] {
        let now = Date()
        var out = Self.read(Self.statistics(entry), now: now)
        if let cores { out.append(.number("gpu.cores", cores, at: now)) }
        return out
    }

    static func statistics(_ entry: io_registry_entry_t) -> [String: Any]? {
        guard entry != 0 else { return nil }
        return IORegistry.property(entry, statisticsKey) as? [String: Any]
    }

    /// Pure conversion of a `PerformanceStatistics` dictionary. Percentages are clamped to 0...100.
    static func read(_ stats: [String: Any]?, now: Date = Date()) -> [MetricReading] {
        guard let stats else { return [] }
        return keys.compactMap { id, key in
            guard let value = (stats[key] as? NSNumber)?.doubleValue, value.isFinite, value >= 0 else { return nil }
            let isPercent = key.hasSuffix("%")
            return .number(id, isPercent ? min(100, value) : value, at: now)
        }
    }
}
