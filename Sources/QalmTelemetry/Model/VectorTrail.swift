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

    /// A `(columns × horizontalScale) × rows` bitmap in `rgb` (the accent colour), oldest column
    /// on the left, row 0 at the top, each byte passed through the intensity ramp as alpha. Empty
    /// buckets are transparent. Each bucket is repeated `horizontalScale` pixels wide so the
    /// compositor's smoothing only softens bucket edges instead of blurring whole cells.
    public func image(rgb: (Double, Double, Double) = (0, 0.48, 1), increasedContrast: Bool = false,
                      horizontalScale: Int = 4) -> CGImage? {
        guard rows > 0 else { return nil }
        let scale = max(horizontalScale, 1)
        let width = Self.columns * scale
        let table = IntensityRamp.alphaTable(increasedContrast: increasedContrast)
        var pixels = [UInt8](repeating: 0, count: width * rows)
        for column in 0..<Self.columns {
            let slot = (newestSlot + 1 + column) % Self.columns
            for row in 0..<rows {
                let byte = cells[slot * rows + row]
                let alpha = byte == Self.empty ? 0 : table[min(Int(byte), 254) * 255 / 254]
                let base = row * width + column * scale
                for k in 0..<scale { pixels[base + k] = alpha }
            }
        }
        return Self.tinted(alpha: pixels, width: width, height: rows, rgb: rgb)
    }

    /// A premultiplied sRGB bitmap of one colour (`rgb`, 0…1 each) with the given alpha bytes.
    nonisolated static func tinted(alpha: [UInt8], width: Int, height: Int, rgb: (Double, Double, Double)) -> CGImage? {
        guard width > 0, height > 0, alpha.count == width * height else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let r = min(max(rgb.0, 0), 1), g = min(max(rgb.1, 0), 1), b = min(max(rgb.2, 0), 1)
        for i in 0..<alpha.count {
            let a = Double(alpha[i])
            rgba[i * 4] = UInt8((r * a).rounded())
            rgba[i * 4 + 1] = UInt8((g * a).rounded())
            rgba[i * 4 + 2] = UInt8((b * a).rounded())
            rgba[i * 4 + 3] = alpha[i]
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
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
