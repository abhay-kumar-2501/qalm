import Foundation
import QalmCore

/// The Network probe group (also holds the Wi-Fi probes: Connectivity page). Every factory here is
/// listed in `ProbeRegistry.all`.
///
/// `network.quality` is not produced: it runs `/usr/bin/networkQuality` on demand only and the hub has
/// no trigger API for that, so it stays hidden. Neither is `wifi.txPower` (implausible value).
enum NetworkProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(NetworkLinkProbe.self) { _ in NetworkLinkProbe() },
        ProbeFactory(NetworkThroughputProbe.self) { _ in NetworkThroughputProbe() },
        ProbeFactory(NetworkAddressesProbe.self) { _ in NetworkAddressesProbe() },
        ProbeFactory(WiFiRadioProbe.self) { _ in WiFiRadioProbe() },
        ProbeFactory(WiFiIdentityProbe.self) { WiFiIdentityProbe(options: $0) },
    ]
}
