import Foundation
import Observation
import QalmCore

/// The source classes of spec 4.5 and 7.3: P public (APIs and command-line tools), U undocumented
/// keys, X private frameworks. A different axis from the V/U/N status of 0A.
public enum SourceClass: String, Sendable, Equatable {
    case publicAPI = "P"
    case undocumented = "U"
    case privateFramework = "X"

    public init(_ source: MetricSource) {
        switch source {
        case .publicAPI, .commandLine, .derived: self = .publicAPI
        case .undocumentedKey: self = .undocumented
        case .privateFramework: self = .privateFramework
        }
    }
}

/// Plain text and numbers derived from a descriptor and a reading. Pure, so it is tested without UI.
public enum MetricPresentation {
    /// The chip words of spec 7.3 for a source: `PUBLIC`, `UNDOCUMENTED`, `PRIVATE FRAMEWORK`, `CLI`, `DERIVED`.
    public static func sourceChip(_ source: MetricSource) -> String {
        switch source {
        case .publicAPI: "PUBLIC"
        case .undocumentedKey: "UNDOCUMENTED"
        case .privateFramework: "PRIVATE FRAMEWORK"
        case .commandLine: "CLI"
        case .derived: "DERIVED"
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
        default:
            return HUDFormat.reading(reading.value, descriptor: descriptor, signed: isSigned(descriptor))
        }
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
        guard let reading else { return .normal }
        switch reading.value {
        case .number(let v): return descriptor.state(for: v)
        case .vector(let values): return values.map(descriptor.state(for:)).max() ?? .normal
        case .text, .flag: return .normal
        }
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

    /// "1.0 Hz", "4.0 Hz", "0.2 Hz", "EVENT": the rate a metric actually runs at, given the demand
    /// the dashboard asked for, the probe's own cap and the power situation (spec 4.2, 12).
    public static func rateLabel(demand: SampleDemand?, cap: SampleDemand, onBattery: Bool, lowPower: Bool) -> String {
        guard let demand else { return "OFF" }
        let effective = min(demand, cap)
        let hz: Double
        switch effective {
        case .passive, .event: return effective == .passive ? "PASSIVE" : "EVENT"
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

/// min, average and maximum of a series.
public struct SeriesStats: Sendable, Equatable {
    public let min: Double
    public let average: Double
    public let max: Double

    public init?(_ samples: [MetricSample]) {
        let values = samples.map(\.value).filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return nil }
        min = lo
        max = hi
        average = values.reduce(0, +) / Double(values.count)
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

extension MetricModel {
    /// The hub's ring buffer holds 720 samples per metric (12 minutes at 1 Hz; the dashboard shows 10).
    nonisolated static let bufferCapacity = 720
}

extension MetricPresentation {
    /// `WARN ≥ 80 · CRIT ≥ 95 · WARN ≤ 20`: the thresholds a descriptor defines; nil when it has none.
    static func thresholdText(_ d: MetricDescriptor) -> String? {
        func f(_ v: Double) -> String { HUDFormat.value(v, unit: d.unit, fractionDigits: d.fractionDigits) }
        var parts: [String] = []
        if let v = d.warnAbove { parts.append("WARN ≥ \(f(v))") }
        if let v = d.criticalAbove { parts.append("CRIT ≥ \(f(v))") }
        if let v = d.warnBelow { parts.append("WARN ≤ \(f(v))") }
        if let v = d.criticalBelow { parts.append("CRIT ≤ \(f(v))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
