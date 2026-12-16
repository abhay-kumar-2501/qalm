import Foundation
import Observation
import QalmCore

/// The P, U and X source classes (spec 4.5, 7.3), now in Core next to the snapshot encoder.
public typealias SourceClass = MetricSourceClass

/// Plain text and numbers derived from a descriptor and a reading. Pure, so it is tested without UI.
public enum MetricPresentation {
    /// The tag words of spec 7.3 for a source: `Public`, `Undocumented`, `Private framework`, `CLI`, `Derived`.
    public static func sourceChip(_ source: MetricSource) -> String {
        switch source {
        case .publicAPI: "Public"
        case .undocumentedKey: "Undocumented"
        case .privateFramework: "Private framework"
        case .commandLine: "CLI"
        case .derived: "Derived"
        }
    }

    /// Quantities that carry a sign (charging is positive, discharging negative).
    static let signedIDs: Set<MetricID> = ["battery.power", "battery.amperage", "power.systemIn"]

    public static func isSigned(_ descriptor: MetricDescriptor) -> Bool {
        if signedIDs.contains(descriptor.id) { return true }
        if let range = descriptor.range { return range.lowerBound < 0 }
        return false
    }

    /// `+21.6 W`, `98 %`, `ON`, a list of values for a vector: the exact text that ⌘C copies
    /// (value, thin space, unit; spec 7.7 item 4).
    public static func copyText(_ reading: MetricReading, descriptor: MetricDescriptor) -> String {
        switch reading.value {
        case .vector(let values):
            return values.map {
                HUDFormat.value($0, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits,
                                signed: isSigned(descriptor))
            }.joined(separator: ", ")
        case .text(let text):
            return displayText(text, id: descriptor.id)
        default:
            return HUDFormat.reading(reading.value, descriptor: descriptor, signed: isSigned(descriptor))
        }
    }

    /// Words for a stored text value. The stored value stays as the probe wrote it (automation
    /// conditions compare against it); only what Mac Stats shows changes.
    public static func displayText(_ text: String, id: MetricID) -> String {
        if id == "power.source", text == "AC" { return "Power adapter" }
        return text
    }

    /// The same value at full precision for the inspector: two more fraction digits, at most six.
    public static func preciseText(_ reading: MetricReading, descriptor: MetricDescriptor) -> String {
        let digits = min(descriptor.fractionDigits + 2, 6)
        switch reading.value {
        case .number(let v):
            return HUDFormat.value(v, unit: descriptor.unit, fractionDigits: digits, signed: isSigned(descriptor))
        case .vector(let values):
            return values.map { HUDFormat.value($0, unit: descriptor.unit, fractionDigits: digits) }.joined(separator: ", ")
        default:
            return copyText(reading, descriptor: descriptor)
        }
    }

    /// State of a reading: numbers against thresholds, a vector by its worst element, the rest normal.
    public static func state(_ reading: MetricReading?, descriptor: MetricDescriptor) -> MetricState {
        reading.map { descriptor.state(of: $0.value) } ?? .normal
    }

    /// 0...1 position of a number inside the descriptor's gauge range; nil without a range.
    public static func fraction(_ value: Double, range: ClosedRange<Double>?) -> Double? {
        guard let range, range.upperBound > range.lowerBound, value.isFinite else { return nil }
        return min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }

    /// Whether a reading means "on" (flags, non-zero numbers, text other than the quiet words).
    public static func isTruthy(_ value: MetricValue) -> Bool {
        switch value {
        case .flag(let on): return on
        case .number(let n): return n != 0
        case .vector(let v): return !v.isEmpty
        case .text(let s):
            let quiet: Set<String> = ["", "off", "false", "none", "no", "0", "inactive", "nominal", "normal", "disconnected"]
            return !quiet.contains(s.trimmingCharacters(in: .whitespaces).lowercased())
        }
    }

    /// "1.0 Hz", "4.0 Hz", "0.2 Hz", "Event": the rate a metric actually runs at, given the demand
    /// the dashboard asked for, the probe's own cap and the power situation (spec 4.2, 12).
    public static func rateLabel(demand: SampleDemand?, cap: SampleDemand, onBattery: Bool, lowPower: Bool) -> String {
        guard let demand else { return "OFF" }
        let effective = min(demand, cap)
        let hz: Double
        switch effective {
        case .passive, .event: return effective == .passive ? "Passive" : "Event"
        case .slow: hz = 1.0 / 60
        case .ambient: hz = lowPower ? 1.0 / 30 : onBattery ? 1.0 / 10 : 1.0 / 5
        case .live: hz = lowPower ? 0.5 : 1
        case .fast: hz = lowPower ? 0.5 : onBattery ? 2 : 4
        }
        return hz < 0.1 ? String(format: "%.3f Hz", hz) : String(format: "%.1f Hz", hz)
    }

    /// "0.4 s", "12 s", "3 min": how old a reading is.
    public static func ageLabel(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        if seconds < 10 { return String(format: "%.1f s", seconds) }
        if seconds < 120 { return "\(Int(seconds.rounded())) s" }
        return "\(Int((seconds / 60).rounded())) min"
    }
}

/// Statistics of a series (spec 7, block 4): minimum, average, maximum, population standard
/// deviation, least-squares slope per minute and a histogram. Non-finite samples are ignored.
public struct SeriesStats: Sendable, Equatable {
    public let min: Double
    public let average: Double
    public let max: Double
    /// Population standard deviation (σ) of the finite values.
    public let standardDeviation: Double
    /// Least-squares slope of value over time, in units per minute; nil with fewer than two
    /// samples or when every sample has the same date.
    public let slope: Double?
    /// Number of finite samples.
    public let count: Int
    private let values: [Double]

    public init?(_ samples: [MetricSample]) {
        let finite = samples.filter(\.value.isFinite)
        let values = finite.map(\.value)
        guard let lo = values.min(), let hi = values.max() else { return nil }
        self.values = values
        count = values.count
        min = lo
        max = hi
        let mean = values.reduce(0, +) / Double(values.count)
        average = mean
        standardDeviation = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
        slope = Self.leastSquaresSlope(finite)
    }

    /// Slope of the least-squares line through `(minutes since the first sample, value)`.
    static func leastSquaresSlope(_ samples: [MetricSample]) -> Double? {
        guard samples.count > 1, let origin = samples.first?.date else { return nil }
        let xs = samples.map { $0.date.timeIntervalSince(origin) / 60 }
        let ys = samples.map(\.value)
        let n = Double(samples.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for (x, y) in zip(xs, ys) {
            sxy += (x - mx) * (y - my)
            sxx += (x - mx) * (x - mx)
        }
        guard sxx > 0 else { return nil }
        return sxy / sxx
    }

    /// Counts of the values in `bins` equal-width bins across `min...max` (the maximum falls in
    /// the last bin). A flat series puts every value in the middle bin. Empty for `bins < 1`.
    public func histogram(bins: Int) -> [Int] {
        guard bins > 0 else { return [] }
        var counts = Array(repeating: 0, count: bins)
        for value in values {
            if let index = bin(of: value, bins: bins) { counts[index] += 1 }
        }
        return counts
    }

    /// The bin of `histogram(bins:)` that holds `value`, clamped to the ends; nil when the value is
    /// not finite or `bins < 1`.
    public func bin(of value: Double, bins: Int) -> Int? {
        guard bins > 0, value.isFinite else { return nil }
        guard max > min else { return bins / 2 }
        let index = Int(((value - min) / (max - min) * Double(bins)).rounded(.down))
        return Swift.min(Swift.max(index, 0), bins - 1)
    }
}

/// What one card shows for one metric: the latest reading and ten minutes of samples. Each card
/// observes only its own model, so a tick redraws the cards whose value changed (spec 7.6).
@MainActor @Observable public final class MetricModel: Identifiable {
    /// Ten minutes of history (spec 7.3).
    public nonisolated static let window: TimeInterval = 600

    public nonisolated let id: MetricID
    public private(set) var descriptor: MetricDescriptor
    public private(set) var reading: MetricReading?
    public private(set) var samples: [MetricSample] = []

    public init(descriptor: MetricDescriptor) {
        self.id = descriptor.id
        self.descriptor = descriptor
    }

    public var state: MetricState { MetricPresentation.state(reading, descriptor: descriptor) }

    public var stats: SeriesStats? { SeriesStats(samples) }

    /// A sparkline needs at least two numeric samples.
    public var hasTrend: Bool { descriptor.keepsHistory && samples.count > 1 }

    /// The reading as the card prints it.
    public var text: String {
        guard let reading else { return "--" }
        return MetricPresentation.copyText(reading, descriptor: descriptor)
    }

    /// Applies a tick: sets the reading and appends to the samples when the descriptor keeps history.
    public func apply(_ reading: MetricReading, now: Date) {
        guard reading.id == id else { return }
        self.reading = reading
        if descriptor.keepsHistory, let number = reading.value.number {
            // The hub's buffer already holds this sample when it also fed `history(_:)`; skip a repeat.
            if samples.last?.date != reading.date {
                samples.append(MetricSample(date: reading.date, value: number))
            }
            trim(now: now)
        }
    }

    /// Replaces everything with what the hub holds right now.
    public func reset(from hub: any SensorHubProviding, now: Date) {
        if let d = hub.descriptor(id) { descriptor = d }
        reading = hub.latest(id)
        samples = descriptor.keepsHistory ? hub.history(id) : []
        trim(now: now)
    }

    private func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.window)
        if let first = samples.first, first.date < cutoff {
            samples.removeAll { $0.date < cutoff }
        }
    }
}

extension MetricPresentation {
    /// `WARN ≥ 80 · CRIT ≥ 95 · WARN ≤ 20`: the thresholds a descriptor defines; nil when it has none.
    static func thresholdText(_ d: MetricDescriptor) -> String? {
        func f(_ v: Double) -> String { TelemetryFormat.value(v, unit: d.unit, fractionDigits: d.fractionDigits) }
        var parts: [String] = []
        if let v = d.warnAbove { parts.append("WARN ≥ \(f(v))") }
        if let v = d.criticalAbove { parts.append("CRIT ≥ \(f(v))") }
        if let v = d.warnBelow { parts.append("WARN ≤ \(f(v))") }
        if let v = d.criticalBelow { parts.append("CRIT ≤ \(f(v))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
