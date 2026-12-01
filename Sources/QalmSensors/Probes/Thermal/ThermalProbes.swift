import Foundation
import QalmCore

/// The Thermal probe group. Every factory here is listed in `ProbeRegistry.all`.
enum ThermalProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(ThermalStateProbe.self) { _ in ThermalStateProbe() },
        ProbeFactory(ThermalPressureProbe.self) { _ in ThermalPressureProbe() },
        ProbeFactory(HIDThermalProbe.self) { _ in HIDThermalProbe() },
        ProbeFactory(SMCProbe.self) { _ in SMCProbe() },
    ]
}
