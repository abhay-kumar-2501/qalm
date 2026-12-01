import AppKit
import QalmCore

/// The leading mark of a readout cell: an SF Symbol, the descriptor's short label, or nothing.
enum ReadoutMark: Equatable, Hashable, Sendable {
    case symbol(String)
    case label(String)
    case none
}

/// The mark table of telemetry spec 8.1 (replacing the `⚡ T ◔ ∿ ▤` characters in the bar; the
/// characters stay in the plain text used for the tooltip and the Island fallback).
enum ReadoutSymbols {
    /// Watts, and the charging substitute.
    static let bolt = "bolt.fill"
    /// Added to a cell at caution or warning so state is never colour alone.
    static let alert = "exclamationmark.triangle.fill"
    /// Symbols are drawn at this size, medium weight.
    static let pointSize: CGFloat = 11

    /// The SF Symbol for a descriptor, nil when the table has none (the short label is used).
    /// `value` picks the battery level variant.
    static func symbol(for descriptor: MetricDescriptor, value: Double?) -> String? {
        let id = descriptor.id.rawValue
        if id == "battery.percent" { return battery(value) }
        switch descriptor.unit {
        case .watts: return bolt
        case .celsius: return "thermometer.medium"
        case .nits: return "sun.max"
        case .bytesPerSecond, .bitsPerSecond, .megabitsPerSecond:
            if id.hasSuffix(".down") || id.hasSuffix(".read") || id.hasSuffix("Down") || id.hasSuffix("Read") { return "arrow.down" }
            if id.hasSuffix(".up") || id.hasSuffix(".write") || id.hasSuffix("Up") || id.hasSuffix("Write") { return "arrow.up" }
        default:
            break
        }
        if id.contains("brightness") { return "sun.max" }
        if id.hasPrefix("wifi.") { return "wifi" }
        if id.hasPrefix("storage.") { return "internaldrive" }
        if id.hasPrefix("cpu."), descriptor.unit == .percent { return "cpu" }
        if id.hasPrefix("memory.") { return "memorychip" }
        return nil
    }

    /// `battery.100percent` and its siblings, nearest to the value (100 without one).
    static func battery(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "battery.100percent" }
        let steps = [0, 25, 50, 75, 100]
        let nearest = steps.min { abs(Double($0) - value) < abs(Double($1) - value) } ?? 100
        return "battery.\(nearest)percent"
    }

    /// The mark for a field's format: `glyph` = symbol (short label when the table has none),
    /// `shortLabel` = the short label, `bare` = nothing. The charging substitute always shows the bolt.
    static func mark(for descriptor: MetricDescriptor, format: ReadoutPin.Format, value: Double?,
                     chargingBolt: Bool) -> ReadoutMark {
        switch format {
        case .bare: return .none
        case .shortLabel: return .label(descriptor.shortLabel)
        case .glyph:
            if chargingBolt { return .symbol(bolt) }
            return symbol(for: descriptor, value: value).map(ReadoutMark.symbol) ?? .label(descriptor.shortLabel)
        }
    }

    /// The symbol image at 11 pt medium, nil for an unknown name.
    static func image(_ name: String, color: NSColor? = nil) -> NSImage? {
        var configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        if let color { configuration = configuration.applying(NSImage.SymbolConfiguration(paletteColors: [color])) }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }
}
