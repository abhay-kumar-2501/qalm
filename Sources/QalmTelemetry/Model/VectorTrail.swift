import CoreGraphics
import Foundation
import Observation
import QalmCore

/// Client-side history for a vector metric (`cpu.load.perCore`, `thermal.soc.sensors`), which
/// the hub keeps none of (spec 0.3, 5.2): 300 buckets of 2 s (ten minutes), each the mean of the
/// readings that fell in it, per element.
///
/// Storage is one byte per element per bucket (the value's 0…1 position in `range`, × 254;
/// 255 marks an empty bucket) in a ring, so a tick writes one column of `rows` bytes and bumps
/// `revision`. `image(...)` turns the ring into an alpha-only bitmap in time order through the
/// intensity ramp's lookup table; the view tints it with the accent colour.
@MainActor @Observable public final class VectorTrail {
    public nonisolated static let columns = 300
    public nonisolated static let bucketSeconds: TimeInterval = 2
    nonisolated static let empty: UInt8 = 255

    public let range: ClosedRange<Double>
    public private(set) var rows: Int = 0
    /// Bumped whenever a column changes.
    public private(set) var revision = 0
    /// The latest reading's values, in logical order.
    public private(set) var latest: [Double] = []

    @ObservationIgnored private var cells: [UInt8] = []
    /// Bucket number (time / 2 s) of the newest column, and its ring slot.
    @ObservationIgnored private var newestBucket: Int?
    @ObservationIgnored private var newestSlot = 0
    /// Running sums of the newest bucket, per element.
    @ObservationIgnored private var sums: [Double] = []
    @ObservationIgnored private var counts: [Int] = []
    /// Running minimum and maximum per element over the trail (for accessibility and captions).
    @ObservationIgnored private var lows: [Double] = []
    @ObservationIgnored private var highs: [Double] = []

    public init(range: ClosedRange<Double>) {
        self.range = range
    }

    /// Adds one reading. A change in the vector's length resets the trail.
    public func append(_ values: [Double], at date: Date) {
        guard !values.isEmpty else { return }
        if values.count != rows { reset(rows: values.count) }
        latest = values
        let bucket = Int((date.timeIntervalSince1970 / Self.bucketSeconds).rounded(.down))
        if let newest = newestBucket {
            if bucket < newest { return }   // late reading for a closed bucket: dropped
            if bucket > newest {
                let advance = min(bucket - newest, Self.columns)
                for _ in 0..<advance {
                    newestSlot = (newestSlot + 1) % Self.columns
                    clear(slot: newestSlot)
                }
                newestBucket = bucket
                sums = Array(repeating: 0, count: rows)
                counts = Array(repeating: 0, count: rows)
            }
        } else {
            newestBucket = bucket
        }
        for (i, v) in values.enumerated() where v.isFinite {
            sums[i] += v
            counts[i] += 1
            let mean = sums[i] / Double(counts[i])
            cells[newestSlot * rows + i] = Self.byte(mean, range: range)
            lows[i] = min(lows[i], v)
            highs[i] = max(highs[i], v)
        }
        revision += 1
    }

    /// Number of buckets that hold at least one reading.
    public var filledColumns: Int {
        guard rows > 0 else { return 0 }
        var n = 0
        for slot in 0..<Self.columns where (0..<rows).contains(where: { cells[slot * rows + $0] != Self.empty }) { n += 1 }
        return n
    }

    /// The stored mean of element `row` at column `column` (0 = oldest, 299 = newest), in the
    /// trail's units (quantised to 1/254 of the range); nil for an empty bucket.
    public func value(row: Int, column: Int) -> Double? {
        guard rows > 0, (0..<rows).contains(row), (0..<Self.columns).contains(column) else { return nil }
        let slot = (newestSlot + 1 + column) % Self.columns
        let byte = cells[slot * rows + row]
        guard byte != Self.empty else { return nil }
        return range.lowerBound + Double(byte) / 254 * (range.upperBound - range.lowerBound)
    }

    /// The bucket start date of a column, given the newest bucket.
    public func date(ofColumn column: Int) -> Date? {
        guard let newestBucket else { return nil }
        let bucket = newestBucket - (Self.columns - 1 - column)
        return Date(timeIntervalSince1970: Double(bucket) * Self.bucketSeconds)
    }

    /// Lowest and highest reading of each element since the trail started.
    public var extremes: [(low: Double, high: Double)] {
        zip(lows, highs).map { ($0, $1) }
    }

    /// An alpha-only `columns × rows` bitmap, oldest column on the left, row 0 at the top, with
    /// each byte passed through the intensity ramp. Empty buckets are transparent.
    public func image(increasedContrast: Bool = false) -> CGImage? {
        guard rows > 0 else { return nil }
        let table = IntensityRamp.alphaTable(increasedContrast: increasedContrast)
        var pixels = [UInt8](repeating: 0, count: Self.columns * rows)
        for column in 0..<Self.columns {
            let slot = (newestSlot + 1 + column) % Self.columns
            for row in 0..<rows {
                let byte = cells[slot * rows + row]
                pixels[row * Self.columns + column] = byte == Self.empty ? 0 : table[min(Int(byte), 254) * 255 / 254]
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: Self.columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: Self.columns,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: Internals

    nonisolated static func byte(_ value: Double, range: ClosedRange<Double>) -> UInt8 {
        let span = range.upperBound - range.lowerBound
        guard span > 0, value.isFinite else { return 0 }
        let f = min(max((value - range.lowerBound) / span, 0), 1)
        return UInt8((f * 254).rounded())
    }

    private func reset(rows: Int) {
        self.rows = rows
        cells = Array(repeating: Self.empty, count: Self.columns * rows)
        sums = Array(repeating: 0, count: rows)
        counts = Array(repeating: 0, count: rows)
        lows = Array(repeating: .infinity, count: rows)
        highs = Array(repeating: -.infinity, count: rows)
        newestBucket = nil
        newestSlot = 0
    }

    private func clear(slot: Int) {
        for row in 0..<rows { cells[slot * rows + row] = Self.empty }
    }
}
