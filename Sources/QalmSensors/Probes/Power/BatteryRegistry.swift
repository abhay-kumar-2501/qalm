import Foundation
import IOKit
import QalmCore

/// Key-by-key reads of the `AppleSmartBattery` registry entry (SENSORS.md section 4). The entry
/// is large and holds the pack serial: only the keys listed by a probe are ever read, and
/// `Serial` is never one of them (`read` refuses it).
final class BatteryRegistryEntry {
    private var entry: io_registry_entry_t = 0

    deinit {
        if entry != 0 { IOObjectRelease(entry) }
    }

    private func service() -> io_registry_entry_t {
        if entry == 0 { entry = IORegistry.first(className: "AppleSmartBattery") }
        return entry
    }

    var exists: Bool { service() != 0 }

    /// The listed top-level keys that exist, as a dictionary for the pure converters.
    func read(_ keys: [String]) -> [String: Any] {
        let e = service()
        guard e != 0 else { return [:] }
        var out: [String: Any] = [:]
        for key in keys where !BatteryValues.forbiddenKeys.contains(key) {
            if let v = IORegistry.property(e, key) { out[key] = v }
        }
        return out
    }
}

/// Pure helpers shared by the battery probes.
enum BatteryValues {
    /// Keys that identify the pack or adapter. Never read, never shown.
    static let forbiddenKeys: Set<String> = ["Serial", "SerialString", "SerialNumber", "Hardware Serial Number"]

    /// A signed integer from a registry number. Negative values sometimes arrive as large
    /// unsigned 64- or 32-bit numbers; both wrap back to their signed value.
    static func int(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber else { return nil }
        let v = n.int64Value
        if v > Int64(Int32.max), v <= Int64(UInt32.max) { return Int(Int32(truncatingIfNeeded: v)) }
        return Int(v)
    }

    static func ints(_ value: Any?) -> [Int]? {
        guard let list = value as? [Any] else { return nil }
        let out = list.compactMap { int($0) }
        return out.count == list.count && !out.isEmpty ? out : nil
    }

    static func dict(_ value: Any?) -> [String: Any]? {
        guard let d = value as? [String: Any] else { return nil }
        return d.filter { !forbiddenKeys.contains($0.key) }
    }
}

/// Keeps a burst of power-source events down to one read, and drops reads queued before `stopEvents`.
final class EventGate: @unchecked Sendable {
    private let lock = NSLock()
    private var epoch = 0
    private var queued = false

    /// The epoch to pass to `begin`, or nil when a read is already queued (it will see the newest state).
    func enqueue() -> Int? {
        lock.withLock {
            guard !queued else { return nil }
            queued = true
            return epoch
        }
    }

    /// Call first thing on the queue. False when `stop()` ran since `enqueue`.
    func begin(_ epoch: Int) -> Bool {
        lock.withLock {
            queued = false   // a change during the read queues the next one
            return epoch == self.epoch
        }
    }

    func stop() {
        lock.withLock { epoch += 1 }
    }
}
