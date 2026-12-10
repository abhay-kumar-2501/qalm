import Foundation
import QalmCore

/// A fixed-capacity ring of `(Float32 value, UInt32 milliseconds since the store's start)`, 8 bytes
/// a slot (spec 4.3). The store moves its start forward long before the offsets could overflow.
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

    /// Moves the origin `milliseconds` later: offsets shrink by that much, and samples from
    /// before the new origin are dropped (oldest first, so the rest keeps its order).
    mutating func rebase(by milliseconds: UInt32) {
        let kept = samples(since: milliseconds)
        head = 0
        count = 0
        for sample in kept { append(Double(sample.value), milliseconds: sample.milliseconds - milliseconds) }
    }

    /// Bytes held by the two buffers.
    var bytes: Int { capacity * (MemoryLayout<Float32>.size + MemoryLayout<UInt32>.size) }
}

/// Ring buffers per metric with `keepsHistory` (spec 4.3). Memory only; nothing is written to disk.
///
/// 720 slots per metric (10 minutes at ambient-to-live rates), 2,400 for fast-tier metrics
/// (10 minutes at 4 Hz). Vector metrics keep one ring per element, addressed as `"<id>[<n>]"`.
/// Samples older than 10 minutes are skipped when read.
///
/// Offsets are UInt32 milliseconds, which run out after 49.7 days. Once a sample is 2^31 ms
/// (24.8 days) past the start, the start moves up to 10 minutes before it and every ring is
/// re-based, so the store works for any uptime. A wall clock that steps back by more than a
/// minute empties the store: older samples would otherwise read as the future.
@MainActor final class HistoryStore {
    static let slots = MetricHistory.slots
    static let fastSlots = MetricHistory.fastSlots
    static let window: TimeInterval = MetricHistory.window
    /// Offsets at or past this re-base the store (half the UInt32 range: plenty of headroom).
    static let rebaseMilliseconds: Int64 = 1 << 31
    /// Readings arrive slightly out of order (slow-lane reads keep their start time); a clock
    /// going back further than this is a step, not a late reading.
    static let backwardsStep: TimeInterval = 60

    private(set) var start: Date
    private let now: @Sendable () -> Date
    private var rings: [MetricID: HistoryRing] = [:]
    /// The newest offset recorded since the last start change.
    private var newest: Int64 = 0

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
        let ms = recordingOffset(reading.date)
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

    func removeAll() {
        rings.removeAll()
        newest = 0
    }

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

    /// The offset of a reading being recorded: re-bases first when it would pass
    /// `rebaseMilliseconds`, and starts over when the clock stepped back.
    private func recordingOffset(_ date: Date) -> UInt32 {
        var ms = signedMilliseconds(date)
        if ms < newest - Int64(Self.backwardsStep * 1000) {
            rings.removeAll()
            start = date
            newest = 0
            ms = 0
        } else if ms >= Self.rebaseMilliseconds {
            rebase(before: date)
            ms = signedMilliseconds(date)
        }
        let offset = max(0, ms)
        newest = max(newest, offset)
        return UInt32(clamping: offset)
    }

    /// Moves the start to one window before `date` and shifts every ring to it.
    private func rebase(before date: Date) {
        let newStart = date.addingTimeInterval(-Self.window)
        let shift = signedMilliseconds(newStart)
        if shift > 0, shift <= Int64(UInt32.max) {
            let by = UInt32(shift)
            for key in rings.keys { rings[key]?.rebase(by: by) }
        } else {
            rings.removeAll()   // every sample is far older than the window
        }
        start = newStart
        newest = max(0, newest - shift)
    }

    /// Milliseconds from the start to `date`, rounded; bounded so the conversion never traps.
    private func signedMilliseconds(_ date: Date) -> Int64 {
        let ms = (date.timeIntervalSince(start) * 1000).rounded()
        guard ms.isFinite else { return 0 }
        return Int64(min(max(ms, -1e15), 1e15))
    }

    /// The offset of `date` for reading: clamped into the UInt32 range.
    private func milliseconds(_ date: Date) -> UInt32 {
        UInt32(clamping: max(0, signedMilliseconds(date)))
    }
}
