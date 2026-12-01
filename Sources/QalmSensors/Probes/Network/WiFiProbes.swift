import CoreWLAN
import Foundation
import QalmCore

/// CoreWLAN event listener. Registration works without Location permission (verified on this Mac:
/// `startMonitoringEvent` does not throw); the radio values themselves never needed it.
final class WiFiEventListener: NSObject, CWEventDelegate, @unchecked Sendable {
    private let onEvent: @Sendable () -> Void
    private let client: CWWiFiClient
    private static let events: [CWEventType] = [.linkDidChange, .ssidDidChange, .bssidDidChange,
                                                .countryCodeDidChange, .modeDidChange, .powerDidChange]

    init(client: CWWiFiClient, onEvent: @escaping @Sendable () -> Void) {
        self.client = client
        self.onEvent = onEvent
        super.init()
        client.delegate = self
        for type in Self.events { try? client.startMonitoringEvent(with: type) }
    }

    func stop() {
        try? client.stopMonitoringAllEvents()
        client.delegate = nil
    }

    func linkDidChangeForWiFiInterface(withName interfaceName: String) { onEvent() }
    func ssidDidChangeForWiFiInterface(withName interfaceName: String) { onEvent() }
    func bssidDidChangeForWiFiInterface(withName interfaceName: String) { onEvent() }
    func countryCodeDidChangeForWiFiInterface(withName interfaceName: String) { onEvent() }
    func modeDidChangeForWiFiInterface(withName interfaceName: String) { onEvent() }
    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) { onEvent() }
}

/// Wi-Fi radio values from CoreWLAN (spec 4.5 "Network", class P): signal, noise, SNR, Tx rate, PHY
/// mode, channel, band, width and security. `sample()` returns all nine every time; the hub reuses
/// readings for 2 s (0.5 Hz) and `CWEventDelegate` events push an immediate refresh when the link changes.
/// `transmitPower` is never read (implausible 1496 mW) and neither is the hardware address.
final class WiFiRadioProbe: SensorProbe, @unchecked Sendable {
    static let id = "wifi.radio"
    static let isUndocumented = false
    static let title = "Wi-Fi radio (CoreWLAN)"
    static let metricIDs: [MetricID] = [
        "wifi.rssi", "wifi.noise", "wifi.snr", "wifi.txRate", "wifi.phyMode",
        "wifi.channel", "wifi.band", "wifi.width", "wifi.security",
    ]
    var hasEvents: Bool { true }
    var minimumInterval: TimeInterval { 2 }

    private let client = CWWiFiClient.shared()
    private var listener: WiFiEventListener?

    func discover() -> [MetricDescriptor] {
        guard client.interface() != nil else { return [] }
        let src = MetricSource.publicAPI("CWInterface")
        return [
            .leaf("wifi.rssi", "Wi-Fi signal", short: "RSSI", unit: .dBm, source: src, maxDemand: .live,
                  range: -100...(-30), warnBelow: -70, criticalBelow: -80, history: true),
            .leaf("wifi.noise", "Wi-Fi noise", short: "NOIS", unit: .dBm, source: src, maxDemand: .live,
                  range: -110...(-70), history: true),
            .leaf("wifi.snr", "Signal to noise", short: "SNR", unit: .decibels, source: src, maxDemand: .live,
                  range: 0...60, warnBelow: 20, criticalBelow: 10, history: true),
            .leaf("wifi.txRate", "Wi-Fi link rate", short: "TXR", unit: .megabitsPerSecond, source: src, maxDemand: .live,
                  history: true, note: "Negotiated rate, not throughput"),
            .leaf("wifi.phyMode", "Wi-Fi standard", short: "PHY", unit: .none, source: src, maxDemand: .live),
            .leaf("wifi.channel", "Wi-Fi channel", short: "CH", unit: .none, source: src, maxDemand: .event),
            .leaf("wifi.band", "Wi-Fi band", short: "BAND", unit: .none, source: src, maxDemand: .event),
            .leaf("wifi.width", "Channel width", short: "WID", unit: .none, source: src, maxDemand: .event),
            .leaf("wifi.security", "Wi-Fi security", short: "SEC", unit: .none, source: src, maxDemand: .event),
        ]
    }

    func sample() -> [MetricReading] {
        guard let wifi = client.interface(), wifi.powerOn() else { return [] }
        let now = Date()
        var out: [MetricReading] = []
        let rssi = wifi.rssiValue()
        // 0 dBm means "not associated"; the other fields are then meaningless too.
        guard rssi != 0 else { return [] }
        let noise = wifi.noiseMeasurement()
        out.append(.number("wifi.rssi", Double(rssi), at: now))
        out.append(.number("wifi.noise", Double(noise), at: now))
        out.append(.number("wifi.snr", Double(rssi - noise), at: now))
        let rate = wifi.transmitRate()
        if rate > 0 { out.append(.number("wifi.txRate", rate, at: now)) }
        if let phy = Self.phyModeText(raw: wifi.activePHYMode().rawValue) { out.append(.text("wifi.phyMode", phy, at: now)) }
        if let channel = wifi.wlanChannel() {
            out.append(.text("wifi.channel", String(channel.channelNumber), at: now))
            if let band = Self.bandText(raw: channel.channelBand.rawValue) { out.append(.text("wifi.band", band, at: now)) }
            if let width = Self.widthText(raw: channel.channelWidth.rawValue) { out.append(.text("wifi.width", width, at: now)) }
        }
        if let security = Self.securityText(raw: wifi.security().rawValue) { out.append(.text("wifi.security", security, at: now)) }
        return out
    }

    // MARK: Pure mappings (CWPHYMode, CWChannelBand, CWChannelWidth, CWSecurity raw values)

    static func phyModeText(raw: Int) -> String? {
        switch raw {
        case 1: "802.11a"
        case 2: "802.11b"
        case 3: "802.11g"
        case 4: "802.11n"
        case 5: "802.11ac"
        case 6: "802.11ax"
        case 7: "802.11be"
        default: nil
        }
    }

    static func bandText(raw: Int) -> String? {
        switch raw {
        case 1: "2.4 GHz"
        case 2: "5 GHz"
        case 3: "6 GHz"
        default: nil
        }
    }

    static func widthText(raw: Int) -> String? {
        switch raw {
        case 1: "20 MHz"
        case 2: "40 MHz"
        case 3: "80 MHz"
        case 4: "160 MHz"
        default: nil
        }
    }

    static func securityText(raw: Int) -> String? {
        switch raw {
        case 0: "Open"
        case 1: "WEP"
        case 2: "WPA Personal"
        case 3: "WPA/WPA2 Personal"
        case 4: "WPA2 Personal"
        case 5: "Personal"
        case 6: "Dynamic WEP"
        case 7: "WPA Enterprise"
        case 8: "WPA/WPA2 Enterprise"
        case 9: "WPA2 Enterprise"
        case 10: "Enterprise"
        case 11: "WPA3 Personal"
        case 12: "WPA3 Enterprise"
        case 13: "WPA3 Transition"
        case 14: "OWE"
        case 15: "OWE Transition"
        default: nil
        }
    }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        listener?.stop()
        listener = WiFiEventListener(client: client) { [weak self] in
            guard let self else { return }
            emit(self.sample())
        }
    }

    func stopEvents() {
        listener?.stop()
        listener = nil
    }
}

/// SSID, BSSID and country code (spec 4.5 "Network", identifying). They need Location permission and
/// are nil without it, so a leaf is only discovered when the user opted in to "Show Wi-Fi network name"
/// AND CoreWLAN returns a value now.
final class WiFiIdentityProbe: SensorProbe, @unchecked Sendable {
    static let id = "wifi.identity"
    static let isUndocumented = false
    static let title = "Wi-Fi network name (CoreWLAN, needs Location)"
    static let metricIDs: [MetricID] = ["wifi.ssid", "wifi.bssid", "wifi.country"]
    var hasEvents: Bool { true }

    private let options: SensorOptions
    private let client = CWWiFiClient.shared()
    private var listener: WiFiEventListener?

    init(options: SensorOptions) { self.options = options }

    func discover() -> [MetricDescriptor] {
        guard options.showWiFiName, let wifi = client.interface() else { return [] }
        let src = MetricSource.publicAPI("CWInterface")
        var out: [MetricDescriptor] = []
        if wifi.ssid() != nil {
            out.append(.leaf("wifi.ssid", "Wi-Fi network", short: "SSID", unit: .none, source: src, maxDemand: .event,
                             identifying: true, note: "Needs Location permission"))
        }
        if wifi.bssid() != nil {
            out.append(.leaf("wifi.bssid", "Access point", short: "BSSID", unit: .none, source: src, maxDemand: .event,
                             identifying: true, note: "Needs Location permission"))
        }
        if wifi.countryCode() != nil {
            out.append(.leaf("wifi.country", "Wi-Fi country", short: "CC", unit: .none, source: src, maxDemand: .event,
                             identifying: true, note: "Needs Location permission"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        guard options.showWiFiName, let wifi = client.interface() else { return [] }
        let now = Date()
        var out: [MetricReading] = []
        if let ssid = wifi.ssid() { out.append(.text("wifi.ssid", ssid, at: now)) }
        if let bssid = wifi.bssid() { out.append(.text("wifi.bssid", bssid, at: now)) }
        if let country = wifi.countryCode() { out.append(.text("wifi.country", country, at: now)) }
        return out
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        listener?.stop()
        listener = WiFiEventListener(client: client) { [weak self] in
            guard let self else { return }
            emit(self.sample())
        }
    }

    func stopEvents() {
        listener?.stop()
        listener = nil
    }
}
