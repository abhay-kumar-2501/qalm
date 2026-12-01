import Foundation
import IOKit

/// DVFS frequency tables from the undocumented IORegistry `pmgr` node (`voltage-states*`, u32
/// pairs of frequency and voltage) and the AGX `sgx` node (`perf-states`), and the pure math that
/// turns IOReport state residency into an average frequency.
enum DVFSTable {
    /// The three tables this Mac needs, in MHz, in registry order (index i is P-state i). The
    /// GPU table keeps its leading 0 Hz "off" entry out.
    struct Tables: Equatable, Sendable {
        var efficiency: [Double]?
        var performance: [Double]?
        var gpu: [Double]?

        var isEmpty: Bool { efficiency == nil && performance == nil && gpu == nil }
    }

    /// pmgr keys tried in order. M4 keeps the frequencies (kHz) in the `-sram` variants; earlier
    /// SoCs kept them (Hz) in the plain keys. A table only counts when it decodes to a plausible,
    /// non-decreasing CPU table.
    static let efficiencyKeys = ["voltage-states1-sram", "voltage-states1"]
    static let performanceKeys = ["voltage-states5-sram", "voltage-states5"]
    static let gpuPmgrKey = "voltage-states9"

    /// Reads the tables once (each property key by key).
    static func read() -> Tables {
        var tables = Tables()
        IORegistry.forEach(matching: IOServiceNameMatching("pmgr")) { pmgr in
            if tables.efficiency == nil { tables.efficiency = firstCPUTable(pmgr, efficiencyKeys) }
            if tables.performance == nil { tables.performance = firstCPUTable(pmgr, performanceKeys) }
            if tables.gpu == nil, let data = IORegistry.property(pmgr, gpuPmgrKey) as? Data {
                tables.gpu = gpuTable(decode(data))
            }
        }
        // The AGX node's own table wins over the pmgr copy.
        IORegistry.forEach(matching: IOServiceNameMatching("sgx")) { sgx in
            if let data = IORegistry.property(sgx, "perf-states") as? Data, let table = gpuTable(decode(data)) {
                tables.gpu = table
            }
        }
        return tables
    }

    private static func firstCPUTable(_ entry: io_registry_entry_t, _ keys: [String]) -> [Double]? {
        for key in keys {
            if let data = IORegistry.property(entry, key) as? Data, let table = cpuTable(decode(data)) { return table }
        }
        return nil
    }

    /// The frequency column of a `voltage-states` / `perf-states` blob (little-endian u32 pairs:
    /// frequency, voltage) in MHz. The unit is decided per table: Hz when the largest entry is at
    /// least 10 000 000 (10 MHz in Hz; 10 GHz in kHz is impossible), otherwise kHz.
    static func decode(_ data: Data) -> [Double] {
        let words = data.count / 4
        guard words >= 2 else { return [] }
        let values: [UInt32] = (0..<words).map { i in
            let o = i * 4
            return data.dropFirst(o).prefix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
        }
        let freqs = stride(from: 0, to: values.count - 1, by: 2).map { Double(values[$0]) }
        let divisor: Double = (freqs.max() ?? 0) >= 10_000_000 ? 1_000_000 : 1_000
        return freqs.map { $0 / divisor }
    }

    /// A CPU table: every entry 100...6000 MHz and non-decreasing; otherwise nil (a table of
    /// something else, like the plain `voltage-states1` on M4).
    static func cpuTable(_ mhz: [Double]) -> [Double]? {
        guard !mhz.isEmpty, mhz.allSatisfy({ (100...6000).contains($0) }),
              zip(mhz, mhz.dropFirst()).allSatisfy({ $0 <= $1 }) else { return nil }
        return mhz
    }

    /// A GPU table: the leading 0 Hz "off" entry dropped, the rest 100...4000 MHz. GPU tables are
    /// not monotonic (variants come in pairs, e.g. 1056/1053), so order is kept as is.
    static func gpuTable(_ mhz: [Double]) -> [Double]? {
        let active = mhz.filter { $0 > 0 }
        guard !active.isEmpty, active.allSatisfy({ (100...4000).contains($0) }) else { return nil }
        return active
    }

    /// Sorted unique MHz values (rounded to whole MHz), for display and for matching an IOReport
    /// state list that is shorter than the raw table.
    static func deduplicated(_ mhz: [Double]) -> [Double] {
        Array(Set(mhz.map { $0.rounded() })).sorted()
    }

    /// IOReport state names that mean "not running" and carry no frequency.
    static func isIdleState(_ name: String) -> Bool {
        let n = name.uppercased()
        return n == "IDLE" || n == "OFF" || n == "DOWN" || n.hasPrefix("IDLE")
    }

    /// Residency-weighted average frequency of one channel, MHz: Σ(residency × f) / Σ residency
    /// over non-idle states only. The k-th non-idle state is the k-th table entry when the counts
    /// match; when the state list matches the de-duplicated table instead, that one is used.
    /// nil when neither matches (wrong table) or the core never left idle.
    static func averageMHz(states: [(name: String, residency: Int64)], table: [Double]) -> Double? {
        let active = states.filter { !isIdleState($0.name) }
        let freqs: [Double]
        if active.count == table.count {
            freqs = table
        } else {
            let unique = deduplicated(table)
            guard active.count == unique.count else { return nil }
            freqs = unique
        }
        var weighted = 0.0, total = 0.0
        for (state, f) in zip(active, freqs) where state.residency > 0 {
            weighted += Double(state.residency) * f
            total += Double(state.residency)
        }
        return total > 0 ? weighted / total : nil
    }

    /// Mean over the cores of a cluster that ran at all.
    static func clusterMHz(_ perCore: [Double?]) -> Double? {
        let values = perCore.compactMap { $0 }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// "E 900–2892 MHz (8): 900 1080 … · P … · GPU …" for `cpu.dvfsTables`.
    static func text(_ tables: Tables) -> String? {
        let parts: [(String, [Double]?)] = [("E", tables.efficiency), ("P", tables.performance), ("GPU", tables.gpu)]
        let lines = parts.compactMap { label, table -> String? in
            guard let table else { return nil }
            let unique = deduplicated(table)
            guard let lo = unique.first, let hi = unique.last else { return nil }
            let list = unique.map { String(Int($0)) }.joined(separator: " ")
            return "\(label) \(Int(lo))–\(Int(hi)) MHz (\(unique.count)): \(list)"
        }
        return lines.isEmpty ? nil : lines.joined(separator: " · ")
    }
}
