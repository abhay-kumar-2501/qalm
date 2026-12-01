import Foundation
import QalmCore

/// How one readout field is drawn in the menu bar (telemetry spec 8.1). Stored per field in
/// `island.readout.cellStyles` (metric raw value → style raw value); a missing entry is `value`.
enum ReadoutCellStyle: String, CaseIterable, Codable, Sendable {
    /// [mark] value + unit.
    case value
    /// A 14 pt gauge ring + value (ranged metrics).
    case ring
    /// A 4 × 14 pt vertical level capsule + value (ranged metrics).
    case bar
    /// A 28 × 12 pt sparkline of the last 2 minutes + value (metrics with history).
    case trend
    /// One bar per element of a vector, P cluster first (`cpu.load.perCore`).
    case cores
    /// Two stacked lines: the field's metric over its natural partner.
    case pair

    var title: String {
        switch self {
        case .value: "Value"
        case .ring: "Ring"
        case .bar: "Bar"
        case .trend: "Trend"
        case .cores: "Cores"
        case .pair: "Pair"
        }
    }

    /// Whether this style can draw `descriptor`. `latest` tells a vector from a number;
    /// `available` is the catalogue (a pair needs its partner in it).
    func isValid(for descriptor: MetricDescriptor, latest: MetricValue?, available: Set<MetricID>) -> Bool {
        let vector = ReadoutCellStyle.isVector(descriptor, latest: latest)
        switch self {
        case .value: return true
        case .ring, .bar: return descriptor.range != nil
        case .trend: return descriptor.keepsHistory && !vector
        case .cores: return vector
        case .pair:
            guard let partner = ReadoutPairs.partner(of: descriptor.id) else { return false }
            return available.contains(partner)
        }
    }

    /// The styles valid for a metric, in menu order (`value` always first).
    static func valid(for descriptor: MetricDescriptor, latest: MetricValue?, available: Set<MetricID>) -> [ReadoutCellStyle] {
        allCases.filter { $0.isValid(for: descriptor, latest: latest, available: available) }
    }

    /// Vectors known by ID (before their first reading) or by their latest value.
    static let knownVectors: Set<MetricID> = ["cpu.load.perCore", "thermal.soc.sensors", "battery.cellVoltages"]

    static func isVector(_ descriptor: MetricDescriptor, latest: MetricValue?) -> Bool {
        if case .vector = latest { return true }
        if latest == nil { return knownVectors.contains(descriptor.id) }
        return false
    }
}

/// Natural partners for the `pair` style. The partner is implied by the field's metric; it is
/// not a second field.
enum ReadoutPairs {
    static let pairs: [(MetricID, MetricID)] = [
        ("network.down", "network.up"),
        ("storage.read", "storage.write"),
        ("cpu.load.pCluster", "cpu.load.eCluster"),
        ("power.systemIn", "power.systemLoad"),
    ]

    /// The other half of a pair (either direction), nil for metrics without one.
    static func partner(of metric: MetricID) -> MetricID? {
        for (a, b) in pairs {
            if a == metric { return b }
            if b == metric { return a }
        }
        return nil
    }

    /// The short lead of a pair line: `↓ 1.2 MB/s` over `↑ 34 KB/s`.
    static func lead(for metric: MetricID) -> String {
        switch metric.rawValue {
        case "network.down": "↓"
        case "network.up": "↑"
        case "storage.read": "R"
        case "storage.write": "W"
        case "cpu.load.pCluster": "P"
        case "cpu.load.eCluster": "E"
        case "power.systemIn": "In"
        case "power.systemLoad": "Sys"
        default: ""
        }
    }
}

extension SettingKey where Value == [String: String] {
    /// `island.readout.cellStyles`: metric raw value → `ReadoutCellStyle` raw value. Missing
    /// entries (and unknown or no-longer-valid styles) draw as `value`.
    static var readoutCellStyles: SettingKey<[String: String]> { SettingKey("island.readout.cellStyles", default: [:]) }
}

extension ReadoutCellStyle {
    /// The stored style for a metric, `value` when missing or unknown.
    static func stored(_ metric: MetricID, in styles: [String: String]) -> ReadoutCellStyle {
        styles[metric.rawValue].flatMap(ReadoutCellStyle.init(rawValue:)) ?? .value
    }

    /// `styles` with `style` set for `metric`; `value` removes the entry (it is the default).
    static func setting(_ style: ReadoutCellStyle, for metric: MetricID, in styles: [String: String]) -> [String: String] {
        var copy = styles
        copy[metric.rawValue] = style == .value ? nil : style.rawValue
        return copy
    }
}
