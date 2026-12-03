import Foundation
import QalmCore

/// One writer per key, readers share (Phase 4 §4.2): a value type the engine owns on the main
/// actor. Acquisition is all or nothing, so no task holds part of a set while it waits; waiters
/// are FIFO, a waiting writer blocks later readers, readers queued together are granted together.
struct ResourceLocks {
    enum Result: Equatable { case granted, busy(ResourceKey) }

    private(set) var held: [TaskID: [ResourceKey: LeaseMode]] = [:]
    private(set) var queue: [(task: TaskID, wants: [ResourceKey: LeaseMode])] = []
    /// Grants so far: a task that gave its leases back can tell whether anyone took one meanwhile.
    private(set) var grants = 0

    func holders(of key: ResourceKey) -> [TaskID] { held.filter { $0.value.keys.contains { $0.overlaps(key) } }.map(\.key) }

    /// Busy when another task holds a conflicting key or any waiter wants one (no queue jumping).
    mutating func tryAcquire(_ wants: [ResourceKey: LeaseMode], for task: TaskID) -> Result {
        if let key = blocked(wants, task, before: queue.count) { return .busy(key) }
        grant(wants, to: task)
        return .granted
    }

    mutating func enqueue(_ wants: [ResourceKey: LeaseMode], for task: TaskID) {
        cancel(task)
        queue.append((task, wants))
    }

    mutating func cancel(_ task: TaskID) { queue.removeAll { $0.task == task } }

    /// Releases `keys` (all when nil); returns the waiters granted as a result, in FIFO order.
    mutating func release(_ task: TaskID, keys: Set<ResourceKey>? = nil) -> [TaskID] {
        held[task] = keys.flatMap { keys in held[task]?.filter { !keys.contains($0.key) } }.flatMap { $0.isEmpty ? nil : $0 }
        var granted: [TaskID] = []
        var i = 0
        while i < queue.count {
            guard blocked(queue[i].wants, queue[i].task, before: i) == nil else { i += 1; continue }
            grant(queue[i].wants, to: queue[i].task)
            granted.append(queue.remove(at: i).task)
        }
        return granted
    }

    mutating func releaseAll() { held = [:]; queue = [] }

    private mutating func grant(_ wants: [ResourceKey: LeaseMode], to task: TaskID) {
        grants += 1
        held[task, default: [:]].merge(wants) { $0 == .exclusive || $1 == .exclusive ? .exclusive : .shared }
    }

    /// The first key, in key order, that another holder or one of the first `before` waiters blocks.
    private func blocked(_ wants: [ResourceKey: LeaseMode], _ task: TaskID, before: Int) -> ResourceKey? {
        func conflicts(_ other: [ResourceKey: LeaseMode], _ key: ResourceKey, _ mode: LeaseMode) -> Bool {
            other.contains { $0.key.overlaps(key) && ($0.value == .exclusive || mode == .exclusive) }
        }
        return wants.sorted { $0.key < $1.key }.first { key, mode in
            held.contains { $0.key != task && conflicts($0.value, key, mode) }
                || queue.prefix(before).contains { $0.task != task && conflicts($0.wants, key, mode) }
        }?.key
    }
}
