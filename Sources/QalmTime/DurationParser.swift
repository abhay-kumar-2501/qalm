import Foundation

/// A parsed `timer` command: how long and, optionally, what for.
struct TimerSpec: Equatable, Sendable {
    var seconds: Double
    var name: String?
}

enum DurationError: Error, Equatable, Sendable {
    case empty, unrecognized, notPositive, tooLong

    var message: String {
        switch self {
        case .empty: "Type a duration, for example 5m, 1:30 (min:sec) or 1h30m"
        case .unrecognized: "Not a duration. Try 5m, 1:30 (min:sec), 1h30m, 10s or 90 (minutes)"
        case .notPositive: "A timer must be longer than zero"
        case .tooLong: "A timer can be at most 24 hours"
        }
    }
}

/// Parses the argument of `timer`: `5m tea`, `25:00`, `1h30m`, `10s test`, `90` (bare number =
/// minutes), `1:30:00`, `1.5h` or `1,5h`. A colon pair is minutes:seconds, as in Clock and Siri
/// (`1:30` is 1 min 30 s); three parts are hours:minutes:seconds. Pure. Zero, negative and over-24-hour durations are rejected.
enum DurationParser {
    static let maxSeconds: Double = 24 * 3600

    /// Longest name kept; anything longer is cut.
    static let maxNameLength = 60

    static func parse(_ text: String) -> Result<TimerSpec, DurationError> {
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return .failure(.empty) }
        guard let (seconds, used) = leadingDuration(chars) else {
            if chars.count > 1, chars[0] == "-", chars[1].isASCIIDigit { return .failure(.notPositive) }
            return .failure(.unrecognized)
        }
        if let problem = validate(seconds: seconds) { return .failure(problem) }
        let rest = String(chars[used...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(TimerSpec(seconds: seconds, name: cleanName(rest)))
    }

    /// Whole-string variant for verb parameters and tests: no trailing name allowed.
    static func parseDuration(_ text: String) -> Result<Double, DurationError> {
        switch parse(text) {
        case .success(let spec): spec.name == nil ? .success(spec.seconds) : .failure(.unrecognized)
        case .failure(let error): .failure(error)
        }
    }

    /// nil when `seconds` is a usable timer length.
    static func validate(seconds: Double) -> DurationError? {
        if !seconds.isFinite || seconds <= 0 { return .notPositive }
        if seconds > maxSeconds { return .tooLong }
        return nil
    }

    static func cleanName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNameLength))
    }

    // MARK: Scanning

    private static func leadingDuration(_ c: [Character]) -> (Double, Int)? {
        // Clock form: digits directly followed by a colon.
        var i = 0
        while i < c.count, c[i].isASCIIDigit { i += 1 }
        if i > 0, i < c.count, c[i] == ":" { return clock(c) }
        return units(c)
    }

    /// `m:ss` or `h:mm:ss`, ended by whitespace or the end of the text.
    private static func clock(_ c: [Character]) -> (Double, Int)? {
        var parts: [Double] = []
        var i = 0
        while true {
            let start = i
            while i < c.count, c[i].isASCIIDigit { i += 1 }
            guard i > start, i - start <= 6, let value = Double(String(c[start..<i])) else { return nil }
            parts.append(value)
            if i < c.count, c[i] == ":", parts.count < 3 { i += 1; continue }
            break
        }
        if i < c.count, !c[i].isWhitespace { return nil }
        guard parts.count >= 2 else { return nil }
        if parts.count == 2 {
            guard parts[1] < 60 else { return nil }
            return (parts[0] * 60 + parts[1], i)
        }
        guard parts[1] < 60, parts[2] < 60 else { return nil }
        return (parts[0] * 3600 + parts[1] * 60 + parts[2], i)
    }

    /// "1.5h" and "1,5h" both mean an hour and a half: a timer never has thousands, so a comma is
    /// a decimal mark; the current locale's own separator is accepted too.
    private static var decimalSeparators: Set<Character> {
        var set: Set<Character> = [".", ","]
        if let mark = Locale.current.decimalSeparator?.first { set.insert(mark) }
        return set
    }

    private static func number(_ c: [Character], _ from: Int) -> (Double, Int)? {
        var i = from
        while i < c.count, c[i].isASCIIDigit { i += 1 }
        guard i > from else { return nil }
        if i + 1 < c.count, decimalSeparators.contains(c[i]), c[i + 1].isASCIIDigit {
            i += 1
            while i < c.count, c[i].isASCIIDigit { i += 1 }
        }
        // Double() only knows ".": swap whichever separator the user typed.
        let digits = String(c[from..<i].map { decimalSeparators.contains($0) ? "." : $0 })
        guard let value = Double(digits) else { return nil }
        return (value, i)
    }

    private static func unitMultiplier(_ word: String) -> Double? {
        switch word {
        case "h", "hr", "hrs", "hour", "hours": 3600
        case "m", "min", "mins", "minute", "minutes": 60
        case "s", "sec", "secs", "second", "seconds": 1
        default: nil
        }
    }

    /// `1h30m`, `10s`, `5 min`, `90`. A lone number is minutes. A number glued to the end of a
    /// larger unit takes the next smaller one (`1h30` is 1 h 30 min, `5m30` is 5 min 30 s).
    private static func units(_ c: [Character]) -> (Double, Int)? {
        var i = 0
        var total = 0.0
        var components = 0
        var implied: Double?
        while true {
            var j = i
            if components > 0 { while j < c.count, c[j] == " " { j += 1 } }
            let adjacent = j == i
            guard let (n, afterNumber) = number(c, j) else { break }
            var k = afterNumber
            while k < c.count, c[k] == " " { k += 1 }
            var wordEnd = k
            while wordEnd < c.count, c[wordEnd].isLetter { wordEnd += 1 }
            let word = String(c[k..<wordEnd]).lowercased()
            if let multiplier = unitMultiplier(word) {
                total += n * multiplier
                components += 1
                i = wordEnd
                implied = multiplier == 3600 ? 60 : (multiplier == 60 ? 1 : nil)
            } else if components == 0 {
                total = n * 60
                components = 1
                i = afterNumber
                break
            } else if adjacent, let multiplier = implied {
                total += n * multiplier
                components += 1
                i = afterNumber
                break
            } else {
                break
            }
        }
        return components > 0 ? (total, i) : nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

/// Time as text: `5:00`, `1:30:00`.
enum DurationFormat {
    /// Rounds up to a whole second so a timer never shows `0:00` while time is left.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
