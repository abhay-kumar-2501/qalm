import Foundation

/// Number formatting for every HUD surface, in one place (spec 5.3):
/// fixed fraction digits per metric; a thin space between value and unit (`41.2 °C`);
/// SI prefixes so the mantissa has at most 4 digits (`842 kB/s`, `1.21 GB`); a sign on signed
/// quantities (`-8.3 W`, `+21.6 W`); optional padding to a fixed width so nothing jitters.
///
/// Pure and locale-independent (always `.` as the decimal separator), so tests and exports are stable.
public enum HUDFormat {
    /// U+2009 THIN SPACE, between a value and its unit.
    public static let thinSpace = "\u{2009}"
    /// U+2007 FIGURE SPACE, as wide as a digit; used for padding.
    public static let figureSpace = "\u{2007}"
    /// The most figure spaces padding adds: one digit's worth. More makes uneven gaps.
    public static let maxPadding = 1

    /// Units that take SI prefixes (decimal: k = 1000).
    static func prefixable(_ unit: MetricUnit) -> Bool {
        switch unit {
        case .bytes, .bytesPerSecond, .bitsPerSecond, .hertz: true
        default: false
        }
    }

    /// A value with its unit.
    /// - Parameters:
    ///   - fractionDigits: digits after the point. Where an SI prefix applies (k and up), the
    ///     mantissa instead gets 2, 1 or 0 digits below 10, 100 and 1000: at most 4 digits.
    ///   - signed: always show the sign (signed quantities such as battery power).
    ///   - width: pad the number (not the unit) on the left with figure spaces toward this many
    ///     characters, by at most `maxPadding` spaces.
    public static func value(_ value: Double, unit: MetricUnit, fractionDigits: Int = 0,
                             signed: Bool = false, width: Int? = nil) -> String {
        guard value.isFinite else { return join("--", unit.symbol) }
        var number: String
        var symbol = unit.symbol
        if prefixable(unit) {
            let (scaled, prefix) = siScale(value)
            let digits: Int
            if prefix.isEmpty {
                digits = max(0, fractionDigits)
            } else {
                digits = abs(scaled) >= 100 ? 0 : abs(scaled) >= 10 ? 1 : 2
            }
            number = fixed(scaled, digits: digits)
            symbol = prefix + symbol
        } else {
            number = fixed(value, digits: max(0, fractionDigits))
        }
        if signed, !number.hasPrefix("-"), !isZero(number) { number = "+" + number }
        if let width, number.count < width {
            number = String(repeating: figureSpace, count: min(width - number.count, maxPadding)) + number
        }
        return join(number, symbol)
    }

    /// A reading formatted with its descriptor: numbers with unit and fraction digits, vectors as
    /// their mean, flags as `ON`/`OFF`, text as is.
    public static func reading(_ value: MetricValue, descriptor: MetricDescriptor, signed: Bool = false) -> String {
        switch value {
        case .number(let v):
            return self.value(v, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits, signed: signed)
        case .vector(let values):
            guard !values.isEmpty else { return "--" }
            let mean = values.reduce(0, +) / Double(values.count)
            return self.value(mean, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits, signed: signed)
        case .flag(let on):
            return on ? "ON" : "OFF"
        case .text(let s):
            return s
        }
    }

    /// `h:mm` for durations of an hour or more, otherwise `m:ss`. "FULL IN 3:12".
    public static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d", total / 3600, (total % 3600) / 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// A plain duration in words, for a time to full or remaining: "26 min", "1 h 5 min", "6 h".
    /// Rounded to the nearest minute ("1 min" for 59 s, "0 min" for 0); "--" when not a duration.
    public static func durationText(seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        // Clamped first: `Int(_:)` traps on a value out of range (a year is far beyond any battery).
        let minutes = Int((min(seconds, 366 * 86_400) / 60).rounded())
        guard minutes >= 60 else { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// What a time to full or remaining reads while macOS is still estimating it.
    public static let estimatingText = "Estimating…"

    /// Island only (deprecated elsewhere: native surfaces draw sentence case as written).
    /// Label text as drawn: lowercase (render with `HUDFont.label` and `HUDFont.labelTracking`).
    /// Components that own their `Text` draw the original string with `.textCase(HUDFont.labelCase)`
    /// instead, so VoiceOver keeps it; this helper serves call sites that pass a transformed string.
    public static func label(_ text: String) -> String { text.lowercased() }

    // MARK: Helpers

    static func siScale(_ value: Double) -> (Double, String) {
        let prefixes = ["", "k", "M", "G", "T", "P"]
        var scaled = value
        var index = 0
        while abs(scaled) >= 1000, index < prefixes.count - 1 {
            scaled /= 1000
            index += 1
        }
        // Rounding can push 999.96 to "1000"; move up one prefix instead.
        if abs(scaled) >= 999.5, index < prefixes.count - 1 {
            scaled /= 1000
            index += 1
        }
        return (scaled, prefixes[index])
    }

    static func fixed(_ value: Double, digits: Int) -> String {
        let s = String(format: "%.\(digits)f", value)
        return isZero(s) ? s.replacingOccurrences(of: "-", with: "") : s
    }

    static func isZero(_ s: String) -> Bool {
        s.allSatisfy { $0 == "0" || $0 == "." || $0 == "-" || $0 == "+" }
    }

    static func join(_ number: String, _ symbol: String) -> String {
        symbol.isEmpty ? number : number + thinSpace + symbol
    }
}
