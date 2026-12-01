import Foundation
import QalmCore

/// The Power probe group. Every factory here is listed in `ProbeRegistry.all`.
enum PowerProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(PowerSourcesProbe.self) { _ in PowerSourcesProbe() },
        ProbeFactory(PowerAssertionsProbe.self) { _ in PowerAssertionsProbe() },
        ProbeFactory(BatteryElectricalProbe.self) { _ in BatteryElectricalProbe() },
        ProbeFactory(BatteryHealthProbe.self) { _ in BatteryHealthProbe() },
    ]
}
