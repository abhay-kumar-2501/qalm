import Foundation
import QalmCore

/// Bounds the points a line draws (spec 4.4, 12): at most two per pixel column.
public enum Decimator {
    /// Min-max decimation over `columns` equal time columns between `from` and `to`. Each column
    /// that holds samples keeps its minimum and its maximum, in time order (one sample when they
    /// are the same). Samples outside the span are dropped. Input with no more than
    /// `2 × columns` samples inside the span is returned unchanged (only clipped to the span).
    /// Non-finite values are kept as they are: they mark gaps.
    public static func minMax(_ samples: [MetricSample], columns: Int, from: Date, to: Date) -> [MetricSample] {
        let span = to.timeIntervalSince(from)
        let inside = samples.filter { $0.date >= from && $0.date <= to }
        guard columns > 0, span > 0, inside.count > 2 * columns else { return inside }
        var result: [MetricSample] = []
        result.reserveCapacity(2 * columns)
        var column = -1
        var lo: MetricSample?
        var hi: MetricSample?
        func flush() {
            guard let lo, let hi else { return }
            if lo == hi { result.append(lo) }
            else if lo.date <= hi.date { result.append(lo); result.append(hi) }
            else { result.append(hi); result.append(lo) }
        }
        for sample in inside {
            let c = min(Int(sample.date.timeIntervalSince(from) / span * Double(columns)), columns - 1)
            if c != column {
                flush()
                column = c
                lo = sample
                hi = sample
                continue
            }
            guard sample.value.isFinite else { continue }
            if let l = lo, !l.value.isFinite || sample.value < l.value { lo = sample }
            if let h = hi, !h.value.isFinite || sample.value > h.value { hi = sample }
        }
        flush()
        return result
    }

    /// Convenience over a window ending at `now`.
    public static func minMax(_ samples: [MetricSample], columns: Int, window: TimeInterval, now: Date) -> [MetricSample] {
        minMax(samples, columns: columns, from: now.addingTimeInterval(-window), to: now)
    }
}
