import Foundation
import QalmCore

/// Every probe of the 4.5 catalogue, grouped as in that section. Order is catalogue order.
enum ProbeRegistry {
    static var all: [ProbeFactory] {
        PowerProbes.factories + ThermalProbes.factories + ComputeProbes.factories + MemoryProbes.factories
            + StorageProbes.factories + DisplayProbes.factories + AudioProbes.factories + InputProbes.factories
            + NetworkProbes.factories + PeripheralProbes.factories + SystemProbes.factories + SecurityProbes.factories
    }
}

/// Which probes a hub loads (spec 4.1). The full app loads the whole catalogue; the Island-only app
/// loads only what the Island reads, so nothing else is discovered, sampled or subscribed.
public enum SensorProfile: Sendable, Equatable {
    case full
    case island
}

/// The metrics the Island reads from the hub: volume, output and microphone state, the apps using
/// audio, and brightness changes. Adding a metric here adds its probe to the island profile.
public let islandMetrics: [MetricID] = [
    "audio.output.volume", "audio.output.volumeDB", "audio.output.muted", "audio.output.device",
    "audio.output.transport", "audio.input.muted", "audio.input.inUse", "audio.clients",
    "display.brightnessEvents",
]

extension ProbeRegistry {
    /// The probes of `factories` that `profile` loads, in their order.
    static func filter(_ factories: [ProbeFactory], for profile: SensorProfile) -> [ProbeFactory] {
        switch profile {
        case .full: factories
        case .island: factories.filter { !Set($0.metricIDs).isDisjoint(with: islandMetrics) }
        }
    }

    static func factories(for profile: SensorProfile) -> [ProbeFactory] { filter(all, for: profile) }
}
