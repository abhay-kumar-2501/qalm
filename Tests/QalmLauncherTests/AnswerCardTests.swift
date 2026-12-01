import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

private let enUS = Locale(identifier: "en_US")
/// Tuesday 1 Dec 2026, 10:00 UTC.
private let fixedNow = Date(timeIntervalSince1970: 1_796_119_200)

struct AnswerCardBuilderTests {
    @Test func unitsCard() throws {
        let conversion = try #require(UnitConverter.convert("12 km in mi"))
        let card = AnswerCards.units(conversion, locale: enUS)
        #expect(card.leftValue == "12 km")
        #expect(card.leftCaption == "Kilometers")
        #expect(card.rightValue == "7.456 mi")
        #expect(card.rightCaption == "Miles")
        #expect(card.footnotes == ["1 mi = 1.609 km"])
        #expect(card.alternates.count == 6)
        #expect(card.alternates.first == CommandFact("Meters", "12000 m"))
        #expect(!card.alternates.contains { $0.value.hasSuffix(" km") || $0.value.hasSuffix(" mi") })
    }

    @Test func unitCaptionsFallBackToAliases() throws {
        let conversion = try #require(UnitConverter.convert("3 days in hours"))
        let card = AnswerCards.units(conversion, locale: enUS)
        #expect(card.leftCaption == "Days")
        #expect(card.rightCaption == "Hours")
        #expect(card.rightValue == "72 h")
        let temperature = AnswerCards.units(try #require(UnitConverter.convert("70 F to C")), locale: enUS)
        #expect(temperature.leftCaption == "Degrees Fahrenheit")
        #expect(temperature.footnotes == ["1 °C = 33.8 °F"])
    }

    @Test func calculatorCard() {
        let card = AnswerCards.calculator(expression: "2^10 + sqrt(16)", value: 1028, ans: nil, locale: enUS)
        #expect(card.leftValue == "2^10 + sqrt(16)")
        #expect(card.leftCaption == "Expression")
        #expect(card.rightValue == "1028")
        #expect(card.rightCaption == "Result")
        #expect(card.footnotes.isEmpty)
        #expect(card.alternates == [
            CommandFact("Hex", "0x404"), CommandFact("Binary", "0b10000000100"), CommandFact("Scientific", "1.028e3"),
            CommandFact("Spelled out", "one thousand twenty-eight"), CommandFact("With separators", "1,028"),
        ])
    }

    @Test func ansFootnoteOnlyWhenUsed() {
        #expect(AnswerCards.calculator(expression: "ans * 2", value: 10, ans: 5, locale: enUS).footnotes == ["ans = 5"])
        #expect(AnswerCards.calculator(expression: "3 * 2", value: 6, ans: 5, locale: enUS).footnotes.isEmpty)
        #expect(AnswerCards.usesAns("ANS+1"))
        #expect(!AnswerCards.usesAns("answer"))
    }

    @Test func calculatorAlternates() {
        let small = AnswerCards.calculatorAlternates(255, locale: enUS)
        #expect(small.map(\.label) == ["Hex", "Binary", "Scientific", "Spelled out"])
        #expect(small[0].value == "0xFF")
        #expect(small[1].value == "0b11111111")
        #expect(small[3].value == "two hundred fifty-five")
        #expect(AnswerCards.calculatorAlternates(-10, locale: enUS).first?.value == "-0xA")
        let fraction = AnswerCards.calculatorAlternates(0.5, locale: enUS)
        #expect(!fraction.contains { $0.label == "Hex" })
        #expect(fraction.first == CommandFact("Scientific", "5e-1"))
        let huge = AnswerCards.calculatorAlternates(pow(2, 60), locale: enUS)
        #expect(!huge.contains { $0.label == "Hex" || $0.label == "Spelled out" })
        #expect(huge.contains { $0.label == "With separators" })
        #expect(AnswerCards.calculatorAlternates(pow(2, 53), locale: enUS).first?.value == "0x20000000000000")
        #expect(AnswerCards.calculatorAlternates(1_234_567, locale: enUS).last == CommandFact("With separators", "1,234,567"))
        #expect(AnswerCards.scientific(9.9999999999) == "1e1")
        #expect(AnswerCards.scientific(0) == "0e0")
    }
}

@MainActor struct AnswerProviderTests {
    @Test func twelveKilometresInMilesCopiesTheRightValue() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let settings = FakeSettings()
        let history = CalcHistoryStore(settings: settings)
        let provider = UnitsProvider(pasteboardGuard: PasteboardGuard(), history: history, pasteboardName: name)
        let item = try #require(await collect(provider, "12 km in mi").first?.first)
        #expect(item.title == "7.456 mi")
        #expect(item.subtitle == "12 km = 7.456 mi")
        #expect(item.resolvedGroup == .answers)
        let card = try #require(item.preview?.answer)
        #expect(card.rightValue == "7.456 mi")
        #expect(card.leftValue == "12 km")
        #expect(isDismiss(await item.action(command("12 km in mi"))))
        #expect(NSPasteboard(name: name).string(forType: .string) == "7.456 mi")
        #expect(history.entries.first?.result == "7.456 mi")
    }

    @Test func calculatorCarriesItsCard() async throws {
        let settings = FakeSettings()
        let history = CalcHistoryStore(settings: settings)
        history.record(expression: "2+3", result: "5", value: 5)
        let provider = CalculatorProvider(pasteboardGuard: PasteboardGuard(), history: history)
        let item = try #require(await collect(provider, "ans * 2").first?.first)
        #expect(item.title == "10")
        #expect(item.preview?.answer?.footnotes == ["ans = 5"])
        #expect(item.secondary.isEmpty)   // no paster, no paste action
        let historyRow = try #require(await collect(provider, "=").first?.first)
        #expect(historyRow.resolvedGroup == .commands)
        #expect(historyRow.secondaryInfo.first?.symbol == "pencil")
    }

    @Test func shiftReturnPastesAndRecords() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let keys = MockKeystrokes()
        let host = MockHost()
        keys.hostVisibleAtPost = { host.isVisible }
        let history = CalcHistoryStore(settings: FakeSettings())
        let paster = ResultPaster(keystrokes: keys, pasteboardGuard: PasteboardGuard(), pasteboardName: name, delay: .milliseconds(1))
        let provider = CalculatorProvider(pasteboardGuard: PasteboardGuard(), history: history, pasteboardName: name, paster: paster)
        let item = try #require(await collect(provider, "6*7").first?.first)
        #expect(item.secondary.map(\.title) == ["Paste"])
        #expect(item.secondaryInfo == [CommandActionInfo(symbol: "doc.on.clipboard", shortcut: ["⇧", "↩"])])
        #expect(isDismiss(await item.secondary[0].action(command("6*7", host: host))))
        #expect(keys.posted == [.paste])
        #expect(keys.visibleWhenPosted == [false])
        #expect(NSPasteboard(name: name).string(forType: .string) == "42")
        #expect(history.entries.first?.result == "42")
    }

    @Test func pasteWithoutAccessibilityLeavesTheTextAndSaysSo() async throws {
        let name = privatePasteboardName()
        defer { NSPasteboard(name: name).releaseGlobally() }
        let keys = MockKeystrokes()
        keys.error = KeystrokeError.accessibilityNotGranted
        let activities = FakeActivities()
        let paster = ResultPaster(keystrokes: keys, pasteboardGuard: PasteboardGuard(), pasteboardName: name,
                                  activities: activities, delay: .milliseconds(1))
        await paster.paste("7.456 mi", context: command("12 km in mi"))
        #expect(NSPasteboard(name: name).string(forType: .string) == "7.456 mi")
        #expect(activities.posted.first?.title == "Copied, not pasted")
    }
}

/// Spec 8: a keystroke updates rows within 8 ms on the main actor for synchronous providers.
@MainActor struct AnswerLatencyTests {
    @Test func everyAnswerProviderParsesAndBuildsUnderEightMilliseconds() throws {
        let guardian = PasteboardGuard()
        let history = CalcHistoryStore(settings: FakeSettings())
        let calculator = CalculatorProvider(pasteboardGuard: guardian, history: history)
        let units = UnitsProvider(pasteboardGuard: guardian, history: history)
        let zones = TimeZonesProvider(pasteboardGuard: guardian, now: { fixedNow },
                                      localZone: { TimeZone(identifier: "Europe/London")! })
        let dates = DateMathProvider(pasteboardGuard: guardian, now: { fixedNow })
        let settings = FakeSettings()
        settings.set(.launcherCurrencyEnabled, true)
        let rates = try #require(ECBRatesParser.parse(Data(ecbFixture.utf8), fetchedAt: fixedNow))
        let currency = CurrencyProvider(settings: settings,
                                        store: CurrencyRateStore(fileURL: URL(fileURLWithPath: "/nonexistent/rates.json"),
                                                                 fetcher: FakeRateFetcher(data: nil)),
                                        pasteboardGuard: guardian)
        let cases: [(String, () -> Int)] = [
            ("calculator", { calculator.items(for: "2^10 + sqrt(16) * (3 - 1) / 7").count }),
            ("units", { units.items(for: "12 km in mi").count }),
            ("time zones", { zones.items(for: "3:30 pm tokyo in new york").count }),
            ("time zones (miss)", { zones.items(for: "3pm narnia land").count }),
            ("dates", { dates.items(for: "days until dec 25 2027").count }),
            ("currency", {
                guard let query = CurrencyParser.parse("100 usd in eur") else { return 0 }
                return currency.items(query, rates: rates, offline: false).count
            }),
        ]
        let clock = ContinuousClock()
        for (name, run) in cases {
            for _ in 0..<5 { _ = run() }   // warm-up: lazy tables, formatter caches
            var samples: [Duration] = []
            for _ in 0..<15 {
                let start = clock.now
                _ = run()
                samples.append(clock.now - start)
            }
            let median = samples.sorted()[samples.count / 2]
            #expect(median < .milliseconds(8), "\(name) took \(median)")
        }
        #expect(zones.items(for: "3:30 pm tokyo in new york").count == 1)
    }
}
