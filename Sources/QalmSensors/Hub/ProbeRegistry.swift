import Foundation

/// Every probe of the 4.5 catalogue, grouped as in that section. Order is catalogue order.
enum ProbeRegistry {
    static var all: [ProbeFactory] {
        PowerProbes.factories + ThermalProbes.factories + ComputeProbes.factories + MemoryProbes.factories
            + StorageProbes.factories + DisplayProbes.factories + AudioProbes.factories + InputProbes.factories
            + NetworkProbes.factories + PeripheralProbes.factories + SystemProbes.factories + SecurityProbes.factories
    }
}
