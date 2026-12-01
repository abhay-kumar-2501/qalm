import Foundation
import QalmCore

/// The Network probe group (also holds the Wi-Fi probes: Connectivity page). Every factory here is
/// listed in `ProbeRegistry.all`.
///
/// `network.quality` is listed by `NetworkQualityProbe` but never sampled: the network test records
/// it (`OnDemandRead.recorded`). `wifi.txPower` is not produced (implausible value).
enum NetworkProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(NetworkLinkProbe.self) { _ in NetworkLinkProbe() },
        ProbeFactory(NetworkThroughputProbe.self) { _ in NetworkThroughputProbe() },
        ProbeFactory(NetworkAddressesProbe.self) { _ in NetworkAddressesProbe() },
        ProbeFactory(WiFiRadioProbe.self) { _ in WiFiRadioProbe() },
        ProbeFactory(WiFiIdentityProbe.self) { WiFiIdentityProbe(options: $0) },
        ProbeFactory(NetworkQualityProbe.self) { _ in NetworkQualityProbe() },
    ]
}
