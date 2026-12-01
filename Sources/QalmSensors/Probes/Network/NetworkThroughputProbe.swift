import Foundation
import QalmCore
import SystemConfiguration

/// Throughput and totals of the primary interface from the 64-bit `if_data64` counters of
/// `sysctl(NET_RT_IFLIST2)` (spec 4.5 "Network", class P). The previous counters are kept for
/// deltas; a counter reset or a change of primary interface re-baselines instead of reporting a
/// huge or negative rate.
final class NetworkThroughputProbe: SensorProbe, @unchecked Sendable {
    static let id = "network.throughput"
    static let isUndocumented = false
    static let title = "Network throughput"
    static let metricIDs: [MetricID] = ["network.down", "network.up", "network.totalDown", "network.totalUp"]

    private var store: SCDynamicStore?
    private var previous: (interface: String, counters: NetworkSystem.Counters, at: TimeInterval)?

    func discover() -> [MetricDescriptor] {
        store = NetworkSystem.makeStore()
        guard let primary = NetworkSystem.primaryInterface(store), NetworkSystem.counters(interface: primary) != nil else { return [] }
        let src = MetricSource.publicAPI("sysctl NET_RT_IFLIST2 if_data64")
        return [
            .leaf("network.down", "Download", short: "DOWN", unit: .bitsPerSecond, source: src, maxDemand: .fast, history: true),
            .leaf("network.up", "Upload", short: "UP", unit: .bitsPerSecond, source: src, maxDemand: .fast, history: true),
            .leaf("network.totalDown", "Downloaded", short: "DTOT", unit: .bytes, source: src, maxDemand: .live,
                  note: "Counter of the primary interface since it came up; restarts when the interface changes"),
            .leaf("network.totalUp", "Uploaded", short: "UTOT", unit: .bytes, source: src, maxDemand: .live),
        ]
    }

    func sample() -> [MetricReading] {
        if store == nil { store = NetworkSystem.makeStore() }
        guard let interface = NetworkSystem.primaryInterface(store),
              let counters = NetworkSystem.counters(interface: interface) else {
            previous = nil
            return []
        }
        let clock = ProcessInfo.processInfo.systemUptime
        let now = Date()
        var out: [MetricReading] = [
            .number("network.totalDown", Double(counters.received), at: now),
            .number("network.totalUp", Double(counters.sent), at: now),
        ]
        if let rate = NetworkSystem.bitRates(previous: previous, interface: interface, current: counters, at: clock) {
            out.append(.number("network.down", rate.down, at: now))
            out.append(.number("network.up", rate.up, at: now))
        }
        previous = (interface, counters, clock)
        return out
    }
}
