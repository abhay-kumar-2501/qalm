import Foundation

/// The hub metrics the Island's own sources subscribe to (volume and output, microphone and camera
/// use, the apps playing audio, brightness changes). One list in Core, so the Island-only sensor
/// profile (`islandMetrics` in QalmSensors) and a QalmIsland test that checks the sources against
/// it cannot drift apart: a metric a source starts reading must be added here.
public enum IslandSensorNeeds {
    public static let metrics: [MetricID] = [
        "audio.output.volume", "audio.output.volumeDB", "audio.output.muted", "audio.output.device",
        "audio.output.transport", "audio.output.sampleRate", "audio.output.bitDepth",
        "audio.input.muted", "audio.input.inUse", "audio.clients",
        "camera.inUse", "display.brightnessEvents",
    ]
}
