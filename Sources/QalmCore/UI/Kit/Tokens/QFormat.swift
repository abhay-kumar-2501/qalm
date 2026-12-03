import Foundation

/// Number formatting for every surface, in one place (UI-PRD 3.3, moved from `HUDFormat`):
/// fixed fraction digits per metric; a thin space between value and unit (`41.2 °C`);
/// SI prefixes so the mantissa has at most 4 digits (`842 kB/s`, `1.21 GB`); a sign on signed
/// quantities (`-8.3 W`, `+21.6 W`); optional padding to a fixed width so nothing jitters.
///
/// Pure and locale-independent (always `.` as the decimal separator), so tests and exports are stable.
public enum QFormat {
    /// U+2009 THIN SPACE, between a value and its unit.
    public static let thinSpace = "\u{2009}"
    /// U+2007 FIGURE SPACE, as wide as a digit; used for padding.
    public static let figureSpace = "\u{2007}"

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
    ///   - width: pad the number (not the unit) on the left with figure spaces to this many characters.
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
            number = String(repeating: figureSpace, count: width - number.count) + number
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

    // MARK: Locale-aware (UI-PRD 7.2): user-facing numbers, dates and durations

    /// A number in the user's locale with fixed fraction digits.
    public static func number(_ value: Double, fractionDigits: Int = 0, locale: Locale = .current) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)).locale(locale))
    }

    /// A duration in words, `2 hr, 5 min`, in the user's locale.
    public static func durationUnits(_ duration: Duration, locale: Locale = .current) -> String {
        duration.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
    }

    /// A time of day in the user's locale, `14:05` or `2:05 PM`.
    public static func time(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
    }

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
