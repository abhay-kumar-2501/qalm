import Foundation
import QalmCore

/// The core-to-cluster map and the DVFS tables from undocumented IORegistry keys, and the
/// per-cluster load derived from per-core ticks with that map (spec 4.5 "CPU", class U).
///
/// No fallback grouping: the documented perflevel order (perflevel 0 = Performance) is the
/// opposite of the logical CPU order on this Mac (cpu0–5 are Efficiency), so guessing from it would
/// be wrong. Without a complete map the cluster leaves stay hidden.
final class CPUClusterProbe: SensorProbe, @unchecked Sendable {
    static let id = "cpu.clusters"
    static let isUndocumented = true
    static let title = "CPU clusters and DVFS tables (IORegistry)"
    static let metricIDs: [MetricID] = ["cpu.coreMap", "cpu.load.pCluster", "cpu.load.eCluster", "cpu.dvfsTables"]

    private var map: [Int: CoreMap.Cluster] = [:]
    private var mapText: String?
    private var tablesText: String?
    private var previous: [CPUTicks.Core]?

    func discover() -> [MetricDescriptor] {
        var out: [MetricDescriptor] = []
        let mapSource = MetricSource.undocumentedKey("IORegistry IOPlatformDevice cluster-type, logical-cpu-id")
        if let ticks = CPUTicks.read() {
            let found = CoreMap.read()
            if CoreMap.isComplete(found, cpuCount: ticks.count) {
                map = found
                mapText = CoreMap.text(found)
                previous = ticks
                out.append(.leaf("cpu.coreMap", "Core map", short: "CMAP", unit: .none, source: mapSource,
                                 maxDemand: .event, note: "Logical CPU numbers of each cluster"))
                let derived = MetricSource.derived("cpu.load.perCore grouped by cpu.coreMap")
                if found.values.contains(.performance) {
                    out.append(.leaf("cpu.load.pCluster", "P-cluster load", short: "PCPU", unit: .percent, source: derived,
                                     maxDemand: .fast, range: 0...100, history: true,
                                     note: "Mean of the performance cores' loads"))
                }
                if found.values.contains(.efficiency) {
                    out.append(.leaf("cpu.load.eCluster", "E-cluster load", short: "ECPU", unit: .percent, source: derived,
                                     maxDemand: .fast, range: 0...100, history: true,
                                     note: "Mean of the efficiency cores' loads"))
                }
            }
        }
        tablesText = DVFSTable.text(DVFSTable.read())
        if tablesText != nil {
            out.append(.leaf("cpu.dvfsTables", "DVFS tables", short: "DVFS", unit: .none,
                             source: .undocumentedKey("IORegistry pmgr voltage-states*, sgx perf-states"), maxDemand: .event,
                             note: "Frequency steps of each cluster and the GPU; key meanings are community-documented"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        let now = Date()
        var out: [MetricReading] = []
        if let mapText { out.append(.text("cpu.coreMap", mapText, at: now)) }
        if let tablesText { out.append(.text("cpu.dvfsTables", tablesText, at: now)) }
        guard !map.isEmpty, let current = CPUTicks.read(), current.count == map.count,
              let load = CPUTicks.advance(&previous, to: current) else { return out }
        let clusters = CoreMap.clusterLoads(perCore: load.perCore, map: map)
        if let p = clusters[.performance] { out.append(.number("cpu.load.pCluster", p, at: now)) }
        if let e = clusters[.efficiency] { out.append(.number("cpu.load.eCluster", e, at: now)) }
        return out
    }
}
