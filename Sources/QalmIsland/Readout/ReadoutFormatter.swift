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
/// Every field's number is padded to a width derived from its descriptor, so the item keeps its
/// width as values change. Known limits: SI-prefixed units (B/s, Hz) change length with the
/// prefix, and a value wider than the descriptor's range overflows its padding.
enum ReadoutFormatter {
    /// Between two fields.
    static let separator = "  "
    /// Shown for a field that has no reading (or a non-numeric one).
    static let placeholder = "--"
    /// The bolt of the default power field while charging.
    static let bolt = "⚡"

    static func output(fields: [ReadoutPin],
                       descriptors: [MetricID: MetricDescriptor],
                       values: [MetricID: MetricValue],
                       isCharging: Bool,
                       compact: Bool,
                       colorByState: Bool,
                       level: ReadoutLadder.Level) -> ReadoutOutput {
        var runs: [ReadoutRun] = []
        for piece in pieces(fields: fields, descriptors: descriptors, values: values, isCharging: isCharging,
                            compact: compact, colorByState: colorByState, level: level) {
            if !runs.isEmpty { runs.append(ReadoutRun(text: separator, state: .normal)) }
            runs.append(ReadoutRun(text: piece.text, state: piece.state))
        }
        return ReadoutOutput(runs: runs)
    }

    /// The fields as pieces: the mark split from the text (telemetry spec 8.2). The joined
    /// `output` text is built from these, so the tooltip and the Island text are unchanged.
    static func pieces(fields: [ReadoutPin],
                       descriptors: [MetricID: MetricDescriptor],
                       values: [MetricID: MetricValue],
                       isCharging: Bool,
                       compact: Bool,
                       colorByState: Bool,
                       level: ReadoutLadder.Level) -> [ReadoutPiece] {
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

        var result: [ReadoutPiece] = []
        for field in shown {
            let resolved = resolve(field, descriptors: descriptors, isCharging: isCharging)
            guard let descriptor = resolved.descriptor else { continue }
            let number = number(values[descriptor.id])
            var format = field.format
            if resolved.substituted, format == .bare { format = .glyph }
            if !allowGlyphs { format = .bare }
            let body = bodyText(descriptor: descriptor, value: number, compact: useCompact, width: resolved.width)
            let state: MetricState = (colorByState ? number.map { descriptor.state(for: $0) } : nil) ?? .normal
            result.append(ReadoutPiece(
                field: field, descriptor: descriptor, format: format,
                textMark: textMark(descriptor: descriptor, format: format, boltGlyph: resolved.substituted),
                mark: ReadoutSymbols.mark(for: descriptor, format: format, value: number, chargingBolt: resolved.substituted),
                body: body, value: number, state: state, width: resolved.width, compact: useCompact))
        }
        return result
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

    /// The number (padded to `width`) and unit; the placeholder when there is no value.
    static func bodyText(descriptor: MetricDescriptor, value: Double?, compact: Bool, width: Int) -> String {
        var body: String
        if let value {
            body = HUDFormat.value(value, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits, width: width)
        } else {
            let pad = max(0, width - placeholder.count)
            body = String(repeating: HUDFormat.figureSpace, count: pad) + placeholder
            if !descriptor.unit.symbol.isEmpty { body += HUDFormat.thinSpace + descriptor.unit.symbol }
        }
        if compact { body = body.replacingOccurrences(of: HUDFormat.thinSpace, with: "") }
        return body
    }

    /// The readout in words for VoiceOver (telemetry spec 8.2): "System load 7.5 watts, SoC
    /// temperature 41 degrees Celsius, Battery 82 percent". States other than normal are named.
    static func spoken(_ pieces: [ReadoutPiece]) -> String {
        pieces.map { piece in
            let descriptor = piece.descriptor
            var words = descriptor.title
            if let value = piece.value {
                switch descriptor.unit {
                case .bytes, .bytesPerSecond, .bitsPerSecond, .hertz:
                    // SI-scaled: keep the prefixed symbol ("1.21 MB/s").
                    words += " " + HUDFormat.value(value, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits)
                        .replacingOccurrences(of: HUDFormat.thinSpace, with: " ")
                default:
                    words += " " + HUDFormat.value(value, unit: .none, fractionDigits: descriptor.fractionDigits)
                    let unit = HUDAccessibilityText.spokenUnit(descriptor.unit)
                    if !unit.isEmpty { words += " " + unit }
                }
            } else {
                words += " no reading"
            }
            if piece.state != .normal { words += ", " + piece.state.rawValue }
            return words
        }.joined(separator: ", ")
    }

    /// The character mark of the plain text (tooltip, Island text): unchanged from before cells.
    private static func textMark(descriptor: MetricDescriptor, format: ReadoutPin.Format, boltGlyph: Bool) -> String {
        switch format {
        case .bare: ""
        case .glyph: boltGlyph ? bolt : glyph(for: descriptor)
        case .shortLabel: descriptor.shortLabel + " "
        }
    }
}

/// One field of the readout with its mark split from its text.
struct ReadoutPiece: Sendable {
    var field: ReadoutPin
    /// The descriptor shown (the charging substitute's while charging).
    var descriptor: MetricDescriptor
    /// The effective format (bare below `full`; glyph for the charging substitute).
    var format: ReadoutPin.Format
    /// The character mark of the plain text ("⚡", "T", "BAT ").
    var textMark: String
    /// The mark drawn in the menu bar.
    var mark: ReadoutMark
    /// Number (padded) and unit.
    var body: String
    var value: Double?
    var state: MetricState
    /// Padded width of the number, in characters.
    var width: Int
    var compact: Bool

    /// The plain text of this field: character mark + body.
    var text: String { textMark + body }
}
