import Darwin
import Foundation
import IOKit

/// Per-CPU tick counters from `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` (public) and the
/// pure arithmetic that turns two reads into percentages.
enum CPUTicks {
    /// One CPU's counters in `CPU_STATE_*` order: user, system, idle, nice. `natural_t` counters
    /// wrap at 2^32, so deltas use wrapping subtraction.
    struct Core: Equatable, Sendable {
        var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
    }

    struct Load: Equatable, Sendable {
        var total: Double
        var user: Double
        var system: Double
        var perCore: [Double]
    }

    /// The host port, taken once: every `mach_host_self()` call adds a send-right reference.
    private static let host = mach_host_self()

    /// One read of every logical CPU, in logical CPU order. The array the kernel returns is
    /// `vm_deallocate`d on every call (SENSORS.md: it leaks otherwise).
    static func read() -> [Core]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        guard Int(infoCount) >= Int(cpuCount) * stride else { return nil }
        return (0..<Int(cpuCount)).map { i in
            let base = i * stride
            return Core(user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                        system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                        idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                        nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }
    }

    /// The load since `baseline`, which moves to `current` only when a load came out (so a read
    /// too soon after the last one keeps the old baseline instead of reporting a 1-tick artefact).
    /// A changed CPU count resets the baseline.
    static func advance(_ baseline: inout [Core]?, to current: [Core]) -> Load? {
        guard let previous = baseline, previous.count == current.count else {
            baseline = current
            return nil
        }
        guard let load = load(previous: previous, current: current) else { return nil }
        baseline = current
        return load
    }

    /// Load between two reads, 0...100. User includes nice (as Activity Monitor). nil when the CPU
    /// count changed or fewer ticks elapsed than there are CPUs (under about 10 ms: the
    /// percentages would be 0 or 100 artefacts of single ticks).
    static func load(previous: [Core], current: [Core]) -> Load? {
        guard !previous.isEmpty, previous.count == current.count else { return nil }
        var sumUser = 0.0, sumSystem = 0.0, sumAll = 0.0
        var perCore: [Double] = []
        perCore.reserveCapacity(current.count)
        for (a, b) in zip(previous, current) {
            let user = Double(b.user &- a.user) + Double(b.nice &- a.nice)
            let system = Double(b.system &- a.system)
            let idle = Double(b.idle &- a.idle)
            let all = user + system + idle
            perCore.append(all > 0 ? clamp((user + system) / all * 100) : 0)
            sumUser += user
            sumSystem += system
            sumAll += all
        }
        guard sumAll >= Double(current.count) else { return nil }
        return Load(total: clamp((sumUser + sumSystem) / sumAll * 100), user: clamp(sumUser / sumAll * 100),
                    system: clamp(sumSystem / sumAll * 100), perCore: perCore)
    }

    static func clamp(_ v: Double) -> Double { min(100, max(0, v)) }
}

/// Which cluster each logical CPU belongs to, from the undocumented IORegistry keys
/// `cluster-type` ("E"/"P") and `logical-cpu-id` on the `IOPlatformDevice` CPU nodes.
enum CoreMap {
    enum Cluster: String, Sendable { case efficiency = "E", performance = "P" }

    /// Reads every `IOPlatformDevice` that has a `cluster-type`, key by key. Called once.
    static func read() -> [Int: Cluster] {
        var entries: [(clusterType: Any?, logicalID: Any?)] = []
        IORegistry.forEach(className: "IOPlatformDevice") { service in
            guard let type = IORegistry.property(service, "cluster-type") else { return }
            entries.append((type, IORegistry.property(service, "logical-cpu-id")))
        }
        return parse(entries)
    }

    /// Pure parse. `cluster-type` is Data "E\0"/"P\0" (or a string); `logical-cpu-id` is a number
    /// or a little-endian u32 in Data. Unknown cluster letters and duplicate IDs are dropped.
    static func parse(_ entries: [(clusterType: Any?, logicalID: Any?)]) -> [Int: Cluster] {
        var map: [Int: Cluster] = [:]
        for entry in entries {
            guard let letter = string(entry.clusterType), let cluster = Cluster(rawValue: letter),
                  let id = integer(entry.logicalID), id >= 0, map[id] == nil else { continue }
            map[id] = cluster
        }
        return map
    }

    /// The map only counts when it covers logical CPUs 0..<cpuCount exactly (SENSORS.md: never
    /// assume the order). Otherwise the cluster leaves stay hidden.
    static func isComplete(_ map: [Int: Cluster], cpuCount: Int) -> Bool {
        cpuCount > 0 && map.count == cpuCount && (0..<cpuCount).allSatisfy { map[$0] != nil }
    }

    /// Mean of the per-core loads of each cluster.
    static func clusterLoads(perCore: [Double], map: [Int: Cluster]) -> [Cluster: Double] {
        var sums: [Cluster: (Double, Int)] = [:]
        for (cpu, load) in perCore.enumerated() {
            guard let cluster = map[cpu] else { continue }
            let s = sums[cluster] ?? (0, 0)
            sums[cluster] = (s.0 + load, s.1 + 1)
        }
        return sums.mapValues { $0.0 / Double($0.1) }
    }

    /// "E 0–5 · P 6–9" (ranges collapsed; lists when not contiguous).
    static func text(_ map: [Int: Cluster]) -> String {
        [Cluster.efficiency, .performance].compactMap { cluster -> String? in
            let ids = map.filter { $0.value == cluster }.map(\.key).sorted()
            guard let first = ids.first, let last = ids.last else { return nil }
            let contiguous = last - first + 1 == ids.count
            let list = contiguous && ids.count > 1 ? "\(first)–\(last)" : ids.map(String.init).joined(separator: ",")
            return "\(cluster.rawValue) \(list)"
        }.joined(separator: " · ")
    }

    static func string(_ value: Any?) -> String? {
        if let s = value as? String { return s.trimmingCharacters(in: .controlCharacters) }
        if let d = value as? Data {
            let bytes = d.prefix { $0 != 0 }
            return String(bytes: bytes, encoding: .ascii)
        }
        return nil
    }

    static func integer(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let d = value as? Data, d.count >= 4 {
            return Int(d.prefix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) })
        }
        return nil
    }
}
