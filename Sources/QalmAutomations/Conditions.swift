import Foundation
import QalmCore

/// The result of checking one condition, with the words Test run shows.
struct ConditionResult: Equatable {
    var holds: Bool
    var detail: String
}

/// What the conditions are checked against.
struct ConditionEnvironment {
    var value: (MetricID) -> MetricValue?
    var now: Date
    var lastRun: Date?
    var calendar: Calendar = .autoupdatingCurrent
}

enum ConditionEvaluator {
    static func evaluate(_ condition: Condition, in env: ConditionEnvironment) -> ConditionResult {
        switch condition {
        case .leaf(let leaf, let op, let expected):
            return compare(leaf: MetricID(leaf), op: op, expected: expected, value: env.value(MetricID(leaf)))
        case .timeBetween(let from, let to):
            guard let a = Schedule.hourMinute(from), let b = Schedule.hourMinute(to) else {
                return ConditionResult(holds: false, detail: "time range is not valid")
            }
            let c = env.calendar.dateComponents([.hour, .minute], from: env.now)
            let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            let start = a.hour * 60 + a.minute, end = b.hour * 60 + b.minute
            let inside = start <= end ? (minutes >= start && minutes < end) : (minutes >= start || minutes < end)
            return ConditionResult(holds: inside, detail: String(format: "it is %02d:%02d", minutes / 60, minutes % 60))
        case .weekdays(let days):
            let today = env.calendar.component(.weekday, from: env.now)
            return ConditionResult(holds: days.contains(today), detail: "today is \(Schedule.weekdayNames([today]))")
        case .notRunWithin(let minutes):
            guard let last = env.lastRun else { return ConditionResult(holds: true, detail: "it has not run yet") }
            let elapsed = env.now.timeIntervalSince(last)
            return ConditionResult(holds: elapsed >= Double(minutes) * 60,
                                   detail: "it last ran \(HUDFormat.duration(max(0, elapsed))) ago")
        }
    }

    private static func compare(leaf: MetricID, op: CompareOp, expected: Scalar, value: MetricValue?) -> ConditionResult {
        guard let value else { return ConditionResult(holds: false, detail: "\(leaf) has no value") }
        let shown = LeafValue.text(value) ?? "?"
        let holds: Bool
        switch expected {
        case .bool(let want):
            guard let have = LeafValue.flag(value) else { return ConditionResult(holds: false, detail: "\(leaf) is \(shown)") }
            holds = op == .notEqual ? have != want : have == want
        case .number(let want):
            guard let have = LeafValue.number(value) else { return ConditionResult(holds: false, detail: "\(leaf) is \(shown)") }
            switch op {
            case .equal: holds = have == want
            case .notEqual: holds = have != want
            case .less: holds = have < want
            case .lessOrEqual: holds = have <= want
            case .greater: holds = have > want
            case .greaterOrEqual: holds = have >= want
            case .contains: holds = false
            }
        case .string(let want):
            let have = shown
            switch op {
            case .equal: holds = matches(have, want) || (LeafValue.number(value).map { $0 == Double(want) } ?? false)
            case .notEqual: holds = !matches(have, want)
            case .contains:
                holds = (LeafValue.items(value, leaf: leaf) ?? [have]).contains { $0.localizedCaseInsensitiveContains(want) }
            case .less, .lessOrEqual, .greater, .greaterOrEqual:
                if let a = LeafValue.number(value), let b = Double(want) {
                    holds = op == .less ? a < b : op == .lessOrEqual ? a <= b : op == .greater ? a > b : a >= b
                } else {
                    holds = false
                }
            }
        }
        return ConditionResult(holds: holds, detail: "\(leaf) is \(shown)")
    }

    private static func matches(_ have: String, _ want: String) -> Bool {
        have.caseInsensitiveCompare(want) == .orderedSame
    }

    /// The condition in words, as the editor and trust sheet show it.
    static func words(_ condition: Condition) -> String {
        switch condition {
        case .leaf(let leaf, let op, let value):
            let title = MetricTaxonomy.leaf(MetricID(leaf)) != nil ? leaf : leaf
            return "\(title) \(op.words) \(value.text)"
        case .timeBetween(let from, let to): return "time is between \(from) and \(to)"
        case .weekdays(let days): return "day is \(Schedule.weekdayNames(days.sorted()))"
        case .notRunWithin(let minutes): return "this rule has not run in the last \(minutes) minutes"
        }
    }
}

/// `{trigger.value}`, `{battery.percent}`, `{wifi.ssid}`, `{date}`, `{time}`: any leaf by ID,
/// formatted with its unit (10B.3). An unknown name is left as written so the mistake is visible.
struct TemplateResolver {
    var triggerValue: String
    /// Formatted leaf text by ID, nil when the leaf has no value.
    var leafText: (MetricID) -> String?
    var now: Date
    var calendar: Calendar = .autoupdatingCurrent

    func resolve(_ text: String) -> String {
        guard text.contains("{") else { return text }
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            out += rest[rest.startIndex..<open]
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "}") else {
                out += rest[open...]
                return out
            }
            let name = String(rest[afterOpen..<close])
            out += value(of: name) ?? "{\(name)}"
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return out
    }

    func resolve(_ params: [String: VerbValue]) -> [String: VerbValue] {
        params.mapValues { value in
            if case .text(let s) = value { return .text(resolve(s)) }
            return value
        }
    }

    private func value(of name: String) -> String? {
        switch name {
        case "trigger.value": return triggerValue
        case "date": return Self.format(now, "yyyy-MM-dd", calendar)
        case "time": return Self.format(now, "HH:mm", calendar)
        default: return leafText(MetricID(name))
        }
    }

    private static func format(_ date: Date, _ pattern: String, _ calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone   // a formatter does not take the zone from its calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        return f.string(from: date)
    }
}
