import Foundation
import QalmCore

/// The System probe group. Every factory here is listed in `ProbeRegistry.all`.
enum SystemProbes {
    static let factories: [ProbeFactory] = [
        ProbeFactory(SystemIdentityProbe.self) { _ in SystemIdentityProbe() },
        ProbeFactory(SystemSerialProbe.self) { _ in SystemSerialProbe() },
        ProbeFactory(SystemUptimeProbe.self) { _ in SystemUptimeProbe() },
        ProbeFactory(SystemSleepSessionProbe.self) { _ in SystemSleepSessionProbe() },
        ProbeFactory(SystemWakeInfoProbe.self) { _ in SystemWakeInfoProbe() },
        ProbeFactory(SystemPowerLogProbe.self) { _ in SystemPowerLogProbe() },
        ProbeFactory(SystemAppsProbe.self) { _ in SystemAppsProbe() },
        ProbeFactory(SystemClockProbe.self) { _ in SystemClockProbe() },
        ProbeFactory(SystemAppFootprintProbe.self) { _ in SystemAppFootprintProbe() },
        ProbeFactory(SystemIdleProbe.self) { _ in SystemIdleProbe() },
        ProbeFactory(SystemNextEventProbe.self) { _ in SystemNextEventProbe() },
    ]
}

/// Notification observers with the center that owns each, so `stopEvents()` removes every one.
final class ObserverBag: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    func add(_ center: NotificationCenter, _ name: Notification.Name,
             handler: @escaping @Sendable (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: nil, using: handler)
        lock.lock(); items.append((center, token)); lock.unlock()
    }

    func removeAll() {
        lock.lock()
        let taken = items
        items = []
        lock.unlock()
        for item in taken { item.center.removeObserver(item.token) }
    }
}
