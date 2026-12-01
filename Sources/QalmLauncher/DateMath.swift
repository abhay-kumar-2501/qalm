import AppKit
import QalmCore

// Date maths (design spec 3.6): `days until 25 dec`, `days since 2026-01-01`,
// `today + 3 weeks`, `dec 25 2027 - 10 days`, `weekday 25 dec`, `week number`.

/// A date as typed, resolved against "today" later (the year of `25 dec` depends on the form).
enum DateRef: Equatable, Sendable {
    case today, tomorrow, yesterday
    case day(day: Int, month: Int, year: Int?)
}

enum DateMathQuery: Equatable, Sendable {
    enum Unit: String, Sendable { case day, week, month, year }

    case daysUntil(DateRef)
    case daysSince(DateRef)
    case offset(DateRef, amount: Int, unit: Unit)
    case weekday(DateRef)
    case weekNumber(DateRef)
}

enum DateMathParser {
    static let maxLength = 64

    static let months: [String: Int] = {
        let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                     "october", "november", "december"]
        var table: [String: Int] = [:]
        for (index, name) in names.enumerated() {
            table[name] = index + 1
            table[String(name.prefix(3))] = index + 1
        }
        table["sept"] = 9
        return table
    }()

    /// The whole query parsed, or nil.
    static func parse(_ text: String) -> DateMathQuery? {
        guard text.utf8.count <= maxLength else { return nil }
        let tokens = tokenize(text)
        guard let first = tokens.first else { return nil }
        switch first {
        case "days" where tokens.count >= 3:
            guard let date = parseDate(tokens[2...]) else { return nil }
            switch tokens[1] {
            case "until", "till", "to": return .daysUntil(date)
            case "since", "from": return .daysSince(date)
            default: return nil
            }
        case "weekday":
            var rest = tokens.dropFirst()
            if rest.first == "of" { rest = rest.dropFirst() }
            return parseDate(rest).map { .weekday($0) }
        case "week" where tokens.count >= 2 && tokens[1] == "number":
            var rest = tokens.dropFirst(2)
            if rest.first == "of" { rest = rest.dropFirst() }
            if rest.isEmpty { return .weekNumber(.today) }
            return parseDate(rest).map { .weekNumber($0) }
        default:
            break
        }
        // <date> (+|-) <n> <unit>
        guard tokens.count >= 4, let sign = tokens.firstIndex(where: { $0 == "+" || $0 == "-" }),
              sign > 0, tokens.count - sign == 3,
              let amount = Int(tokens[sign + 1]), amount <= 100_000,
              let unit = parseUnit(tokens[sign + 2]),
              let date = parseDate(tokens[..<sign]) else { return nil }
        return .offset(date, amount: tokens[sign] == "-" ? -amount : amount, unit: unit)
    }

    /// Lowercased words with `+` and `-` as words of their own (a `-` inside an ISO date stays).
    static func tokenize(_ text: String) -> [String] {
        var spaced = ""
        var previous: Character = " "
        for ch in text.lowercased() {
            if ch == "+" || (ch == "-" && !(previous.isASCII && previous.isNumber)) {
                spaced += " \(ch) "
            } else if ch == "," || ch == "?" {
                spaced += " "
            } else {
                spaced.append(ch)
            }
            previous = ch
        }
        // "2027-12-25 -3 days": a trailing "-3" glued to nothing numeric is handled above; a
        // "-" right after a digit that is followed by a space is still a minus.
        return spaced.split(whereSeparator: { $0.isWhitespace }).flatMap { word -> [String] in
            if word.hasSuffix("-"), word.count > 1 { return [String(word.dropLast()), "-"] }
            return [String(word)]
        }
    }

    static func parseUnit(_ word: String) -> DateMathQuery.Unit? {
        switch word {
        case "d", "day", "days": .day
        case "w", "wk", "wks", "week", "weeks": .week
        case "mo", "month", "months": .month
        case "y", "yr", "yrs", "year", "years": .year
        default: nil
        }
    }

    /// `today`, `tomorrow`, `yesterday`, `25 dec`, `dec 25`, `25th december 2027`,
    /// `dec 25 2027`, `2027-12-25`.
    static func parseDate(_ tokens: ArraySlice<String>) -> DateRef? {
        let words = Array(tokens)
        switch words.count {
        case 1:
            switch words[0] {
            case "today", "now": return .today
            case "tomorrow": return .tomorrow
            case "yesterday": return .yesterday
            default: return parseISO(words[0])
            }
        case 2, 3:
            var year: Int?
            if words.count == 3 {
                guard words[2].count == 4, let y = Int(words[2]), y >= 1000 else { return nil }
                year = y
            }
            if let day = dayNumber(words[0]), let month = months[words[1]] { return valid(day, month, year) }
            if let month = months[words[0]], let day = dayNumber(words[1]) { return valid(day, month, year) }
            return nil
        default:
            return nil
        }
    }

    static func parseISO(_ word: String) -> DateRef? {
        let parts = word.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count <= 2, parts[2].count <= 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        return valid(day, month, year)
    }

    static func dayNumber(_ word: String) -> Int? {
        var digits = Substring(word)
        for suffix in ["st", "nd", "rd", "th"] where digits.hasSuffix(suffix) {
            digits = digits.dropLast(2)
            break
        }
        guard (1...2).contains(digits.count), let day = Int(digits), (1...31).contains(day) else { return nil }
        return day
    }

    /// The date when it exists (31 Feb does not; 29 Feb is checked against the year later).
    static func valid(_ day: Int, _ month: Int, _ year: Int?) -> DateRef? {
        guard (1...12).contains(month) else { return nil }
        let maxDay = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        guard (1...maxDay).contains(day) else { return nil }
        if let year {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            guard DateComponents(calendar: calendar, year: year, month: month, day: day).isValidDate else { return nil }
        }
        return .day(day: day, month: month, year: year)
    }
}

struct DateMathAnswer: Sendable, Equatable {
    var card: AnswerCard
    var title: String
    var subtitle: String
}

enum DateMathAnswers {
    enum Lean { case future, past, none }

    static func answer(for query: DateMathQuery, now: Date, calendar: Calendar) -> DateMathAnswer? {
        let today = calendar.startOfDay(for: now)
        switch query {
        case .daysUntil(let ref), .daysSince(let ref):
            let until: Bool = if case .daysUntil = query { true } else { false }
            guard let target = resolve(ref, today: today, calendar: calendar, lean: until ? .future : .past),
                  let days = calendar.dateComponents([.day], from: until ? today : target, to: until ? target : today).day
            else { return nil }
            var footnotes = ["Today is \(longDate(today, calendar))"]
            if abs(days) >= 7 { footnotes.insert(weeksText(days), at: 0) }
            let card = AnswerCard(
                leftValue: mediumDate(target, calendar), leftCaption: weekdayLong(target, calendar),
                rightValue: daysText(days), rightCaption: until ? "Until then" : "Since then",
                footnotes: footnotes, alternates: alternates(target, calendar, extra: abs(days) >= 7 ? [CommandFact("Weeks", weeksText(days))] : []))
            return DateMathAnswer(card: card, title: daysText(days),
                                  subtitle: "Days \(until ? "until" : "since") \(mediumDate(target, calendar))")
        case .offset(let ref, let amount, let unit):
            guard let base = resolve(ref, today: today, calendar: calendar, lean: .none),
                  let result = calendar.date(byAdding: component(unit), value: amount, to: base) else { return nil }
            let change = "\(amount < 0 ? "-" : "+") \(abs(amount)) \(unit.rawValue)\(abs(amount) == 1 ? "" : "s")"
            let card = AnswerCard(
                leftValue: "\(mediumDate(base, calendar)) \(change)", leftCaption: weekdayLong(base, calendar),
                rightValue: mediumDate(result, calendar), rightCaption: weekdayLong(result, calendar),
                footnotes: [inDaysText(result, from: today, calendar)], alternates: alternates(result, calendar))
            return DateMathAnswer(card: card, title: mediumDate(result, calendar),
                                  subtitle: "\(mediumDate(base, calendar)) \(change) · \(weekdayLong(result, calendar))")
        case .weekday(let ref):
            guard let date = resolve(ref, today: today, calendar: calendar, lean: .none) else { return nil }
            let card = AnswerCard(
                leftValue: mediumDate(date, calendar), leftCaption: "Date",
                rightValue: weekdayLong(date, calendar), rightCaption: "Week \(isoWeek(date, calendar))",
                footnotes: [inDaysText(date, from: today, calendar)], alternates: alternates(date, calendar))
            return DateMathAnswer(card: card, title: weekdayLong(date, calendar), subtitle: "Weekday of \(mediumDate(date, calendar))")
        case .weekNumber(let ref):
            guard let date = resolve(ref, today: today, calendar: calendar, lean: .none) else { return nil }
            let week = "Week \(isoWeek(date, calendar))"
            let card = AnswerCard(
                leftValue: mediumDate(date, calendar), leftCaption: weekdayLong(date, calendar),
                rightValue: week, rightCaption: "ISO 8601 week",
                footnotes: ["Weeks start on Monday"], alternates: alternates(date, calendar))
            return DateMathAnswer(card: card, title: week, subtitle: "Week number of \(mediumDate(date, calendar))")
        }
    }

    /// A date without a year is this year's, moved a year on (`lean: .future`, days until) or
    /// back (`.past`, days since) when that is the wrong side of today.
    static func resolve(_ ref: DateRef, today: Date, calendar: Calendar, lean: Lean) -> Date? {
        switch ref {
        case .today: return today
        case .tomorrow: return calendar.date(byAdding: .day, value: 1, to: today)
        case .yesterday: return calendar.date(byAdding: .day, value: -1, to: today)
        case .day(let day, let month, let year?):
            return date(year, month, day, calendar)
        case .day(let day, let month, nil):
            let thisYear = calendar.component(.year, from: today)
            // 29 Feb without a year: the next (or previous) leap year that has it.
            for step in 0..<8 {
                let year = lean == .past ? thisYear - step : thisYear + step
                guard let candidate = date(year, month, day, calendar) else { continue }
                if lean == .future && candidate < today { continue }
                if lean == .past && candidate > today { continue }
                return candidate
            }
            return nil
        }
    }

    static func date(_ year: Int, _ month: Int, _ day: Int, _ calendar: Calendar) -> Date? {
        let parts = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: year, month: month, day: day)
        guard parts.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: parts)
    }

    static func component(_ unit: DateMathQuery.Unit) -> Calendar.Component {
        switch unit {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }

    static func alternates(_ date: Date, _ calendar: Calendar, extra: [CommandFact] = []) -> [CommandFact] {
        [CommandFact("ISO date", isoDate(date, calendar)),
         CommandFact("Weekday", weekdayLong(date, calendar)),
         CommandFact("Week number", "\(isoWeek(date, calendar))")] + extra
    }

    /// "25 Dec 2026".
    static func mediumDate(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.day ?? 1) \(DateText.monthShort[((parts.month ?? 1) - 1) % 12]) \(parts.year ?? 0)"
    }

    /// "Tue 1 Dec 2026".
    static func longDate(_ date: Date, _ calendar: Calendar) -> String {
        "\(DateText.weekdayShort[(calendar.component(.weekday, from: date) - 1) % 7]) \(mediumDate(date, calendar))"
    }

    static func weekdayLong(_ date: Date, _ calendar: Calendar) -> String {
        DateText.weekdayLong[(calendar.component(.weekday, from: date) - 1) % 7]
    }

    static func isoDate(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 1, parts.day ?? 1)
    }

    static func isoWeek(_ date: Date, _ calendar: Calendar) -> Int {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        return iso.component(.weekOfYear, from: date)
    }

    static func daysText(_ days: Int) -> String { abs(days) == 1 ? "\(days) day" : "\(days) days" }

    /// "3 weeks 3 days".
    static func weeksText(_ days: Int) -> String {
        let sign = days < 0 ? "-" : ""
        let weeks = abs(days) / 7, rest = abs(days) % 7
        var text = "\(sign)\(weeks) week\(weeks == 1 ? "" : "s")"
        if rest > 0 { text += " \(rest) day\(rest == 1 ? "" : "s")" }
        return text
    }

    /// "In 21 days", "Today", "5 days ago".
    static func inDaysText(_ date: Date, from today: Date, _ calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        default: return days > 0 ? "In \(days) days" : "\(-days) days ago"
        }
    }
}

// MARK: Provider

@MainActor final class DateMathProvider: CommandProvider {
    let id = "launcher.dates"
    let feature = FeatureID.launcher
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let paster: ResultPaster?
    private let now: @MainActor () -> Date
    private let calendar: @MainActor () -> Calendar

    init(pasteboardGuard: PasteboardGuard, pasteboardName: NSPasteboard.Name = .general, paster: ResultPaster? = nil,
         now: @escaping @MainActor () -> Date = { Date() },
         calendar: @escaping @MainActor () -> Calendar = { DateMathProvider.gregorian() }) {
        self.pasteboardGuard = pasteboardGuard
        self.pasteboardName = pasteboardName
        self.paster = paster
        self.now = now
        self.calendar = calendar
    }

    /// Gregorian in the Mac's time zone (the user's calendar may not be Gregorian).
    nonisolated static func gregorian() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for text: String) -> [CommandItem] {
        guard !isReservedPrefixQuery(text), let query = DateMathParser.parse(text),
              let answer = DateMathAnswers.answer(for: query, now: now(), calendar: calendar()) else { return [] }
        let copy = answer.card.rightValue
        let pasteboardGuard = pasteboardGuard, pasteboardName = pasteboardName
        var secondary: [(title: String, action: CommandAction)] = []
        var info: [CommandActionInfo] = []
        if let paster {
            secondary.append(paster.secondary(copy))
            info.append(ResultPaster.info)
        }
        return [CommandItem(
            id: "\(id):result", title: answer.title, subtitle: answer.subtitle, icon: .symbol("calendar"),
            score: 0.99,
            action: { _ in Actions.copy(copy, guard: pasteboardGuard, to: pasteboardName); return .dismiss },
            secondary: secondary, preview: .answer(answer.card), secondaryInfo: info)]
    }
}
