// Probe: per-interface byte counters (getifaddrs, P), Wi-Fi via CoreWLAN (P), VPN/utun interfaces. No external calls. Run: swift network.swift
import Foundation
import CoreWLAN
import SystemConfiguration

func counters() -> [String: (UInt64, UInt64, Bool)] {
    var out: [String: (UInt64, UInt64, Bool)] = [:]
    var ifa: UnsafeMutablePointer<ifaddrs>?; getifaddrs(&ifa); defer { freeifaddrs(ifa) }
    var p = ifa
    while let i = p {
        if i.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let d = i.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
            // if_data counters are 32-bit and wrap at 4 GB; use sysctl NET_RT_IFLIST2 (if_data64) for long-running totals.
            out[String(cString: i.pointee.ifa_name)] = (UInt64(d.pointee.ifi_ibytes), UInt64(d.pointee.ifi_obytes), (i.pointee.ifa_flags & UInt32(IFF_UP)) != 0)
        }
        p = i.pointee.ifa_next
    }
    return out
}
let a = counters(); Thread.sleep(forTimeInterval: 1); let b = counters()
print("== Interfaces (getifaddrs AF_LINK, 32-bit counters) ==")
for (n, v) in b.sorted(by: { $0.key < $1.key }) where v.2 && (v.0 > 0 || v.1 > 0) {
    let o = a[n] ?? v
    print(String(format: "  %-8@ in %8.1f KB/s out %8.1f KB/s (counters in=%llu out=%llu)", n as NSString, Double(v.0 &- o.0) / 1e3, Double(v.1 &- o.1) / 1e3, v.0, v.1))
}
print("  utun/ipsec/ppp interfaces:", b.keys.filter { $0.hasPrefix("utun") || $0.hasPrefix("ipsec") || $0.hasPrefix("ppp") }.sorted())
if let s = SCDynamicStoreCreate(nil, "probe" as CFString, nil, nil), let g = SCDynamicStoreCopyValue(s, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
    print("  primary interface:", g["PrimaryInterface"] ?? "?", " (SCDynamicStore, P)")
}

print("== CoreWLAN (P) ==")
if let w = CWWiFiClient.shared().interface() {
    print("  interface=\(w.interfaceName ?? "?") powerOn=\(w.powerOn()) ssid=\(w.ssid() ?? "nil (needs Location)") bssid=\(w.bssid() ?? "nil (needs Location)")")
    print("  rssi=\(w.rssiValue()) dBm noise=\(w.noiseMeasurement()) dBm SNR=\(w.rssiValue() - w.noiseMeasurement()) dB txRate=\(w.transmitRate()) Mbps txPower=\(w.transmitPower()) mW")
    if let c = w.wlanChannel() { print("  channel=\(c.channelNumber) band=\(c.channelBand.rawValue) (1=2.4,2=5,3=6 GHz) width=\(c.channelWidth.rawValue) (1=20,2=40,3=80,4=160 MHz)") }
    print("  phyMode=\(w.activePHYMode().rawValue) (4=n,5=ac,6=ax,7=be) security=\(w.security().rawValue) interfaceMode=\(w.interfaceMode().rawValue) countryCode=\(w.countryCode() ?? "nil")")
    print("  hardwareAddress=\(w.hardwareAddress() != nil ? "<present, omitted>" : "nil")")
}
