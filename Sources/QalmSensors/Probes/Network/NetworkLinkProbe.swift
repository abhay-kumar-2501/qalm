import Foundation
import Network
import QalmCore
import SystemConfiguration

/// Primary interface, path status, expensive and constrained flags, and VPN (spec 4.5 "Network",
/// class P). Event-driven: `NWPathMonitor` on a private queue and an `SCDynamicStore` watch on the
/// global IPv4 and IPv6 state. `sample()` only reads what those delivered plus the current store.
final class NetworkLinkProbe: SensorProbe, @unchecked Sendable {
    static let id = "network.link"
    static let isUndocumented = false
    static let title = "Network path and VPN"
    static let metricIDs: [MetricID] = [
        "network.primaryInterface", "network.path", "network.isExpensive", "network.isConstrained", "network.vpn",
    ]
    var hasEvents: Bool { true }
    var budget: TimeInterval { 0.05 }

    /// What `NWPath` told us last.
    struct PathState: Equatable, Sendable {
        var status: String
        var isExpensive: Bool
        var isConstrained: Bool
    }

    private let lock = NSLock()
    private var latest: PathState?
    private var monitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "qalm.network.path", qos: .utility)
    private let watcher = NetworkStoreWatcher(keys: ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"])
    private var store: SCDynamicStore?
    private var emit: (@Sendable ([MetricReading]) -> Void)?

    deinit { monitor?.cancel() }

    func discover() -> [MetricDescriptor] {
        let sc = MetricSource.publicAPI("SCDynamicStore State:/Network/Global/IPv4")
        let nw = MetricSource.publicAPI("NWPathMonitor")
        return [
            .leaf("network.primaryInterface", "Primary interface", short: "IF", unit: .none, source: sc, maxDemand: .event),
            .leaf("network.path", "Network path", short: "PATH", unit: .none, source: nw, maxDemand: .event),
            .leaf("network.isExpensive", "Expensive network", short: "EXP", unit: .none, source: nw, maxDemand: .event,
                  note: "True on a personal hotspot or cellular path"),
            .leaf("network.isConstrained", "Low Data Mode", short: "LDM", unit: .none, source: nw, maxDemand: .event),
            .leaf("network.vpn", "VPN", short: "VPN", unit: .none,
                  source: .publicAPI("SCDynamicStore primary interface and scoped default routes"), maxDemand: .event,
                  note: "On only when the primary interface or a scoped default route is a tunnel; idle utun interfaces do not count"),
        ]
    }

    func sample() -> [MetricReading] {
        startMonitorIfNeeded()
        if store == nil { store = NetworkSystem.makeStore() }
        let now = Date()
        var out: [MetricReading] = []
        let primary = NetworkSystem.primaryInterface(store)
        out.append(.text("network.primaryInterface", primary ?? "None", at: now))
        lock.lock(); let path = latest; lock.unlock()
        if let path {
            out.append(.text("network.path", path.status, at: now))
            out.append(.flag("network.isExpensive", path.isExpensive, at: now))
            out.append(.flag("network.isConstrained", path.isConstrained, at: now))
        }
        out.append(.flag("network.vpn", NetworkSystem.isVPN(primaryInterface: primary,
                                                          scopedDefaultInterfaces: NetworkSystem.scopedDefaultInterfaces()),
                         at: now))
        return out
    }

    static func pathState(status: NWPath.Status, isExpensive: Bool, isConstrained: Bool) -> PathState {
        let text: String
        switch status {
        case .satisfied: text = "Satisfied"
        case .unsatisfied: text = "Unsatisfied"
        case .requiresConnection: text = "Requires connection"
        @unknown default: text = "Unknown"
        }
        return PathState(status: text, isExpensive: isExpensive, isConstrained: isConstrained)
    }

    // MARK: Monitor

    /// Starts the path monitor and waits briefly for its first update, so the first sample is complete.
    private func startMonitorIfNeeded() {
        lock.lock()
        let running = monitor != nil
        lock.unlock()
        if running { return }
        let m = NWPathMonitor()
        let first = DispatchSemaphore(value: 0)
        m.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let state = Self.pathState(status: path.status, isExpensive: path.isExpensive, isConstrained: path.isConstrained)
            self.lock.lock()
            let changed = self.latest != state
            self.latest = state
            let emit = self.emit
            self.lock.unlock()
            first.signal()
            if changed, let emit { emit(self.sample()) }
        }
        lock.lock(); monitor = m; lock.unlock()
        m.start(queue: monitorQueue)
        _ = first.wait(timeout: .now() + 0.02)
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        lock.lock(); self.emit = emit; lock.unlock()
        startMonitorIfNeeded()
        watcher.start { [weak self] in
            guard let self else { return }
            emit(self.sample())
        }
    }

    func stopEvents() {
        watcher.stop()
        lock.lock()
        emit = nil
        let m = monitor
        monitor = nil
        latest = nil
        lock.unlock()
        m?.cancel()
    }
}
