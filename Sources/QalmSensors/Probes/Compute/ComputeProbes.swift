import Foundation
import QalmCore

/// The Compute probe group. Every factory here is listed in `ProbeRegistry.all`.
enum ComputeProbes {
    static let factories: [ProbeFactory] = [
        // P: public APIs, kept while "Undocumented sensors" is off.
        ProbeFactory(CPULoadProbe.self) { _ in CPULoadProbe() },
        ProbeFactory(ChipInfoProbe.self) { _ in ChipInfoProbe() },
        // U: undocumented IORegistry keys and libproc.
        ProbeFactory(CPUClusterProbe.self) { _ in CPUClusterProbe() },
        ProbeFactory(GPUStatsProbe.self) { _ in GPUStatsProbe() },
        ProbeFactory(CPUTopProbe.self) { _ in CPUTopProbe() },
        // X: libIOReport.
        ProbeFactory(IOReportProbe.self) { _ in IOReportProbe() },
    ]
}
