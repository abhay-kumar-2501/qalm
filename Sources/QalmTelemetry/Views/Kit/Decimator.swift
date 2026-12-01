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

    // Whole-span variant (used by the inspector chart): columns over the samples' own span;
    // non-finite values are dropped.
    /// Splits the samples' time span into `columns` equal buckets and keeps, per bucket, the
    /// minimum and the maximum in time order (one sample when they are the same). Returns the
    /// input unchanged when it already has at most `2 × columns` samples. Assumes samples sorted
    /// by date, as every buffer in the app is. Non-finite values are dropped when decimating.
    static func minMax(_ samples: [MetricSample], columns: Int) -> [MetricSample] {
        guard columns > 0, samples.count > 2 * columns,
              let first = samples.first?.date, let last = samples.last?.date, last > first else {
            return samples
        }
        let span = last.timeIntervalSince(first)
        var result: [MetricSample] = []
        result.reserveCapacity(2 * columns)
        var start = 0
        while start < samples.count {
            let bucket = column(of: samples[start], first: first, span: span, columns: columns)
            var end = start
            var lo: Int?
            var hi: Int?
            while end < samples.count, column(of: samples[end], first: first, span: span, columns: columns) == bucket {
                let v = samples[end].value
                if v.isFinite {
                    if lo.map({ v < samples[$0].value }) ?? true { lo = end }
                    if hi.map({ v > samples[$0].value }) ?? true { hi = end }
                }
                end += 1
            }
            if let lo, let hi {
                for index in Set([lo, hi]).sorted() { result.append(samples[index]) }
            }
            start = end
        }
        return result
    }

    private static func column(of sample: MetricSample, first: Date, span: TimeInterval, columns: Int) -> Int {
        min(max(Int(sample.date.timeIntervalSince(first) / span * Double(columns)), 0), columns - 1)
    }
}
