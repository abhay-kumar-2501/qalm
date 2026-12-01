import Foundation
import QalmCore

/// SF Symbol for an audio device row (design spec 5.1): chosen from the device name and, for the
/// current output, the `audio.output.transport` leaf. Pure.
enum DeviceSymbols {
    static let laptop = "laptopcomputer"
    static let airPods = "airpodspro"
    static let headphones = "headphones"
    static let speaker = "hifispeaker"
    static let display = "display"
    static let cable = "cable.connector"
    static let defaultOutput = "speaker.wave.2"
    static let defaultInput = "mic"

    /// `transport` is the leaf's text ("Built-In", "Bluetooth", "USB", "HDMI", "DisplayPort",
    /// "AirPlay", "Thunderbolt" ...), nil when unknown or the device is not current.
    static func symbol(name: String, transport: String? = nil, scope: AudioScope = .output) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods") { return airPods }
        if let transport, let symbol = fromTransport(transport.lowercased(), name: lower) { return symbol }
        if ["macbook", "built-in", "built in", "internal", "imac"].contains(where: lower.contains) { return laptop }
        if ["headphone", "headset", "beats", "buds", "earphone"].contains(where: lower.contains) { return headphones }
        if ["homepod", "sonos", "speaker", "soundbar"].contains(where: lower.contains) { return speaker }
        if ["display", "ultrafine", "monitor", "hdmi", "displayport", " tv", "lg "].contains(where: { lower.contains($0) })
            || lower.hasPrefix("lg") { return display }
        if ["usb", "interface", "scarlett", "focusrite", "dock"].contains(where: lower.contains) { return cable }
        return scope == .output ? defaultOutput : defaultInput
    }

    private static func fromTransport(_ transport: String, name: String) -> String? {
        if transport.contains("built") { return laptop }
        if transport.contains("bluetooth") { return headphones }
        if transport.contains("hdmi") || transport.contains("displayport") { return display }
        if transport.contains("airplay") { return speaker }
        if transport.contains("usb") || transport.contains("thunderbolt") { return cable }
        return nil
    }
}
