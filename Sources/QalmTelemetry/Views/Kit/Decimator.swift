import Foundation
import QalmCore

/// Min-max decimation (spec 4.4, 12): bounds a line to at most two points per pixel column, so a
/// long buffer costs the same to draw as a short one and no peak is lost.
enum Decimator {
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
