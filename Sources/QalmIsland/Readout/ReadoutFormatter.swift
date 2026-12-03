import Foundation
import QalmCore

/// One piece of the readout string and the state that colours it.
struct ReadoutRun: Equatable, Sendable {
    var text: String
    var state: MetricState
}

struct ReadoutOutput: Equatable, Sendable {
    var runs: [ReadoutRun]
    /// The runs joined: the string shown (or the tooltip, or the Island text).
    var text: String { runs.map(\.text).joined() }
}

/// Builds the readout string (spec 8.1). Pure: fields, descriptors, latest values, the compact
/// flag and the ladder level go in; runs and the plain string come out.
///
/// Every field's number is padded toward a width derived from its descriptor, by at most one
/// figure space (more leaves uneven gaps between fields). Known limits: SI-prefixed units (B/s,
/// Hz) change length with the prefix, and a value wider than the descriptor's range overflows
/// its padding.
enum ReadoutFormatter {
    /// Between two fields.
    static let separator = "  "
    /// Shown for a field that has no reading (or a non-numeric one).
    static let placeholder = "--"
    /// The bolt of the default power field while charging.
    /// U+FE0E asks for the text form: without it the bolt draws as a color emoji in the menu bar.
    static let bolt = "⚡\u{FE0E}"

    static func output(fields: [ReadoutPin],
                       descriptors: [MetricID: MetricDescriptor],
                       values: [MetricID: MetricValue],
                       isCharging: Bool,
                       compact: Bool,
                       colorByState: Bool,
                       level: ReadoutLadder.Level) -> ReadoutOutput {
        // Levels below `full` use the compact form without glyphs; `glyph` and `island` show
        // the full readout (tooltip, Island text, menu row).
        var useCompact = compact
        var allowGlyphs = true
        var shown = Array(fields.prefix(ReadoutDefaults.maxFields))
        switch level {
        case .full, .glyph, .island:
            break
        case .compact:
            useCompact = true
            allowGlyphs = false
        case .dropped(let n):
            useCompact = true
            allowGlyphs = false
            shown = Array(shown.prefix(max(1, shown.count - n)))
        }

        var runs: [ReadoutRun] = []
        for field in shown {
            let resolved = resolve(field, descriptors: descriptors, isCharging: isCharging)
            guard let descriptor = resolved.descriptor else { continue }
            if !runs.isEmpty { runs.append(ReadoutRun(text: separator, state: .normal)) }
            let number = number(values[descriptor.id])
            var format = field.format
            if resolved.substituted, format == .bare { format = .glyph }
            if !allowGlyphs { format = .bare }
            let text = fieldText(descriptor: descriptor, value: number, format: format, compact: useCompact,
                                 width: resolved.width, boltGlyph: resolved.substituted)
            let state: MetricState = (colorByState ? number.map { descriptor.state(for: $0) } : nil) ?? .normal
            runs.append(ReadoutRun(text: text, state: state))
        }
        return ReadoutOutput(runs: runs)
    }

    /// Padded width, in characters, of a descriptor's number part.
    static func width(for descriptor: MetricDescriptor) -> Int {
        switch descriptor.unit {
        case .bytes, .bytesPerSecond, .bitsPerSecond, .hertz:
            return 4   // SI-scaled mantissas have at most 4 characters ("1.21", "842")
        default:
            break
        }
        var integerDigits = 3
        var signWidth = 0
        if let range = descriptor.range {
            let bound = max(abs(range.lowerBound), abs(range.upperBound))
            if bound.isFinite { integerDigits = String(Int(min(bound, 1e9))).count }
            if range.lowerBound < 0 { signWidth = 1 }
        }
        let fraction = descriptor.fractionDigits > 0 ? descriptor.fractionDigits + 1 : 0
        return integerDigits + fraction + signWidth
    }

    /// The short symbol for glyph format; the descriptor's short label when there is no symbol.
    static func glyph(for descriptor: MetricDescriptor) -> String {
        switch descriptor.unit {
        case .watts: bolt
        case .celsius: "T"
        case .percent: "◔"
        case .hertz, .kilohertz: "∿"
        case .bytes, .bytesPerSecond: "▤"
        default: descriptor.shortLabel
        }
    }

    // MARK: Pieces

    struct Resolved {
        var descriptor: MetricDescriptor?
        var width: Int
        var substituted: Bool
    }

    /// The charging substitute replaces the metric while charging (when the hub has it). The
    /// width is the wider of the two so plugging in does not move the digits.
    static func resolve(_ field: ReadoutPin, descriptors: [MetricID: MetricDescriptor], isCharging: Bool) -> Resolved {
        let primary = descriptors[field.metric]
        if let substituteID = field.chargingSubstitute, let substitute = descriptors[substituteID] {
            let width = max(primary.map(width(for:)) ?? 0, width(for: substitute))
            return isCharging ? Resolved(descriptor: substitute, width: width, substituted: true)
                              : Resolved(descriptor: primary, width: width, substituted: false)
        }
        return Resolved(descriptor: primary, width: primary.map(width(for:)) ?? 0, substituted: false)
    }

    private static func number(_ value: MetricValue?) -> Double? {
        switch value {
        case .number(let v): v.isFinite ? v : nil
        case .vector(let values): values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        default: nil
        }
    }

    private static func fieldText(descriptor: MetricDescriptor, value: Double?, format: ReadoutPin.Format,
                                  compact: Bool, width: Int, boltGlyph: Bool) -> String {
        var body: String
        if let value {
            body = HUDFormat.value(value, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits, width: width)
        } else {
            let pad = min(max(0, width - placeholder.count), HUDFormat.maxPadding)
            body = String(repeating: HUDFormat.figureSpace, count: pad) + placeholder
            if !descriptor.unit.symbol.isEmpty { body += HUDFormat.thinSpace + descriptor.unit.symbol }
        }
        if compact { body = body.replacingOccurrences(of: HUDFormat.thinSpace, with: "") }
        switch format {
        case .bare: return body
        case .glyph: return (boltGlyph ? bolt : glyph(for: descriptor)) + body
        case .shortLabel: return descriptor.shortLabel + " " + body
        }
    }
}
