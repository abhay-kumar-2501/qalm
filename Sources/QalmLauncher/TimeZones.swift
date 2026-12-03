import AppKit
import QalmCore

// Time zones (design spec 3.6): `time in tokyo`, `london time`, `3pm tokyo`,
// `3pm tokyo in london`, `9:30 am in india`. Pure parser and card builder; the provider only
// wires them to the bar.

/// A named place and its zone.
struct TimePlace: Sendable, Equatable, Hashable {
    let name: String
    let identifier: String

    var zone: TimeZone { TimeZone(identifier: identifier) ?? .gmt }
}

/// Every place name the parser knows, lowercased: city components of the system's zone
/// identifiers, zone abbreviations and a small alias table. Built once, lazily, by the
/// provider (about 0.6 ms); never on a keystroke that cannot be a time query.
final class TimePlaceIndex: Sendable {
    private let places: [String: [TimePlace]]
    /// Most words in any key; bounds the place spans the parser tries.
    let maxWords: Int

    init(identifiers: [String] = TimeZone.knownTimeZoneIdentifiers,
         abbreviations: [String: String] = TimeZone.abbreviationDictionary) {
        var map: [String: [TimePlace]] = [:]
        let known = Set(identifiers)
        func add(_ key: String, _ place: TimePlace) {
            let key = Self.normalize(key)
            guard !key.isEmpty, !(map[key]?.contains(place) ?? false) else { return }
            map[key, default: []].append(place)
        }
        for identifier in identifiers where !identifier.hasPrefix("Etc/") && identifier.contains("/") {
            let city = Self.cityName(identifier)
            add(city, TimePlace(name: city, identifier: identifier))
        }
        for zone in ["UTC", "GMT"] { add(zone, TimePlace(name: zone, identifier: zone)) }
        for (abbreviation, identifier) in abbreviations where map[Self.normalize(abbreviation)] == nil {
            let name = identifier.contains("/") ? Self.cityName(identifier) : identifier
            add(abbreviation, TimePlace(name: name, identifier: identifier))
        }
        for (alias, targets) in Self.aliases {
            for target in targets {
                // The first identifier this system can use (Asia/Kolkata works though only the
                // older Asia/Calcutta is listed as known).
                guard let identifier = target.identifiers.first(where: { known.contains($0) || TimeZone(identifier: $0) != nil })
                else { continue }
                add(alias, TimePlace(name: target.name, identifier: identifier))
            }
        }
        places = map
        maxWords = map.keys.map { $0.split(separator: " ").count }.max() ?? 1
    }

    /// Places for a name, in table order. Empty when unknown.
    func lookup(_ name: String) -> [TimePlace] { places[Self.normalize(name)] ?? [] }

    var count: Int { places.count }

    /// "America/Argentina/Buenos_Aires" → "Buenos Aires".
    static func cityName(_ identifier: String) -> String {
        let last = identifier.split(separator: "/").last.map(String.init) ?? identifier
        return last.replacingOccurrences(of: "_", with: " ")
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: ".", with: "")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    struct AliasTarget: Sendable {
        let name: String
        let identifiers: [String]
        init(_ name: String, _ identifiers: String...) {
            self.name = name
            self.identifiers = identifiers
        }
    }

    /// Nicknames, regions and countries. A country with several zones lists its main ones
    /// (the parser shows up to three).
    static let aliases: [String: [AliasTarget]] = {
        let la = AliasTarget("Los Angeles", "America/Los_Angeles")
        let ny = AliasTarget("New York", "America/New_York")
        let chicago = AliasTarget("Chicago", "America/Chicago")
        let london = AliasTarget("London", "Europe/London")
        let india = AliasTarget("India", "Asia/Kolkata", "Asia/Calcutta")
        var table: [String: [AliasTarget]] = [
            "sf": [AliasTarget("San Francisco", "America/Los_Angeles")],
            "san francisco": [AliasTarget("San Francisco", "America/Los_Angeles")],
            "bay area": [AliasTarget("Bay Area", "America/Los_Angeles")],
            "silicon valley": [AliasTarget("Silicon Valley", "America/Los_Angeles")],
            "la": [la], "seattle": [AliasTarget("Seattle", "America/Los_Angeles")],
            "san diego": [AliasTarget("San Diego", "America/Los_Angeles")],
            "nyc": [ny], "ny": [ny], "new york city": [ny],
            "dc": [AliasTarget("Washington", "America/New_York")],
            "washington": [AliasTarget("Washington", "America/New_York")],
            "boston": [AliasTarget("Boston", "America/New_York")],
            "miami": [AliasTarget("Miami", "America/New_York")],
            "atlanta": [AliasTarget("Atlanta", "America/New_York")],
            "dallas": [AliasTarget("Dallas", "America/Chicago")],
            "houston": [AliasTarget("Houston", "America/Chicago")],
            "austin": [AliasTarget("Austin", "America/Chicago")],
            "uk": [london], "england": [london], "britain": [london], "united kingdom": [london],
            "india": [india], "delhi": [AliasTarget("Delhi", "Asia/Kolkata", "Asia/Calcutta")],
            "new delhi": [AliasTarget("New Delhi", "Asia/Kolkata", "Asia/Calcutta")],
            "mumbai": [AliasTarget("Mumbai", "Asia/Kolkata", "Asia/Calcutta")],
            "kolkata": [AliasTarget("Kolkata", "Asia/Kolkata", "Asia/Calcutta")],
            "bangalore": [AliasTarget("Bangalore", "Asia/Kolkata", "Asia/Calcutta")],
            "bengaluru": [AliasTarget("Bengaluru", "Asia/Kolkata", "Asia/Calcutta")],
            "japan": [AliasTarget("Japan", "Asia/Tokyo")], "osaka": [AliasTarget("Osaka", "Asia/Tokyo")],
            "china": [AliasTarget("China", "Asia/Shanghai")], "beijing": [AliasTarget("Beijing", "Asia/Shanghai")],
            "germany": [AliasTarget("Germany", "Europe/Berlin")], "munich": [AliasTarget("Munich", "Europe/Berlin")],
            "france": [AliasTarget("France", "Europe/Paris")], "italy": [AliasTarget("Italy", "Europe/Rome")],
            "spain": [AliasTarget("Spain", "Europe/Madrid")],
            "netherlands": [AliasTarget("Netherlands", "Europe/Amsterdam")],
            "ireland": [AliasTarget("Ireland", "Europe/Dublin")],
            "korea": [AliasTarget("Korea", "Asia/Seoul")], "south korea": [AliasTarget("South Korea", "Asia/Seoul")],
            "uae": [AliasTarget("UAE", "Asia/Dubai")],
            "israel": [AliasTarget("Israel", "Asia/Jerusalem")], "tel aviv": [AliasTarget("Tel Aviv", "Asia/Jerusalem")],
            "egypt": [AliasTarget("Egypt", "Africa/Cairo")], "nigeria": [AliasTarget("Nigeria", "Africa/Lagos")],
            "kenya": [AliasTarget("Kenya", "Africa/Nairobi")],
            "south africa": [AliasTarget("South Africa", "Africa/Johannesburg")],
            "sweden": [AliasTarget("Sweden", "Europe/Stockholm")], "norway": [AliasTarget("Norway", "Europe/Oslo")],
            "denmark": [AliasTarget("Denmark", "Europe/Copenhagen")], "finland": [AliasTarget("Finland", "Europe/Helsinki")],
            "poland": [AliasTarget("Poland", "Europe/Warsaw")], "switzerland": [AliasTarget("Switzerland", "Europe/Zurich")],
            "austria": [AliasTarget("Austria", "Europe/Vienna")], "belgium": [AliasTarget("Belgium", "Europe/Brussels")],
            "portugal": [AliasTarget("Portugal", "Europe/Lisbon")], "greece": [AliasTarget("Greece", "Europe/Athens")],
            "turkey": [AliasTarget("Turkey", "Europe/Istanbul")], "ukraine": [AliasTarget("Ukraine", "Europe/Kyiv", "Europe/Kiev")],
            "thailand": [AliasTarget("Thailand", "Asia/Bangkok")],
            "vietnam": [AliasTarget("Vietnam", "Asia/Ho_Chi_Minh", "Asia/Saigon")],
            "philippines": [AliasTarget("Philippines", "Asia/Manila")], "pakistan": [AliasTarget("Pakistan", "Asia/Karachi")],
            "bangladesh": [AliasTarget("Bangladesh", "Asia/Dhaka")],
            "nepal": [AliasTarget("Nepal", "Asia/Kathmandu", "Asia/Katmandu")],
            "taiwan": [AliasTarget("Taiwan", "Asia/Taipei")],
            "argentina": [AliasTarget("Argentina", "America/Argentina/Buenos_Aires")],
            "peru": [AliasTarget("Peru", "America/Lima")], "colombia": [AliasTarget("Colombia", "America/Bogota")],
            "new zealand": [AliasTarget("New Zealand", "Pacific/Auckland")], "nz": [AliasTarget("New Zealand", "Pacific/Auckland")],
        ]
        let usa = [ny, chicago, AliasTarget("Denver", "America/Denver"), la]
        for key in ["usa", "us", "united states"] { table[key] = usa }
        table["canada"] = [AliasTarget("Toronto", "America/Toronto"), AliasTarget("Vancouver", "America/Vancouver"),
                           AliasTarget("Edmonton", "America/Edmonton"), AliasTarget("Halifax", "America/Halifax")]
        table["australia"] = [AliasTarget("Sydney", "Australia/Sydney"), AliasTarget("Brisbane", "Australia/Brisbane"),
                              AliasTarget("Adelaide", "Australia/Adelaide"), AliasTarget("Perth", "Australia/Perth")]
        table["brazil"] = [AliasTarget("São Paulo", "America/Sao_Paulo"), AliasTarget("Manaus", "America/Manaus")]
        table["mexico"] = [AliasTarget("Mexico City", "America/Mexico_City"), AliasTarget("Tijuana", "America/Tijuana")]
        table["russia"] = [AliasTarget("Moscow", "Europe/Moscow"), AliasTarget("Yekaterinburg", "Asia/Yekaterinburg"),
                           AliasTarget("Vladivostok", "Asia/Vladivostok")]
        return table
    }()
}

/// What the user asked for. `from`/`to` nil mean the Mac's own time zone.
struct TimeZoneQuery: Equatable, Sendable {
    enum Time: Equatable, Sendable {
        case now
        case clock(hour: Int, minute: Int)
    }

    var time: Time
    var from: [TimePlace]?
    var to: [TimePlace]?
}

/// One finished answer: the card, the text Return copies and the row text.
struct TimeZoneAnswer: Sendable, Equatable {
    var key: String
    var card: AnswerCard
    var title: String
    var subtitle: String
    var copyText: String { card.rightValue }
}

enum TimeZoneParser {
    static let maxLength = 64
    static let maxPlaceOptions = 3

    /// The whole query parsed, or nil. Grammar (spec 3.6): `time in <place>`, `<place> time`,
    /// `<time> <place>`, `<time> <place> (in|to) <place>`, `<time> in <place>`.
    static func parse(_ text: String, index: TimePlaceIndex) -> TimeZoneQuery? {
        guard text.utf8.count <= maxLength else { return nil }
        let tokens = tokenize(text)
        guard tokens.count >= 2, couldBeTimeQuery(tokens) else { return nil }
        func place(_ span: ArraySlice<String>) -> [TimePlace]? {
            guard !span.isEmpty, span.count <= index.maxWords else { return nil }
            let found = index.lookup(span.joined(separator: " "))
            return found.isEmpty ? nil : found
        }
        if tokens[0] == "time", tokens[1] == "in", let to = place(tokens[2...]) {
            return TimeZoneQuery(time: .now, from: nil, to: to)
        }
        if tokens.last == "time", let to = place(tokens[..<(tokens.count - 1)]) {
            return TimeZoneQuery(time: .now, from: nil, to: to)
        }
        guard let (time, used) = parseTime(tokens) else { return nil }
        let rest = tokens[used...]
        guard !rest.isEmpty else { return nil }
        if rest.first == "in", let to = place(rest.dropFirst()) {
            return TimeZoneQuery(time: time, from: nil, to: to)
        }
        for split in rest.indices.dropFirst() where (rest[split] == "in" || rest[split] == "to") && split < rest.endIndex - 1 {
            if let from = place(rest[rest.startIndex..<split]), let to = place(rest[(split + 1)...]) {
                return TimeZoneQuery(time: time, from: from, to: to)
            }
        }
        if let from = place(rest) { return TimeZoneQuery(time: time, from: from, to: nil) }
        return nil
    }

    /// Lowercased words; commas and a trailing question mark dropped, "3 p.m." → "3 pm".
    static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "?", with: " ")
            .replacingOccurrences(of: "a.m.", with: "am")
            .replacingOccurrences(of: "p.m.", with: "pm")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    /// Cheap reject before any table work: a time query starts with a time or mentions "time".
    static func couldBeTimeQuery(_ tokens: [String]) -> Bool {
        if tokens.first == "time" || tokens.last == "time" { return true }
        guard let first = tokens.first?.first else { return false }
        if first.isASCII && first.isNumber { return parseTime(tokens) != nil }   // "12 km in mi" is not
        return ["now", "noon", "midday", "midnight"].contains(tokens[0])
    }

    /// A time at the start: `now`, `noon`, `midnight`, `3pm`, `3 pm`, `3:30pm`, `3:30 pm`,
    /// `15:30`. A bare hour without am/pm is not a time. Returns the tokens it used.
    static func parseTime(_ tokens: [String]) -> (TimeZoneQuery.Time, Int)? {
        guard let first = tokens.first else { return nil }
        switch first {
        case "now": return (.now, 1)
        case "noon", "midday": return (.clock(hour: 12, minute: 0), 1)
        case "midnight": return (.clock(hour: 0, minute: 0), 1)
        default: break
        }
        var body = Substring(first)
        var meridiem: String?
        for suffix in ["am", "pm", "a", "p"] where body.hasSuffix(suffix) {
            meridiem = String(suffix.prefix(1))
            body = body.dropLast(suffix.count)
            break
        }
        var used = 1
        if meridiem == nil, tokens.count > 1, ["am", "pm"].contains(tokens[1]) {
            meridiem = String(tokens[1].prefix(1))
            used = 2
        }
        let pieces = body.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count <= 2, let hourText = pieces.first, (1...2).contains(hourText.count),
              hourText.allSatisfy({ $0.isASCII && $0.isNumber }), let hour = Int(hourText) else { return nil }
        var minute = 0
        if pieces.count == 2 {
            guard pieces[1].count == 2, pieces[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let m = Int(pieces[1]), m < 60 else { return nil }
            minute = m
        }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            let base = hour % 12
            return (.clock(hour: meridiem == "p" ? base + 12 : base, minute: minute), used)
        }
        // 24-hour times need the colon, so "3 tokyo" is not a time.
        guard pieces.count == 2, hour < 24 else { return nil }
        return (.clock(hour: hour, minute: minute), used)
    }
}

enum TimeZoneAnswers {
    /// Cards for a parsed query: one per place combination, at most three.
    static func answers(for query: TimeZoneQuery, now: Date, local: TimeZone, locale: Locale = .autoupdatingCurrent) -> [TimeZoneAnswer] {
        let localPlace = TimePlace(name: localName(local), identifier: local.identifier)
        let froms = query.from ?? [localPlace]
        let tos = query.to ?? [localPlace]
        var result: [TimeZoneAnswer] = []
        for from in froms {
            for to in tos where result.count < TimeZoneParser.maxPlaceOptions {
                result.append(answer(time: query.time, from: from, to: to, now: now, locale: locale))
            }
        }
        return result
    }

    static func answer(time: TimeZoneQuery.Time, from: TimePlace, to: TimePlace, now: Date,
                       locale: Locale = .autoupdatingCurrent) -> TimeZoneAnswer {
        let fromZone = from.zone, toZone = to.zone
        let instant = self.instant(time, in: fromZone, now: now)
        let left = clock(instant, in: fromZone, locale: locale), right = clock(instant, in: toZone, locale: locale)
        // The other clock style as an alternate: 24-hour for 12-hour regions and the reverse.
        let otherClock = uses24HourClock(locale)
            ? CommandFact("12-hour", clock(instant, in: toZone))
            : CommandFact("24-hour", clock24(instant, in: toZone))
        let fromAbbreviation = abbreviation(fromZone, at: instant)
        let toAbbreviation = abbreviation(toZone, at: instant)
        let offset = dayOffsetText(dayDifference(instant, from: fromZone, to: toZone))
        let card = AnswerCard(
            leftValue: left, leftCaption: "\(from.name) · \(fromAbbreviation)",
            rightValue: right, rightCaption: "\(to.name) · \(toAbbreviation) · \(offset)",
            footnotes: ["\(from.name) \(utcOffset(fromZone, at: instant))", "\(to.name) \(utcOffset(toZone, at: instant))"],
            alternates: [
                otherClock,
                CommandFact("ISO 8601", iso8601(instant, in: toZone)),
                CommandFact("Both times", "\(weekday(instant, in: fromZone)) \(left) \(fromAbbreviation) / \(right) \(toAbbreviation)"),
            ])
        return TimeZoneAnswer(key: "\(from.identifier)>\(to.identifier)", card: card,
                              title: "\(right) \(to.name)", subtitle: "\(left) \(from.name) · \(offset)")
    }

    /// The moment meant: now, or today's date in `zone` at the given clock time.
    static func instant(_ time: TimeZoneQuery.Time, in zone: TimeZone, now: Date) -> Date {
        guard case .clock(let hour, let minute) = time else { return now }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        return calendar.date(from: parts) ?? now
    }

    /// Calendar days from the date in `from` to the date in `to` at the same instant (−1…1).
    static func dayDifference(_ instant: Date, from: TimeZone, to: TimeZone) -> Int {
        func dayNumber(_ zone: TimeZone) -> Int {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let parts = calendar.dateComponents([.year, .month, .day], from: instant)
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = .gmt
            let date = utc.date(from: parts) ?? instant
            return Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
        }
        return dayNumber(to) - dayNumber(from)
    }

    static func dayOffsetText(_ days: Int) -> String {
        switch days {
        case 0: "same day"
        case 1: "tomorrow"
        case -1: "yesterday"
        default: days > 0 ? "+\(days) days" : "\(days) days"
        }
    }

    /// "3:00 pm", or "15:00" where `locale` uses a 24-hour clock.
    static func clock(_ date: Date, in zone: TimeZone, locale: Locale) -> String {
        uses24HourClock(locale) ? clock24(date, in: zone) : clock(date, in: zone)
    }

    /// Whether `locale` writes times on a 24-hour clock (Germany, the UK, also a Mac set to 24-hour time).
    static func uses24HourClock(_ locale: Locale) -> Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "h a"
        return pattern.contains("H") || pattern.contains("k")
    }

    /// "3:00 pm".
    static func clock(_ date: Date, in zone: TimeZone) -> String {
        let (hour, minute) = hourMinute(date, in: zone)
        let h12 = hour % 12 == 0 ? 12 : hour % 12
        return "\(h12):\(minute < 10 ? "0" : "")\(minute) \(hour < 12 ? "am" : "pm")"
    }

    /// "15:00".
    static func clock24(_ date: Date, in zone: TimeZone) -> String {
        let (hour, minute) = hourMinute(date, in: zone)
        return String(format: "%02d:%02d", hour, minute)
    }

    static func hourMinute(_ date: Date, in zone: TimeZone) -> (Int, Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0, parts.minute ?? 0)
    }

    static func weekday(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return DateText.weekdayShort[(calendar.component(.weekday, from: date) - 1) % 7]
    }

    static func iso8601(_ date: Date, in zone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// "UTC+9", "UTC+5:30", "UTC-8", "UTC+0".
    static func utcOffset(_ zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let minutes = abs(seconds) / 60
        let text = minutes % 60 == 0 ? "\(minutes / 60)" : String(format: "%d:%02d", minutes / 60, minutes % 60)
        return "UTC\(sign)\(text)"
    }

    /// The Mac's own zone by city ("London"), or "Local" for zones without one.
    static func localName(_ zone: TimeZone) -> String {
        zone.identifier.contains("/") ? TimePlaceIndex.cityName(zone.identifier) : "Local"
    }

    /// Daylight-time names in `TimeZone.abbreviationDictionary`.
    static let daylightAbbreviations: Set<String> = ["ADT", "AKDT", "BRST", "BST", "CDT", "CEST", "CLST", "EDT", "EEST",
                                                     "MDT", "MSD", "NDT", "NZDT", "PDT", "WEST"]
    /// Common names the system dictionary lacks: (standard, daylight).
    static let extraAbbreviations: [String: (String, String)] = [
        "Australia/Sydney": ("AEST", "AEDT"), "Australia/Melbourne": ("AEST", "AEDT"), "Australia/Brisbane": ("AEST", "AEST"),
        "Australia/Adelaide": ("ACST", "ACDT"), "Australia/Perth": ("AWST", "AWST"), "Asia/Shanghai": ("CST", "CST"),
        "Asia/Taipei": ("CST", "CST"), "Asia/Jerusalem": ("IST", "IDT"), "Africa/Johannesburg": ("SAST", "SAST"),
        "Europe/Berlin": ("CET", "CEST"), "Europe/Rome": ("CET", "CEST"), "Europe/Madrid": ("CET", "CEST"),
        "Europe/Amsterdam": ("CET", "CEST"), "Europe/Zurich": ("CET", "CEST"), "Europe/Vienna": ("CET", "CEST"),
        "Europe/Stockholm": ("CET", "CEST"), "Europe/Oslo": ("CET", "CEST"), "Europe/Copenhagen": ("CET", "CEST"),
        "Europe/Brussels": ("CET", "CEST"), "Europe/Warsaw": ("CET", "CEST"), "Europe/Prague": ("CET", "CEST"),
        "Europe/Dublin": ("GMT", "IST"), "Europe/Helsinki": ("EET", "EEST"), "Europe/Kyiv": ("EET", "EEST"),
        "Europe/Kiev": ("EET", "EEST"), "America/Toronto": ("EST", "EDT"), "America/Vancouver": ("PST", "PDT"),
        "America/Edmonton": ("MST", "MDT"), "America/Mexico_City": ("CST", "CST"),
    ]

    /// Abbreviation dictionary keys by zone, under the dictionary's identifier and the one the
    /// system resolves it to (Asia/Kolkata and Asia/Calcutta are the same zone). Sorted.
    static let abbreviationsByZone: [String: [String]] = {
        var table: [String: [String]] = [:]
        for (abbreviation, identifier) in TimeZone.abbreviationDictionary {
            var keys: Set<String> = [identifier]
            if let resolved = TimeZone(identifier: identifier)?.identifier { keys.insert(resolved) }
            for key in keys { table[key, default: []].append(abbreviation) }
        }
        // Older names of the same zones.
        for (legacy, current) in ["Asia/Calcutta": "Asia/Kolkata", "Asia/Katmandu": "Asia/Kathmandu",
                                  "Asia/Saigon": "Asia/Ho_Chi_Minh", "Europe/Kiev": "Europe/Kyiv"] {
            if let names = table[current] ?? table[legacy] { table[legacy] = names; table[current] = names }
        }
        return table.mapValues { $0.sorted() }
    }()

    /// "JST", "GMT", "PDT". The system often says "GMT+9"; the abbreviation dictionary and a
    /// short table fill in the usual name, else the system text stays.
    static func abbreviation(_ zone: TimeZone, at date: Date) -> String {
        let system = zone.abbreviation(for: date) ?? ""
        let isDaylight = zone.isDaylightSavingTime(for: date)
        if !system.isEmpty, !system.contains("+"), !system.contains("-"), system != "GMT" || zone.secondsFromGMT(for: date) == 0 {
            return system
        }
        if let (standard, daylight) = extraAbbreviations[zone.identifier] { return isDaylight ? daylight : standard }
        let names = abbreviationsByZone[zone.identifier] ?? []
        if let match = names.first(where: { daylightAbbreviations.contains($0) == isDaylight }) { return match }
        if zone.secondsFromGMT(for: date) == 0 { return "GMT" }
        return system.isEmpty ? utcOffset(zone, at: date) : system
    }
}

// MARK: Provider

@MainActor final class TimeZonesProvider: CommandProvider {
    let id = "launcher.timezones"
    let feature = FeatureID.launcher
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let paster: ResultPaster?
    private let now: @MainActor () -> Date
    private let localZone: @MainActor () -> TimeZone
    private let locale: Locale
    private var index: TimePlaceIndex?

    init(pasteboardGuard: PasteboardGuard, pasteboardName: NSPasteboard.Name = .general, paster: ResultPaster? = nil,
         now: @escaping @MainActor () -> Date = { Date() },
         localZone: @escaping @MainActor () -> TimeZone = { TimeZone.current },
         index: TimePlaceIndex? = nil, locale: Locale = .autoupdatingCurrent) {
        self.pasteboardGuard = pasteboardGuard
        self.pasteboardName = pasteboardName
        self.paster = paster
        self.now = now
        self.localZone = localZone
        self.locale = locale
        self.index = index
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for text: String) -> [CommandItem] {
        let tokens = TimeZoneParser.tokenize(text)
        guard tokens.count >= 2, text.utf8.count <= TimeZoneParser.maxLength,
              TimeZoneParser.couldBeTimeQuery(tokens) else { return [] }
        let index = placeIndex()
        guard let query = TimeZoneParser.parse(text, index: index) else { return [] }
        let answers = TimeZoneAnswers.answers(for: query, now: now(), local: localZone(), locale: locale)
        let pasteboardGuard = pasteboardGuard, pasteboardName = pasteboardName
        return answers.enumerated().map { offset, answer in
            let copy = answer.copyText
            var secondary: [(title: String, action: CommandAction)] = []
            var info: [CommandActionInfo] = []
            if let paster {
                secondary.append(paster.secondary(copy))
                info.append(ResultPaster.info)
            }
            return CommandItem(
                id: "\(id):\(answer.key)", title: answer.title, subtitle: answer.subtitle, icon: .symbol("globe"),
                score: 0.99 - 0.001 * Double(offset),
                action: { _ in Actions.copy(copy, guard: pasteboardGuard, to: pasteboardName); return .dismiss },
                secondary: secondary, preview: .answer(answer.card), secondaryInfo: info)
        }
    }

    /// Built on the first query that could be a time query, then kept with the provider.
    func placeIndex() -> TimePlaceIndex {
        if let index { return index }
        let built = TimePlaceIndex()
        index = built
        return built
    }

    var isIndexBuilt: Bool { index != nil }

    /// Drops the place table (feature stopped).
    func drop() { index = nil }
}
