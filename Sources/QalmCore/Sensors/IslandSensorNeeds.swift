import Foundation

/// The hub metrics the Island's own sources subscribe to: volume and output, microphone and camera
/// use, the apps playing audio, brightness changes, power and the battery glance, Bluetooth and
/// Focus. One list in Core, so the Island-only sensor profile (`islandMetrics` in QalmSensors) and the
/// QalmIsland test that checks it against the sources' subscriptions (both directions) cannot drift:
/// a metric an Island source starts reading must be added here, or that test fails.
///
/// `system.focus` has no probe yet (the Focus activity stays off until one exists); every other
/// metric is served by a probe the island profile loads. Nothing here polls at idle: each is an
/// event, or passive, or only subscribed (live 1 Hz, slow 60 s) while the Island is open.
public enum IslandSensorNeeds {
    public static let metrics: [MetricID] = [
        // Audio (volume, output, microphone, apps playing), camera, brightness.
        "audio.output.volume", "audio.output.volumeDB", "audio.output.muted", "audio.output.device",
        "audio.output.transport", "audio.output.sampleRate", "audio.output.bitDepth",
        "audio.input.muted", "audio.input.inUse", "audio.clients",
        "camera.inUse", "display.brightnessEvents",
        // Power and the battery glance.
        "power.source", "battery.isCharging", "battery.percent", "power.adapter.watts", "power.adapter.name",
        "power.adapter.contract", "battery.voltage", "battery.amperage", "battery.timeRemaining",
        "power.systemLoad", "battery.cycles", "battery.health",
        // Bluetooth and Focus.
        "bluetooth.connectEvents", "bluetooth.device.battery", "system.focus",
    ]
}
