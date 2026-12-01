import Foundation
import QalmCore
import SystemConfiguration

/// IP addresses of the primary interface, the router and the DNS servers (spec 4.5 "Network", class P,
/// identifying). Addresses come from `getifaddrs` for the primary interface; router and DNS from
/// SCDynamicStore. Event-driven on the same store keys. Verified against `scutil` and `netstat` on this Mac.
final class NetworkAddressesProbe: SensorProbe, @unchecked Sendable {
    static let id = "network.addresses"
    static let isUndocumented = false
    static let title = "Network addresses"
    static let metricIDs: [MetricID] = ["network.ipv4", "network.ipv6", "network.router", "network.dns"]
    var hasEvents: Bool { true }
    var budget: TimeInterval { 0.1 }

    private var store: SCDynamicStore?
    private let watcher = NetworkStoreWatcher(
        keys: ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "State:/Network/Global/DNS"],
        patterns: ["State:/Network/Interface/.*/IPv4", "State:/Network/Interface/.*/IPv6"])

    func discover() -> [MetricDescriptor] {
        let values = read()
        let ids = Set(values.map(\.id))
        let sc = MetricSource.publicAPI("SCDynamicStore State:/Network/Global")
        let ga = MetricSource.publicAPI("getifaddrs")
        var out: [MetricDescriptor] = []
        if ids.contains("network.ipv4") {
            out.append(.leaf("network.ipv4", "IPv4 address", short: "IPV4", unit: .none, source: ga, maxDemand: .event, identifying: true))
        }
        if ids.contains("network.ipv6") {
            out.append(.leaf("network.ipv6", "IPv6 address", short: "IPV6", unit: .none, source: ga, maxDemand: .event, identifying: true))
        }
        if ids.contains("network.router") {
            out.append(.leaf("network.router", "Router", short: "GW", unit: .none, source: sc, maxDemand: .event, identifying: true))
        }
        if ids.contains("network.dns") {
            out.append(.leaf("network.dns", "DNS servers", short: "DNS", unit: .none, source: sc, maxDemand: .event, identifying: true))
        }
        return out
    }

    func sample() -> [MetricReading] { read() }

    private func read() -> [MetricReading] {
        if store == nil { store = NetworkSystem.makeStore() }
        guard let primary = NetworkSystem.primaryInterface(store) else { return [] }
        let now = Date()
        var out: [MetricReading] = []
        let picked = NetworkSystem.pickAddresses(NetworkSystem.interfaceAddresses(), interface: primary)
        if let v4 = picked.ipv4 { out.append(.text("network.ipv4", v4, at: now)) }
        if let v6 = picked.ipv6 { out.append(.text("network.ipv6", v6, at: now)) }
        if let router = Self.router(NetworkSystem.globalState(store, "State:/Network/Global/IPv4"),
                                    NetworkSystem.globalState(store, "State:/Network/Global/IPv6")) {
            out.append(.text("network.router", router, at: now))
        }
        if let dns = Self.dnsText(NetworkSystem.globalState(store, "State:/Network/Global/DNS")) {
            out.append(.text("network.dns", dns, at: now))
        }
        return out
    }

    static func router(_ ipv4: [String: Any]?, _ ipv6: [String: Any]?) -> String? {
        (ipv4?["Router"] as? String) ?? (ipv6?["Router"] as? String)
    }

    static func dnsText(_ dns: [String: Any]?) -> String? {
        guard let servers = dns?["ServerAddresses"] as? [String], !servers.isEmpty else { return nil }
        return servers.joined(separator: ", ")
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        watcher.start { [weak self] in
            guard let self else { return }
            emit(self.read())
        }
    }

    func stopEvents() { watcher.stop() }
}
