import Foundation
import QalmCore

/// The Display probe group. Every factory here is listed in `ProbeRegistry.all`.
///
/// Not shipped: `display.external.edid` and `display.external.ddc` (no external display to verify
/// against). `display.brightnessEvents` is a change watch that runs only while listened to.
enum DisplayProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(DisplayGeometryProbe.self) { _ in DisplayGeometryProbe() },
        ProbeFactory(DisplayBacklightProbe.self) { _ in DisplayBacklightProbe() },
        ProbeFactory(DisplayBrightnessWatchProbe.self) { _ in DisplayBrightnessWatchProbe() },
        ProbeFactory(DisplayRegistryProbe.self) { _ in DisplayRegistryProbe() },
        ProbeFactory(DisplayColorProbe.self) { _ in DisplayColorProbe() },
    ]
}
