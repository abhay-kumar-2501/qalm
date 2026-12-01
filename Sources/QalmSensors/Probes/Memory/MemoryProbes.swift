import Foundation
import QalmCore

/// The Memory probe group. Every factory here is listed in `ProbeRegistry.all`.
enum MemoryProbes {
    static let factories: [ProbeFactory] = [
        // P: host_statistics64, vm.swapusage.
        ProbeFactory(MemoryStatsProbe.self) { _ in MemoryStatsProbe() },
        // U: undocumented kern.memorystatus sysctls (+ public dispatch events).
        ProbeFactory(MemoryPressureProbe.self) { _ in MemoryPressureProbe() },
    ]
}
