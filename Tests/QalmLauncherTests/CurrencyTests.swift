import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

/// Tuesday 1 Dec 2026, 10:00 UTC.
private let fixedNow = Date(timeIntervalSince1970: 1_796_119_200)

let ecbFixture = """
<?xml version="1.0" encoding="UTF-8"?>
<gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
\t<gesmes:subject>Reference rates</gesmes:subject>
\t<gesmes:Sender>
\t\t<gesmes:name>European Central Bank</gesmes:name>
\t</gesmes:Sender>
\t<Cube>
\t\t<Cube time='2026-11-30'>
\t\t\t<Cube currency='USD' rate='1.0833'/>
\t\t\t<Cube currency='JPY' rate='162.12'/>
\t\t\t<Cube currency='GBP' rate='0.8312'/>
\t\t\t<Cube currency='INR' rate='91.47'/>
\t\t\t<Cube currency='CHF' rate='0.9402'/>
\t\t</Cube>
\t</Cube>
</gesmes:Envelope>
"""

/// Counts requests; never touches the network.
final class FakeRateFetcher: CurrencyRateFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let data: Data?

    init(data: Data?) { self.data = data }

    var count: Int { lock.withLock { calls } }

    func fetch() async throws -> Data {
        lock.withLock { calls += 1 }
        guard let data else { throw URLError(.notConnectedToInternet) }
        return data
    }
}

struct CurrencyParserTests {
    @Test(arguments: [
        ("100 usd in eur", 100.0, "USD", "EUR"),
        ("100 USD to EUR", 100, "USD", "EUR"),
        ("$100 in eur", 100, "USD", "EUR"),
        ("100$ in eur", 100, "USD", "EUR"),
        ("£20 to dollars", 20, "GBP", "USD"),
        ("1,000 yen in usd", 1000, "JPY", "USD"),
        ("2.5 euros to rupees", 2.5, "EUR", "INR"),
        ("50 swiss francs in eur", 50, "CHF", "EUR"),
        ("100usd in eur", 100, "USD", "EUR"),
    ])
    func parses(text: String, amount: Double, from: String, to: String) {
        #expect(CurrencyParser.parse(text) == CurrencyQuery(amount: amount, from: from, to: to), "\(text)")
    }

    @Test(arguments: ["100 usd", "100 usd in usd", "100 xyz in eur", "12 km in mi", "usd in eur", "-5 usd in eur",
                      "100 usd in", "$100 usd in eur", "10 pounds in kg", "safari", ""])
    func rejects(text: String) {
        #expect(CurrencyParser.parse(text) == nil, "\(text)")
    }

    @Test func decimalCommaFollowsTheLocale() {
        let de = Locale(identifier: "de_DE"), us = Locale(identifier: "en_US")
        #expect(CurrencyParser.parse("1,50 eur in usd", locale: de) == CurrencyQuery(amount: 1.5, from: "EUR", to: "USD"))
        #expect(CurrencyParser.parse("1.000,50 € in usd", locale: de) == CurrencyQuery(amount: 1000.5, from: "EUR", to: "USD"))
        #expect(CurrencyParser.parse("€1.000,50 in usd", locale: de) == CurrencyQuery(amount: 1000.5, from: "EUR", to: "USD"))
        #expect(CurrencyParser.parse("1,000 yen in usd", locale: us) == CurrencyQuery(amount: 1000, from: "JPY", to: "USD"))
        #expect(CurrencyParser.parse("1,50 eur in usd", locale: us) == nil)   // not 150
        #expect(CurrencyAnswers.format(92.3077, code: "EUR", locale: de) == "92,31 EUR")
        #expect(CurrencyAnswers.format(92.3077, code: "EUR", locale: us) == "92.31 EUR")
    }

    @Test func catalogCoversTheECBList() {
        #expect(CurrencyCatalog.names.count == 31)
        #expect(CurrencyCatalog.code(for: "€") == "EUR")
        #expect(CurrencyCatalog.name(of: "USD") == "US dollars")
    }
}

struct ECBRatesTests {
    @Test func parsesTheDailyXML() throws {
        let rates = try #require(ECBRatesParser.parse(Data(ecbFixture.utf8), fetchedAt: fixedNow))
        #expect(rates.date == "2026-11-30")
        #expect(rates.rates["USD"] == 1.0833)
        #expect(rates.rates.count == 5)
        #expect(rates.shortDate == "30 Nov")
        #expect(rates.fetchedAt == fixedNow)
        #expect(ECBRatesParser.parse(Data("<html>nope</html>".utf8), fetchedAt: fixedNow) == nil)
        #expect(ECBRatesParser.parse(Data("not xml".utf8), fetchedAt: fixedNow) == nil)
    }

    @Test func converts() throws {
        let rates = try #require(ECBRatesParser.parse(Data(ecbFixture.utf8), fetchedAt: fixedNow))
        let card = try #require(CurrencyAnswers.card(for: CurrencyQuery(amount: 100, from: "USD", to: "EUR"),
                                                     rates: rates, offline: false, pinned: ["USD", "EUR", "GBP", "INR", "JPY"]))
        #expect(card.leftValue == "100.00 USD")
        #expect(card.leftCaption == "US dollars")
        #expect(card.rightValue == "92.31 EUR")
        #expect(card.rightCaption == "Euros")
        #expect(card.footnotes == ["ECB reference rate, 30 Nov", "1 USD = 0.9231 EUR"])
        #expect(card.alternates.map(\.label) == ["British pounds", "Indian rupees", "Japanese yen"])
        #expect(card.alternates.last?.value == "14965 JPY")
        #expect(rates.convert(1, from: "EUR", to: "EUR") == 1)
        #expect(rates.convert(1, from: "USD", to: "SEK") == nil)
    }

    @Test func stalenessIsTwelveHours() {
        let rates = CurrencyRates(date: "2026-11-30", rates: ["USD": 1], fetchedAt: fixedNow)
        #expect(CurrencyRateStore.isStale(nil, now: fixedNow))
        #expect(!CurrencyRateStore.isStale(rates, now: fixedNow.addingTimeInterval(11 * 3600)))
        #expect(CurrencyRateStore.isStale(rates, now: fixedNow.addingTimeInterval(12 * 3600 + 1)))
    }
}

@MainActor struct CurrencyProviderTests {
    @MainActor private struct Rig {
        let dir: URL
        let settings = FakeSettings()
        let fetcher: FakeRateFetcher
        let store: CurrencyRateStore
        let provider: CurrencyProvider
        let pasteboard = privatePasteboardName()

        init(data: Data?, enabled: Bool = true, cached: CurrencyRates? = nil, now: @escaping @MainActor () -> Date = { fixedNow }) throws {
            dir = try makeTempDirectory()
            fetcher = FakeRateFetcher(data: data)
            let file = dir.appendingPathComponent("currency-rates.json")
            if let cached { try JSONEncoder().encode(cached).write(to: file) }
            store = CurrencyRateStore(fileURL: file, fetcher: fetcher, now: now)
            settings.set(.launcherCurrencyEnabled, enabled)
            provider = CurrencyProvider(settings: settings, store: store, pasteboardGuard: PasteboardGuard(),
                                        pasteboardName: pasteboard, debounce: .milliseconds(1))
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: dir)
            NSPasteboard(name: pasteboard).releaseGlobally()
        }
    }

    @Test func offByDefaultOffersToTurnOnAndMakesNoRequest() async throws {
        let rig = try Rig(data: Data(ecbFixture.utf8), enabled: false)
        defer { rig.cleanUp() }
        #expect(FakeSettings().get(.launcherCurrencyEnabled) == false)
        #expect(FakeSettings().get(.launcherCurrencyPinned) == ["USD", "EUR", "GBP", "INR", "JPY"])
        let snapshots = await collect(rig.provider, "100 usd in eur")
        #expect(snapshots.count == 1)
        let row = try #require(snapshots.first?.first)
        #expect(row.title == "Turn on currency conversion")
        #expect(row.subtitle == "Fetches daily reference rates from the European Central Bank when you convert")
        #expect(rig.fetcher.count == 0)
        #expect(rig.store.fetchCount == 0)
        let outcome = await row.action(command("100 usd in eur"))
        #expect(replacement(outcome) == "100 usd in eur")
        #expect(rig.settings.get(.launcherCurrencyEnabled))
        #expect(rig.fetcher.count == 0)   // turning it on fetches nothing by itself
        #expect(await collect(rig.provider, "12 km in mi").isEmpty)
    }

    @Test func fetchesOnceThenAnswersFromTheCache() async throws {
        let rig = try Rig(data: Data(ecbFixture.utf8))
        defer { rig.cleanUp() }
        let snapshots = await collect(rig.provider, "100 usd in eur")
        let item = try #require(snapshots.last?.first)
        #expect(item.preview?.answer?.rightValue == "92.31 EUR")
        #expect(item.status == "ECB reference rate, 30 Nov")
        #expect(rig.fetcher.count == 1)
        #expect(FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("currency-rates.json").path))
        // Fresh now: one synchronous snapshot, no second request.
        let again = await collect(rig.provider, "50 eur to gbp")
        #expect(again.count == 1)
        #expect(again[0][0].preview?.answer?.rightValue == "41.56 GBP")
        #expect(rig.fetcher.count == 1)
        #expect(isDismiss(await again[0][0].action(command("50 eur to gbp"))))
        #expect(NSPasteboard(name: rig.pasteboard).string(forType: .string) == "41.56 GBP")
        // A code the table lacks answers nothing.
        #expect(await collect(rig.provider, "100 usd in sek").isEmpty)
    }

    @Test func offlineFallsBackToTheCachedTable() async throws {
        let old = CurrencyRates(date: "2026-11-28", rates: ["USD": 1.0833, "GBP": 0.8312], fetchedAt: fixedNow.addingTimeInterval(-2 * 86_400))
        let rig = try Rig(data: nil, cached: old)
        defer { rig.cleanUp() }
        let snapshots = await collect(rig.provider, "100 usd in eur")
        #expect(snapshots.count == 2)
        #expect(snapshots[0][0].preview?.answer?.footnotes.first == "ECB reference rate, 28 Nov")
        #expect(snapshots[1][0].preview?.answer?.footnotes.first == "Rates from 28 Nov (offline)")
        #expect(snapshots[1][0].status == "Rates from 28 Nov (offline)")
        #expect(rig.fetcher.count == 1)
        // Typing on does not retry at once.
        let next = await collect(rig.provider, "200 usd in eur")
        #expect(next.count == 1)
        #expect(next[0][0].preview?.answer?.footnotes.first == "Rates from 28 Nov (offline)")
        #expect(rig.fetcher.count == 1)
    }

    @Test func noCacheAndNoNetworkSaysSo() async throws {
        let rig = try Rig(data: nil)
        defer { rig.cleanUp() }
        let snapshots = await collect(rig.provider, "100 usd in eur")
        #expect(snapshots.last?.first?.title == "Currency rates are not available")
        #expect(snapshots.last?.first?.resolvedGroup == .commands)
        #expect(rig.fetcher.count == 1)
    }

    @Test func staleCacheRefreshesAfterTwelveHours() async throws {
        var clock = fixedNow
        let rig = try Rig(data: Data(ecbFixture.utf8), now: { clock })
        defer { rig.cleanUp() }
        _ = await collect(rig.provider, "100 usd in eur")
        #expect(rig.fetcher.count == 1)
        clock += 11 * 3600
        _ = await collect(rig.provider, "100 usd in eur")
        #expect(rig.fetcher.count == 1)
        clock += 2 * 3600
        _ = await collect(rig.provider, "100 usd in eur")
        #expect(rig.fetcher.count == 2)
    }

    @Test func pinnedCurrenciesParse() {
        #expect(CommandBarSettingsSection.parsePinned("usd eur, gbp,usd") == .success(["USD", "EUR", "GBP"]))
        #expect(CommandBarSettingsSection.parsePinned("usd, xyz") == .failure(.init(message: "Not a supported currency: xyz")))
        #expect(CommandBarSettingsSection.parsePinned("") == .success([]))
    }
}
