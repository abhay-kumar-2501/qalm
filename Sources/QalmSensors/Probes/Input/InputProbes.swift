import Foundation
import QalmCore

/// The Input probe group. Every factory here is listed in `ProbeRegistry.all`.
enum InputProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(TrackpadInfoProbe.self) { _ in TrackpadInfoProbe() },
        ProbeFactory(TrackpadPressureProbe.self) { _ in TrackpadPressureProbe() },
        ProbeFactory(KeyboardBacklightProbe.self) { _ in KeyboardBacklightProbe() },
        ProbeFactory(InputSourceProbe.self) { _ in InputSourceProbe() },
        ProbeFactory(LidProbe.self) { _ in LidProbe() },
    ]
}
