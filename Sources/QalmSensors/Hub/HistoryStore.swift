import Foundation
import QalmCore

/// A fixed-capacity ring of `(Float32 value, UInt32 milliseconds since the hub started)`, 8 bytes
/// a slot (spec 4.3).
struct HistoryRing: Sendable {
    let capacity: Int
    private var values: ContiguousArray<Float32>
    private var offsets: ContiguousArray<UInt32>
    private var head = 0          // next write position
    private(set) var count = 0

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        values = ContiguousArray(repeating: 0, count: self.capacity)
        offsets = ContiguousArray(repeating: 0, count: self.capacity)
    }

    mutating func append(_ value: Double, milliseconds: UInt32) {
        values[head] = Float32(value)
        offsets[head] = milliseconds
        head = (head + 1) % capacity
        count = min(count + 1, capacity)
    }

    /// Oldest first, skipping samples older than `minimumMilliseconds`.
    func samples(since minimumMilliseconds: UInt32) -> [(value: Float32, milliseconds: UInt32)] {
        var out: [(Float32, UInt32)] = []
        out.reserveCapacity(count)
        let start = (head - count + capacity) % capacity
        for i in 0..<count {
            let index = (start + i) % capacity
            if offsets[index] >= minimumMilliseconds { out.append((values[index], offsets[index])) }
        }
        return out
    }

    /// Bytes held by the two buffers.
    var bytes: Int { capacity * (MemoryLayout<Float32>.size + MemoryLayout<UInt32>.size) }
}

/// Ring buffers per metric with `keepsHistory` (spec 4.3). Memory only; nothing is written to disk.
///
/// 720 slots per metric (10 minutes at ambient-to-live rates), 2,400 for fast-tier metrics
/// (10 minutes at 4 Hz). Vector metrics keep one ring per element, addressed as `"<id>[<n>]"`.
/// Samples older than 10 minutes are skipped when read.
@MainActor final class HistoryStore {
    static let slots = MetricHistory.slots
    static let fastSlots = MetricHistory.fastSlots
    static let window: TimeInterval = MetricHistory.window

    let start: Date
    private let now: @Sendable () -> Date
    private var rings: [MetricID: HistoryRing] = [:]

    init(start: Date = Date(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.start = start
        self.now = now
    }

    /// The ID of one element of a vector metric's history, `cpu.load.perCore[3]`.
    nonisolated static func elementID(_ id: MetricID, _ index: Int) -> MetricID {
        MetricHistory.elementID(id, index)
    }

    func record(_ reading: MetricReading, descriptor: MetricDescriptor) {
        guard descriptor.keepsHistory, reading.quality != .stale else { return }
        let capacity = MetricHistory.capacity(for: descriptor)
        let ms = milliseconds(reading.date)
        switch reading.value {
        case .number(let v):
            append(v, to: descriptor.id, capacity: capacity, ms: ms)
        case .vector(let values):
            for (index, v) in values.enumerated() {
                append(v, to: Self.elementID(descriptor.id, index), capacity: capacity, ms: ms)
            }
        case .text, .flag:
            break
        }
    }

    /// Oldest first, the last 10 minutes only.
    func history(_ id: MetricID) -> [MetricSample] {
        guard let ring = rings[id] else { return [] }
        let cutoff = milliseconds(now().addingTimeInterval(-Self.window))
        return ring.samples(since: cutoff).map {
            MetricSample(date: start.addingTimeInterval(TimeInterval($0.milliseconds) / 1000), value: Double($0.value))
        }
    }

    func removeAll() { rings.removeAll() }

    /// Drops the rings of metrics not in `ids` (vector elements follow their metric).
    func retain(_ ids: Set<MetricID>) {
        rings = rings.filter { key, _ in
            let raw = key.rawValue
            if let bracket = raw.firstIndex(of: "["), raw.hasSuffix("]") {
                return ids.contains(MetricID(String(raw[..<bracket])))
            }
            return ids.contains(key)
        }
    }

    var bytes: Int { rings.values.reduce(0) { $0 + $1.bytes } }
    var bufferCount: Int { rings.count }

    private func append(_ value: Double, to id: MetricID, capacity: Int, ms: UInt32) {
        guard value.isFinite else { return }
        if rings[id] == nil { rings[id] = HistoryRing(capacity: capacity) }
        rings[id]?.append(value, milliseconds: ms)
    }

    private func milliseconds(_ date: Date) -> UInt32 {
        let ms = date.timeIntervalSince(start) * 1000
        return UInt32(clamping: Int64(max(0, ms.rounded())))
    }
}
