import Foundation

/// Pure parsing for keep-awake arguments (spec 10.2): `90m`, `1h30m`, `1h 30m`, `45s`, `2h`,
/// `1.5h`, a bare number (minutes), and clock times `17:00`, `5pm`, `5:30pm`.
enum DurationParser {
    /// The longest hold the command bar accepts: 7 days.
    static let maxSeconds: TimeInterval = 7 * 24 * 3600

    /// Seconds for a duration, or nil when `text` is not one, is under a second, or is over 7 days.
    /// `nan`, `inf` and huge numbers are not durations.
    static func seconds(_ text: String, limit: TimeInterval = maxSeconds) -> TimeInterval? {
        let s = text.lowercased().filter { !$0.isWhitespace }
        guard !s.isEmpty else { return nil }
        // A bare number means minutes.
        if let minutes = Double(s) { return valid(minutes * 60, limit: limit) }

        var total: TimeInterval = 0
        var number = ""
        var unit = ""
        var sawUnit = false

        func flush() -> Bool {
            guard !number.isEmpty, let value = Double(number) else { return false }
            let multiplier: Double
            switch unit {
            case "h", "hr", "hrs", "hour", "hours": multiplier = 3600
            case "m", "min", "mins", "minute", "minutes": multiplier = 60
            case "s", "sec", "secs", "second", "seconds": multiplier = 1
            default: return false
            }
            total += value * multiplier
            number = ""
            unit = ""
            sawUnit = true
            return true
        }

        for ch in s {
            if ch.isNumber || ch == "." {
                if !unit.isEmpty { guard flush() else { return nil } }
                number.append(ch)
            } else if ch.isLetter {
                guard !number.isEmpty else { return nil }
                unit.append(ch)
            } else {
                return nil
            }
        }
        if !number.isEmpty || !unit.isEmpty { guard flush() else { return nil } }
        return sawUnit ? valid(total, limit: limit) : nil
    }

    /// `value` when it is a finite length between 1 second and 7 days, else nil.
    static func valid(_ value: TimeInterval, limit: TimeInterval = maxSeconds) -> TimeInterval? {
        value.isFinite && value >= 1 && value <= limit ? value : nil
    }

    /// True for a real duration that is just longer than the 7 day limit (`200h`, `10081`).
    static func isTooLong(_ text: String) -> Bool {
        seconds(text) == nil && seconds(text, limit: .greatestFiniteMagnitude) != nil
    }

    /// Hour and minute of a clock time (`17:00`, `9:05`, `5pm`, `5:30 pm`, `noon`, `midnight`).
    static func clockTime(_ text: String) -> (hour: Int, minute: Int)? {
        var s = text.lowercased().filter { !$0.isWhitespace }
        if s == "noon" { return (12, 0) }
        if s == "midnight" { return (0, 0) }
        var meridiem: String?
        for suffix in ["am", "pm", "a", "p"] where s.hasSuffix(suffix) {
            meridiem = String(suffix.prefix(1))
            s.removeLast(suffix.count)
            break
        }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let rawHour = Int(parts[0]), parts[0].count <= 2 else { return nil }
        let minute = parts.count == 2 ? Int(parts[1]) ?? -1 : 0
        guard parts.count == 1 || parts[1].count == 2, (0...59).contains(minute) else { return nil }
        // Without am/pm a bare hour needs the colon form, so `awake until 5` is not a clock time
        // unless written `5:00` or `5pm`.
        if meridiem == nil && parts.count == 1 { return nil }
        var hour = rawHour
        if let meridiem {
            guard (1...12).contains(rawHour) else { return nil }
            hour = rawHour % 12 + (meridiem == "p" ? 12 : 0)
        }
        guard (0...23).contains(hour) else { return nil }
        return (hour, minute)
    }

    /// The next time the clock reads `hour:minute` strictly after `now`.
    static func nextOccurrence(hour: Int, minute: Int, after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
                          matchingPolicy: .nextTime, direction: .forward)
    }

    /// `1 hour`, `1 hour 30 minutes`, `45 minutes`, `30 seconds`.
    static func describe(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(max(seconds, 0), maxSeconds).rounded()) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) \(h == 1 ? "hour" : "hours")") }
        if m > 0 { parts.append("\(m) \(m == 1 ? "minute" : "minutes")") }
        if s > 0 && h == 0 { parts.append("\(s) \(s == 1 ? "second" : "seconds")") }
        return parts.isEmpty ? "0 seconds" : parts.joined(separator: " ")
    }

    /// The time of day the way the rest of the app shows it: `5:00 PM`, or `17:00` on a 24-hour Mac.
    static func clockText(hour: Int, minute: Int, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let parts = DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)
        guard let date = calendar.date(from: parts) else { return String(format: "%d:%02d", hour, minute) }
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale,
                                               calendar: calendar, timeZone: calendar.timeZone))
    }
}

/// A parsed `awake …` command.
enum AwakeCommand: Equatable, Sendable {
    /// Hold until switched off, for a duration, or until a clock time.
    case hold(AwakeSpan, display: Bool)
    case off

    /// Parses the arguments after the word `awake`: empty, `off`/`stop`, `display`/`screen`
    /// anywhere (keep the screen on even when Settings says it may turn off), `until <time>`, `for <duration>` or `<duration>`. nil when they do not parse.
    static func parse(arguments: String) -> AwakeCommand? {
        var words = arguments.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if words == ["off"] || words == ["stop"] { return .off }
        var display = false
        words.removeAll { word in
            let isDisplay = ["display", "screen", "displays"].contains(word)
            if isDisplay { display = true }
            return isDisplay
        }
        if words.first == "too" { words.removeFirst() }   // `awake display too`
        if words.isEmpty { return .hold(.indefinite, display: display) }
        if words.first == "until" || words.first == "till" {
            let rest = words.dropFirst().joined(separator: " ")
            guard let time = DurationParser.clockTime(rest) else { return nil }
            return .hold(.until(hour: time.hour, minute: time.minute), display: display)
        }
        if words.first == "for" { words.removeFirst() }
        guard let seconds = DurationParser.seconds(words.joined()) else { return nil }
        return .hold(.duration(seconds), display: display)
    }
}

extension AwakeCommand {
    /// True when `arguments` is a duration beyond the 7 day limit, so the bar can say so.
    static func isTooLong(arguments: String) -> Bool {
        let words = arguments.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            .filter { !["display", "screen", "displays", "too", "for"].contains($0) }
        return DurationParser.isTooLong(words.joined())
    }
}

enum AwakeSpan: Equatable, Sendable {
    case indefinite
    case duration(TimeInterval)
    case until(hour: Int, minute: Int)

    /// The end date, or nil for indefinite.
    func endDate(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .indefinite: return nil
        case .duration(let s): return now.addingTimeInterval(s)
        case .until(let h, let m): return DurationParser.nextOccurrence(hour: h, minute: m, after: now, calendar: calendar)
        }
    }

    /// Row title: `Keep awake for 1 hour`, `Keep awake until 17:00`, `Keep awake until turned off`;
    /// with `display` false, `…, screen can turn off`.
    func title(display: Bool) -> String {
        let base: String
        switch self {
        case .indefinite: base = "Keep awake until turned off"
        case .duration(let s): base = "Keep awake for \(DurationParser.describe(s))"
        case .until(let h, let m): base = "Keep awake until \(DurationParser.clockText(hour: h, minute: m))"
        }
        return display ? base : "\(base), screen can turn off"
    }
}
