import AppKit
import QalmCore

// Currency conversion (design spec 3.11): opt-in, the only network use of the command bar.
// `100 usd in eur`, `£20 to dollars`. Rates are the European Central Bank's daily reference
// rates, fetched at most every 12 hours and only while a currency query is typed. Settings:
// `launcher.currency.enabled`, `launcher.currency.pinned` (LauncherSettings.swift).

/// What the user asked: an amount and two ISO 4217 codes.
struct CurrencyQuery: Equatable, Sendable {
    var amount: Double
    var from: String
    var to: String
}

/// The currencies the ECB publishes (plus EUR), with names and symbols for parsing and captions.
enum CurrencyCatalog {
    /// Code → caption (plural, sentence case).
    static let names: [String: String] = [
        "EUR": "Euros", "USD": "US dollars", "JPY": "Japanese yen", "BGN": "Bulgarian lev", "CZK": "Czech koruna",
        "DKK": "Danish kroner", "GBP": "British pounds", "HUF": "Hungarian forint", "PLN": "Polish zloty",
        "RON": "Romanian lei", "SEK": "Swedish kronor", "CHF": "Swiss francs", "ISK": "Icelandic krónur",
        "NOK": "Norwegian kroner", "TRY": "Turkish lira", "AUD": "Australian dollars", "BRL": "Brazilian reais",
        "CAD": "Canadian dollars", "CNY": "Chinese yuan", "HKD": "Hong Kong dollars", "IDR": "Indonesian rupiah",
        "ILS": "Israeli shekels", "INR": "Indian rupees", "KRW": "South Korean won", "MXN": "Mexican pesos",
        "MYR": "Malaysian ringgit", "NZD": "New Zealand dollars", "PHP": "Philippine pesos", "SGD": "Singapore dollars",
        "THB": "Thai baht", "ZAR": "South African rand",
    ]

    /// Lowercased words and symbols → code. Ambiguous names pick the most common currency.
    static let aliases: [String: String] = {
        var table: [String: String] = [:]
        for (code, name) in names {
            table[code.lowercased()] = code
            // "us dollars", "swiss francs", and the singular "swiss franc".
            let lower = name.lowercased()
            table[lower] = code
            if lower.hasSuffix("s") { table[String(lower.dropLast())] = code }
        }
        let words: [String: String] = [
            "euro": "EUR", "euros": "EUR", "€": "EUR",
            "dollar": "USD", "dollars": "USD", "$": "USD", "us$": "USD", "bucks": "USD",
            "pound": "GBP", "pounds": "GBP", "quid": "GBP", "sterling": "GBP", "£": "GBP",
            "yen": "JPY", "¥": "JPY",
            "rupee": "INR", "rupees": "INR", "₹": "INR",
            "franc": "CHF", "francs": "CHF",
            "yuan": "CNY", "rmb": "CNY", "renminbi": "CNY",
            "won": "KRW", "₩": "KRW",
            "real": "BRL", "reais": "BRL", "r$": "BRL",
            "rand": "ZAR",
            "peso": "MXN", "pesos": "MXN",
            "zloty": "PLN", "złoty": "PLN", "zł": "PLN",
            "forint": "HUF", "lira": "TRY", "₺": "TRY",
            "ringgit": "MYR", "baht": "THB", "฿": "THB", "rupiah": "IDR",
            "shekel": "ILS", "shekels": "ILS", "₪": "ILS", "₱": "PHP",
            "krona": "SEK", "kronor": "SEK", "krone": "NOK", "kroner": "NOK",
            "a$": "AUD", "c$": "CAD", "hk$": "HKD", "s$": "SGD", "nz$": "NZD",
            "aussie dollars": "AUD", "canadian dollars": "CAD",
        ]
        table.merge(words) { _, new in new }
        return table
    }()

    static let prefixSymbols = ["us$", "a$", "c$", "hk$", "s$", "nz$", "r$", "$", "€", "£", "¥", "₹", "₩", "₺", "₪", "₱", "฿"]

    static func code(for word: String) -> String? { aliases[word.lowercased()] }

    static func name(of code: String) -> String { names[code] ?? code }
}

enum CurrencyParser {
    static let maxLength = 64

    /// `<number> <code|name|symbol> (in|to) <code|name|symbol>`; a symbol may also lead the
    /// number (`$100 in eur`). Codes come from the ECB list here; the provider then requires
    /// them in the rate table.
    static func parse(_ text: String, locale: Locale = .autoupdatingCurrent) -> CurrencyQuery? {
        guard text.utf8.count <= maxLength else { return nil }
        var rest = text.trimmingCharacters(in: .whitespaces).lowercased()
        var leadingCode: String?
        for symbol in CurrencyCatalog.prefixSymbols where rest.hasPrefix(symbol) {
            leadingCode = CurrencyCatalog.code(for: symbol)
            rest = String(rest.dropFirst(symbol.count))
            break
        }
        guard let (amount, afterNumber) = UnitConverter.leadingNumber(rest, locale: locale), amount.isFinite, amount >= 0 else { return nil }
        // "100usd" and "100 usd" both work: split a glued symbol or code off the number.
        let words = afterNumber.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let separator = words.firstIndex(where: { $0 == "in" || $0 == "to" }), separator < words.count - 1 else {
            return nil
        }
        let fromText = words[..<separator].joined(separator: " ")
        let toText = words[(separator + 1)...].joined(separator: " ")
        let from: String
        if let leadingCode {
            guard fromText.isEmpty else { return nil }
            from = leadingCode
        } else {
            guard !fromText.isEmpty, let code = CurrencyCatalog.code(for: fromText) else { return nil }
            from = code
        }
        guard let to = CurrencyCatalog.code(for: toText), to != from else { return nil }
        return CurrencyQuery(amount: amount, from: from, to: to)
    }
}

/// One ECB publication: units of each currency per euro.
struct CurrencyRates: Codable, Equatable, Sendable {
    /// Publication date, `yyyy-MM-dd`.
    var date: String
    var rates: [String: Double]
    /// When this Mac fetched it (staleness is measured from here).
    var fetchedAt: Date

    /// `amount` of `from` in `to`; nil when either code is not in the table.
    func convert(_ amount: Double, from: String, to: String) -> Double? {
        guard let a = rate(from), let b = rate(to), a > 0 else { return nil }
        return amount / a * b
    }

    func rate(_ code: String) -> Double? { code == "EUR" ? 1 : rates[code] }

    func has(_ code: String) -> Bool { rate(code) != nil }

    /// "30 Nov".
    var shortDate: String {
        let parts = date.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]), (1...12).contains(month) else { return date }
        return "\(day) \(DateText.monthShort[month - 1])"
    }
}

/// Parses `eurofxref-daily.xml`: `<Cube time='2026-11-30'>` holding `<Cube currency='USD' rate='1.05'/>`.
final class ECBRatesParser: NSObject, XMLParserDelegate {
    private var date: String?
    private var rates: [String: Double] = [:]

    static func parse(_ data: Data, fetchedAt: Date) -> CurrencyRates? {
        let delegate = ECBRatesParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), let date = delegate.date, !delegate.rates.isEmpty else { return nil }
        return CurrencyRates(date: date, rates: delegate.rates, fetchedAt: fetchedAt)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        guard elementName == "Cube" else { return }
        if let time = attributes["time"], date == nil { date = time }
        if let currency = attributes["currency"], currency.count == 3,
           let text = attributes["rate"], let rate = Double(text), rate > 0, rate.isFinite {
            rates[currency.uppercased()] = rate
        }
    }
}

/// Gets the ECB XML. Tests inject a fake; nothing else in the launcher touches the network.
protocol CurrencyRateFetching: Sendable {
    func fetch() async throws -> Data
}

/// One GET to the ECB: ephemeral session (no cookies, no cache), 4 s timeout, a generic user agent.
struct ECBRateFetcher: CurrencyRateFetching {
    static let url = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!

    func fetch() async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 4
        configuration.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: Self.url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// The cached table (`currency-rates.json`) and the 12-hour refresh rule.
@MainActor final class CurrencyRateStore {
    nonisolated static let maxAge: TimeInterval = 12 * 3600
    /// After a failed fetch, typing does not retry for this long.
    static let retryDelay: TimeInterval = 600

    private let fileURL: URL
    private let fetcher: any CurrencyRateFetching
    private let now: @MainActor () -> Date
    private var cached: CurrencyRates?
    private var loaded = false
    private var inFlight: Task<CurrencyRates?, Never>?
    private(set) var lastFailure: Date?
    /// Requests made, for tests and diagnostics.
    private(set) var fetchCount = 0

    init(fileURL: URL, fetcher: any CurrencyRateFetching, now: @escaping @MainActor () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.fetcher = fetcher
        self.now = now
    }

    /// The table on disk (read once).
    var current: CurrencyRates? {
        if !loaded {
            loaded = true
            if let data = try? Data(contentsOf: fileURL) {
                cached = try? JSONDecoder().decode(CurrencyRates.self, from: data)
            }
        }
        return cached
    }

    nonisolated static func isStale(_ rates: CurrencyRates?, now: Date) -> Bool {
        guard let rates else { return true }
        return now.timeIntervalSince(rates.fetchedAt) > maxAge
    }

    /// True when a query now would fetch (stale and not inside the retry delay).
    var needsRefresh: Bool {
        guard Self.isStale(current, now: now()) else { return false }
        if let lastFailure, now().timeIntervalSince(lastFailure) < Self.retryDelay { return false }
        return true
    }

    /// Stale and the last fetch failed: answers carry the "(offline)" footnote.
    var isOffline: Bool { Self.isStale(current, now: now()) && lastFailure != nil }

    /// Fetches once (concurrent callers share the request) and saves. nil when it failed.
    func refresh() async -> CurrencyRates? {
        if let inFlight { return await inFlight.value }
        let fetcher = fetcher
        fetchCount += 1
        let started = now()
        let task = Task { @MainActor [weak self] () -> CurrencyRates? in
            guard let data = try? await fetcher.fetch(), let rates = ECBRatesParser.parse(data, fetchedAt: started) else {
                self?.lastFailure = started
                return nil
            }
            self?.save(rates)
            return rates
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    private func save(_ rates: CurrencyRates) {
        cached = rates
        loaded = true
        lastFailure = nil
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(rates).write(to: fileURL, options: .atomic)
        } catch {
            // The in-memory table still serves this session.
        }
    }

    /// Forgets the in-memory copy (feature stopped).
    func drop() {
        cached = nil
        loaded = false
    }
}

enum CurrencyAnswers {
    /// "92.31 EUR" ("92,31 EUR" in Germany). Two decimals, none for currencies without minor units in practice.
    static func format(_ amount: Double, code: String, locale: Locale = .autoupdatingCurrent) -> String {
        let whole: Set<String> = ["JPY", "KRW", "HUF", "ISK", "IDR"]
        let decimals = whole.contains(code) && abs(amount) >= 1 ? 0 : (abs(amount) < 0.01 && amount != 0 ? 4 : 2)
        return LocaleNumber.localize(String(format: "%.\(decimals)f", amount), locale: locale) + " \(code)"
    }

    static func card(for query: CurrencyQuery, rates: CurrencyRates, offline: Bool, pinned: [String],
                     locale: Locale = .autoupdatingCurrent) -> AnswerCard? {
        guard let result = rates.convert(query.amount, from: query.from, to: query.to),
              let unit = rates.convert(1, from: query.from, to: query.to) else { return nil }
        let source = offline ? "Rates from \(rates.shortDate) (offline)" : "ECB reference rate, \(rates.shortDate)"
        var alternates: [CommandFact] = []
        for code in pinned where code != query.from && code != query.to {
            guard let value = rates.convert(query.amount, from: query.from, to: code) else { continue }
            alternates.append(CommandFact(CurrencyCatalog.name(of: code), format(value, code: code, locale: locale)))
        }
        return AnswerCard(
            leftValue: format(query.amount, code: query.from, locale: locale), leftCaption: CurrencyCatalog.name(of: query.from),
            rightValue: format(result, code: query.to, locale: locale), rightCaption: CurrencyCatalog.name(of: query.to),
            footnotes: [source, "1 \(query.from) = \(rateText(unit, locale: locale)) \(query.to)"],
            alternates: alternates)
    }

    /// Four significant digits for the unit rate: 0.9231, 83.47, 157.2.
    static func rateText(_ rate: Double, locale: Locale = .autoupdatingCurrent) -> String { UnitConverter.format(rate, locale: locale) }

    static func status(rates: CurrencyRates, offline: Bool) -> String {
        offline ? "Rates from \(rates.shortDate) (offline)" : "ECB reference rate, \(rates.shortDate)"
    }
}

// MARK: Provider

@MainActor final class CurrencyProvider: CommandProvider {
    let id = "launcher.currency"
    let feature = FeatureID.launcher
    static let optInTitle = "Turn on currency conversion"
    static let optInSubtitle = "Fetches daily reference rates from the European Central Bank when you convert"

    private let settings: any SettingsStoring
    private let store: CurrencyRateStore
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let paster: ResultPaster?
    private let debounce: Duration
    private let locale: Locale

    init(settings: any SettingsStoring, store: CurrencyRateStore, pasteboardGuard: PasteboardGuard,
         pasteboardName: NSPasteboard.Name = .general, paster: ResultPaster? = nil,
         debounce: Duration = .milliseconds(250), locale: Locale = .autoupdatingCurrent) {
        self.settings = settings
        self.store = store
        self.pasteboardGuard = pasteboardGuard
        self.pasteboardName = pasteboardName
        self.paster = paster
        self.debounce = debounce
        self.locale = locale
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text
        guard !isReservedPrefixQuery(text), let parsed = CurrencyParser.parse(text, locale: locale) else { return singleSnapshot([]) }
        guard settings.get(.launcherCurrencyEnabled) else { return singleSnapshot([optInItem(text)]) }
        let cached = store.current
        if !store.needsRefresh {
            // Fresh, or a failed fetch moments ago: answer from the table without asking again.
            guard let cached else { return singleSnapshot([unavailableItem()]) }
            return singleSnapshot(items(parsed, rates: cached, offline: store.isOffline))
        }
        return producedStream { [self] continuation in
            if let cached { continuation.yield(items(parsed, rates: cached, offline: false)) }
            // Wait for typing to settle before the one request.
            do { try await Task.sleep(for: debounce) } catch { return }
            let fresh = await store.refresh()
            guard !Task.isCancelled else { return }
            if let fresh {
                continuation.yield(items(parsed, rates: fresh, offline: false))
            } else if let cached {
                continuation.yield(items(parsed, rates: cached, offline: true))
            } else {
                continuation.yield([unavailableItem()])
            }
        }
    }

    /// The answer row for a table; a code missing from the table gives nothing.
    func items(_ query: CurrencyQuery, rates: CurrencyRates, offline: Bool) -> [CommandItem] {
        guard rates.has(query.from), rates.has(query.to),
              let card = CurrencyAnswers.card(for: query, rates: rates, offline: offline,
                                              pinned: settings.get(.launcherCurrencyPinned), locale: locale) else { return [] }
        let copy = card.rightValue
        let pasteboardGuard = pasteboardGuard, pasteboardName = pasteboardName
        var secondary: [(title: String, action: CommandAction)] = []
        var info: [CommandActionInfo] = []
        if let paster {
            secondary.append(paster.secondary(copy))
            info.append(ResultPaster.info)
        }
        return [CommandItem(
            id: "\(id):result", title: copy, subtitle: "\(card.leftValue) = \(copy)", icon: .symbol("dollarsign.arrow.circlepath"),
            score: 0.99,
            action: { _ in Actions.copy(copy, guard: pasteboardGuard, to: pasteboardName); return .dismiss },
            secondary: secondary, preview: .answer(card),
            status: CurrencyAnswers.status(rates: rates, offline: offline), secondaryInfo: info)]
    }

    /// With the setting off: one row that turns it on and asks again. Nothing is fetched.
    func optInItem(_ text: String) -> CommandItem {
        let settings = settings
        return CommandItem(
            id: "\(id):enable", title: Self.optInTitle, subtitle: Self.optInSubtitle,
            icon: .symbol("dollarsign.circle"), score: 0.99,
            action: { _ in
                settings.set(.launcherCurrencyEnabled, true)
                return .replaceQuery(text)
            },
            group: .commands,
            status: "Your query is not sent")
    }

    func unavailableItem() -> CommandItem {
        CommandItem(id: "\(id):unavailable", title: "Currency rates are not available",
                    subtitle: "No saved rates, and the European Central Bank could not be reached",
                    icon: .symbol("wifi.slash"), score: 0.99, action: { _ in .keepOpen }, group: .commands)
    }
}
