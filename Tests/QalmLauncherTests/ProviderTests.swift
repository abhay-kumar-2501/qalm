import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

private let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

private func app(_ name: String, _ path: String? = nil, id: String? = nil) -> AppEntry {
    AppEntry(name: name, path: path ?? "/Applications/\(name).app", bundleID: id ?? "test.\(name)")
}

struct RankingTests {
    private let apps = ["Safari", "Safari Technology Preview", "Software Update", "Photo Booth", "System Settings", "Calendar", "Activity Monitor"]
        .map { app($0) }

    @Test func safRanksSafariFirst() {
        let ranked = Ranking.rankApps(query: "saf", apps: apps.shuffled(), limit: 5)
        #expect(ranked.first?.app.name == "Safari")
        #expect(ranked.map(\.app.name).prefix(2) == ["Safari", "Safari Technology Preview"])
    }

    @Test func appScoresStayInTheirBand() {
        for query in ["s", "saf", "safari", "sf"] {
            for entry in Ranking.rankApps(query: query, apps: apps, limit: 10) {
                #expect(entry.score >= 0.6 && entry.score <= 1.0)
            }
        }
        #expect(Ranking.appScore(query: "safari", name: "Safari") == 1.0)
        #expect(Ranking.appScore(query: "zzz", name: "Safari") == nil)
    }

    @Test func scoreBandsFollowTheSpecificationTable() throws {
        let fuzzy = try #require(FuzzyMatcher.score(query: "saf", candidate: "Safari")).score
        #expect(Ranking.appScore(query: "saf", name: "Safari") == 0.6 + 0.4 * fuzzy)
        #expect(Ranking.commandScore(query: "saf", title: "Safari") == 0.5 + 0.4 * fuzzy)
        #expect(Ranking.fileScore(query: "saf", name: "Safari") == 0.3 + 0.4 * fuzzy)
        #expect(Ranking.exactScore == 1.0)
    }

    @Test func providerBandsOrderAppsSystemFiles() throws {
        let app = try #require(Ranking.appScore(query: "ab", name: "ab"))
        let command = try #require(Ranking.commandScore(query: "ab", title: "ab"))
        let file = try #require(Ranking.fileScore(query: "ab", name: "ab"))
        #expect(Ranking.exactScore >= app && app > command && command > file)
    }

    @Test func fileRankingFiltersAndOrders() {
        let old = Date(timeIntervalSince1970: 1_000), new = Date(timeIntervalSince1970: 2_000)
        let hits = [
            hit("/Users/tester/Documents/budget-2024.xlsx", modified: old),
            hit("/Users/tester/Documents/budget.xlsx", modified: old),
            hit("/Users/tester/Downloads/my budget notes.txt", modified: new),
            hit("/Users/tester/Library/Caches/budget.db", modified: new),
            hit("/Users/tester/.hidden/budget.txt", modified: new),
            hit("/Applications/Budget.app", type: "com.apple.application-bundle", modified: new),
            hit("/Users/tester/Documents/unrelated.txt", modified: new),
        ]
        let ranked = Ranking.rankFiles(query: "budget", hits: hits, home: home, limit: 10)
        #expect(ranked.map(\.hit.displayName) == ["budget.xlsx", "budget-2024.xlsx", "my budget notes.txt"])
        #expect(ranked.allSatisfy { $0.score >= 0.3 && $0.score <= 0.7 })
        #expect(Ranking.rankFiles(query: "budget", hits: hits, home: home, limit: 1).count == 1)
    }

    @Test func tiesBreakByNewestFile() {
        let a = hit("/Users/tester/a/report.txt", modified: Date(timeIntervalSince1970: 1))
        let b = hit("/Users/tester/b/report.txt", modified: Date(timeIntervalSince1970: 9))
        #expect(Ranking.rankFiles(query: "report", hits: [a, b], home: home, limit: 5).map(\.hit.url.path)
                == ["/Users/tester/b/report.txt", "/Users/tester/a/report.txt"])
    }
}

/// The live query is a `FakeLiveFeed`: the tests await its explicit signals (snapshot handled,
/// consumer ended) instead of polling with a deadline, which failed whenever another test held
/// the shared main actor for longer than the deadline. The time limit only bounds a hang.
@MainActor @Suite(.timeLimit(.minutes(2))) struct AppIndexTests {
    @Test func buildsFromSpotlightHits() {
        let index = AppIndex(fileSearch: MockFileSearch(), scopes: [])
        index.apply([
            hit("/System/Applications/Quux.app", name: "Quux"),
            hit("/Applications/Zorp.app", name: "Zorp"),
            hit("/Applications/Zorp.app/Contents/Helpers/Zorp Helper.app", name: "Zorp Helper"),
            hit("/Applications/Notes.txt", name: "Notes"),
            hit("/Users/tester/Applications/Zorp.app", name: "Zorp"),
        ])
        #expect(index.apps.map(\.name).sorted() == ["Quux", "Zorp"])
        #expect(index.apps.first { $0.name == "Zorp" }?.path == "/Applications/Zorp.app")
    }

    @Test func aNewlyInstalledAppAppearsWithoutRestart() async throws {
        let search = MockFileSearch()
        let index = AppIndex(fileSearch: search, scopes: [])
        index.start()
        #expect(search.liveStarted == 1)
        await search.liveFeeds[0].send([hit("/Applications/Safari.app", name: "Safari")])
        #expect(index.apps.count == 1)
        await search.liveFeeds[0].send([hit("/Applications/Safari.app", name: "Safari"),
                                        hit("/Applications/Brand New.app", name: "Brand New")])
        #expect(index.apps.count == 2)
        let provider = AppsProvider(index: index)
        let items = await firstSnapshot(provider, "brand")
        #expect(items.first?.title == "Brand New")
        index.stop()
    }

    @Test func stopEndsTheQuery() async throws {
        let search = MockFileSearch()
        let index = AppIndex(fileSearch: search, scopes: [])
        index.start()
        index.start()   // idempotent
        #expect(search.liveStarted == 1)
        #expect(index.isRunning)
        index.stop()
        #expect(!index.isRunning)
        await search.liveFeeds[0].ended()
        #expect(search.liveRunning == 0)
        #expect(index.apps.isEmpty)
    }

    @Test func fallsBackToTheFoldersWhenSpotlightDeliversNothing() async {
        let search = MockFileSearch()   // its live query never yields
        let index = AppIndex(fileSearch: search, scopes: [URL(fileURLWithPath: "/x")],
                             scanner: { _ in [hit("/Applications/Safari.app", name: "Safari")] },
                             fallbackDelay: .milliseconds(20))
        let changes = index.changes()
        index.start()
        for await _ in changes { break }
        #expect(index.apps.map(\.name) == ["Safari"])
        index.stop()
    }

    @Test func anEmptySpotlightAnswerAlsoFallsBack() async {
        let search = MockFileSearch()
        let index = AppIndex(fileSearch: search, scopes: [URL(fileURLWithPath: "/x")],
                             scanner: { _ in [hit("/Applications/Mail.app", name: "Mail")] },
                             fallbackDelay: .seconds(600))
        let changes = index.changes()
        index.start()
        search.liveFeeds[0].push([])
        for await _ in changes { break }
        #expect(index.apps.map(\.name) == ["Mail"])
        index.stop()
    }

    @Test func spotlightResultsWinOverTheFolderScan() async {
        let search = MockFileSearch()
        let index = AppIndex(fileSearch: search, scopes: [URL(fileURLWithPath: "/x")],
                             scanner: { _ in [hit("/Applications/Folder Only.app", name: "Folder Only")] },
                             fallbackDelay: .milliseconds(30))
        index.start()
        await search.liveFeeds[0].send([hit("/Applications/Safari.app", name: "Safari")])
        try? await Task.sleep(for: .milliseconds(120))
        #expect(index.apps.map(\.name) == ["Safari"])
        index.stop()
    }

    @Test func folderScanFindsAppsInSubfoldersButNotInsideBundles() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        for path in ["Top.app/Contents/Helpers/Helper.app", "Utilities/Deep.app", "Utilities/More/Deeper.app", "Docs"] {
            try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let names = AppIndex.scanFolders([root]).map(\.displayName).sorted()
        #expect(names == ["Deep", "Deeper", "Top"])
    }

    @Test func theOpenBarQueryRunsAgainWhenTheIndexChanges() async throws {
        let search = MockFileSearch()
        let index = AppIndex(fileSearch: search, scopes: [], scanner: { _ in [] }, fallbackDelay: .seconds(600))
        index.start()
        let provider = AppsProvider(index: index)
        var seen: [[String]] = []
        for await items in provider.results(for: CommandQuery(text: "saf", sequence: 1)) {
            seen.append(items.map(\.title))
            if seen.count == 1 { await search.liveFeeds[0].send([hit("/Applications/Safari.app", name: "Safari")]) }
            if seen.count == 2 { break }
        }
        #expect(seen == [[], ["Safari"]])
        index.stop()
    }

    @Test func aOneTimeLookupFinishesSoAGoneAppCanBeSeen() async {
        let index = AppIndex(fileSearch: MockFileSearch(), scopes: [])
        index.apply([hit("/Applications/Safari.app", name: "Safari")])
        let provider = AppsProvider(index: index)
        let found = await collect(provider, "safari", once: true)   // would hang if the stream stayed open
        #expect(found.count == 1 && found[0].first?.title == "Safari")
        #expect(await collect(provider, "uninstalled", once: true).isEmpty)
    }

    @Test func appRows() async {
        let index = AppIndex(fileSearch: MockFileSearch(), scopes: [])
        index.apply([hit("/Applications/Safari.app", name: "Safari"), hit("/System/Applications/Photo Booth.app", name: "Photo Booth")])
        let provider = AppsProvider(index: index)
        let items = await firstSnapshot(provider, "saf")
        #expect(items.map(\.title) == ["Safari"])
        #expect(items[0].secondary.map(\.title) == ["Reveal in Finder"])
        #expect(items[0].subtitle == "/Applications/Safari.app")
        #expect(await collect(provider, "").isEmpty)
        #expect(await collect(provider, "? saf").isEmpty)
        #expect(await collect(provider, ":saf").isEmpty)
        #expect(await collect(provider, "=saf").isEmpty)
    }
}

@MainActor struct FilesProviderTests {
    private func provider(_ search: MockFileSearch) -> FilesProvider {
        FilesProvider(fileSearch: search, pasteboardGuard: PasteboardGuard(), debounce: .milliseconds(5), home: home)
    }

    @Test func startsAtThreeCharacters() async {
        let search = MockFileSearch()
        search.searchHits = [hit("/Users/tester/Documents/notes.txt")]
        let provider = provider(search)
        #expect(await collect(provider, "n").isEmpty)
        #expect(await collect(provider, " n ").isEmpty)
        #expect(await collect(provider, "no").isEmpty)
        #expect(search.searches.isEmpty)
        let snapshots = await collect(provider, "not")
        #expect(snapshots.count == 1)
        #expect(snapshots[0].map(\.title) == ["notes.txt"])
    }

    @Test func usesTheSpecifiedSpotlightQuery() async {
        let search = MockFileSearch()
        _ = await collect(provider(search), "re*port\"")
        let call = search.searches.first
        #expect(call?.predicate == "kMDItemDisplayName == \"*re\\*port\\\"*\"cd")
        #expect(call?.scopes == [home])
        #expect(call?.limit == 30)
        #expect(FileSearch.metadataPredicate(from: call?.predicate ?? "") != nil)
    }

    @Test func itemsOpenRevealAndCopyPath() async throws {
        let search = MockFileSearch()
        search.searchHits = [hit("/Users/tester/Documents/notes.txt")]
        let item = try #require(await collect(provider(search), "notes").first?.first)
        #expect(item.id == "launcher.files:/Users/tester/Documents/notes.txt")
        #expect(item.secondary.map(\.title) == ["Reveal in Finder", "Copy Path"])
        #expect(item.isFallback == false)
    }

    @Test func emptyResultsClearTheRows() async {
        #expect(await collect(provider(MockFileSearch()), "nothing").isEmpty)
    }

    @Test(.timeLimit(.minutes(2)))
    func cancellingTheConsumerStopsTheWork() async {
        let search = MockFileSearch()
        // A debounce no stall of the shared main actor can outlast: with 5 s, a test that held
        // the main actor longer let the debounce run out before the cancel, and the search ran.
        // A cancel that does not end the debounce now hangs and hits the time limit.
        let provider = FilesProvider(fileSearch: search, pasteboardGuard: PasteboardGuard(), debounce: .seconds(3600), home: home)
        let task = Task { @MainActor in await collect(provider, "slow") }
        try? await Task.sleep(for: .milliseconds(30))
        task.cancel()
        let snapshots = await task.value
        #expect(snapshots.isEmpty)
        #expect(search.searches.isEmpty)   // cancelled inside the debounce, never searched
    }

    @Test func liveQueryRequestsAreLeftToTheLiveProvider() async {
        let search = MockFileSearch()
        #expect(await collect(provider(search), "? kind:pdf").isEmpty)
        #expect(await collect(provider(search), ":fire").isEmpty)
        #expect(await collect(provider(search), "= 2+2").isEmpty)
        #expect(search.searches.isEmpty)
    }
}

@MainActor struct CalculatorAndUnitsProviderTests {
    @Test func calculatorRow() async throws {
        let item = try #require(await collect(CalculatorProvider(pasteboardGuard: PasteboardGuard(), history: CalcHistoryStore(settings: FakeSettings())), "2^10 + sqrt(16)").first?.first)
        #expect(item.title == "1028")
        #expect(item.score == 1.0)
        #expect(item.isFallback == false)
    }

    @Test func calculatorStaysQuietOtherwise() async {
        let provider = CalculatorProvider(pasteboardGuard: PasteboardGuard(), history: CalcHistoryStore(settings: FakeSettings()))
        for text in ["", "safari", "42", "1 +", "12 km in mi", "(((", "pi"] {
            #expect(await collect(provider, text).isEmpty, "\(text)")
        }
    }

    /// "2024-12-03" used to show 2009 as the top hit.
    @Test func calculatorIgnoresDatesAndPhoneNumbers() async throws {
        let provider = CalculatorProvider(pasteboardGuard: PasteboardGuard(), history: CalcHistoryStore(settings: FakeSettings()),
                                          locale: Locale(identifier: "en_US"))
        for text in ["2024-12-03", "=2024-12-03", "03.12.2024", "555-123-4567"] {
            #expect(await collect(provider, text).isEmpty, "\(text)")
        }
        #expect(try #require(await collect(provider, "2024-12").first?.first).title == "2012")
        #expect(try #require(await collect(provider, "100 + 10%").first?.first).title == "110")
    }

    @Test func rowsUseTheLocaleDecimalSeparator() async throws {
        let de = Locale(identifier: "de_DE")
        let calculator = CalculatorProvider(pasteboardGuard: PasteboardGuard(), history: CalcHistoryStore(settings: FakeSettings()),
                                            locale: de)
        #expect(try #require(await collect(calculator, "1,5 * 3").first?.first).title == "4,5")
        let units = UnitsProvider(pasteboardGuard: PasteboardGuard(), history: CalcHistoryStore(settings: FakeSettings()), locale: de)
        let kg = try #require(await collect(units, "1,5 kg in lb").first?.first)
        #expect(kg.title == "3,307 lb")
        #expect(kg.subtitle == "1,5 kg = 3,307 lb")
    }

    @Test func unitsRow() async throws {
        let provider = UnitsProvider(pasteboardGuard: PasteboardGuard(), history: CalcHistoryStore(settings: FakeSettings()))
        let km = try #require(await collect(provider, "12 km in mi").first?.first)
        #expect(km.title == "7.456 mi")
        #expect(km.score == 1.0)
        let f = try #require(await collect(provider, "70 F to C").first?.first)
        #expect(f.title == "21.11 °C")
        #expect(await collect(provider, "2+2").isEmpty)
    }

    /// Uses a private pasteboard: the test suite must never touch the user's clipboard.
    @Test func copyingMarksTheWriteAsOurOwn() async throws {
        let name = NSPasteboard.Name("dev.qalm.tests.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: name)
        defer { pasteboard.releaseGlobally() }
        let pasteboardGuard = PasteboardGuard()
        let provider = CalculatorProvider(pasteboardGuard: pasteboardGuard, history: CalcHistoryStore(settings: FakeSettings()),
                                          pasteboardName: name)
        let item = try #require(await collect(provider, "6*7").first?.first)
        let outcome = await item.action(CommandContext(query: CommandQuery(text: "6*7", sequence: 1), host: MockHost(), targetApp: nil))
        #expect(isDismiss(outcome))
        #expect(pasteboard.string(forType: .string) == "42")
        #expect(pasteboardGuard.isOwnWrite(changeCount: pasteboard.changeCount))
    }
}

/// See `AppIndexTests`: explicit signals from `FakeLiveFeed`, no polling deadline.
@MainActor @Suite(.timeLimit(.minutes(2))) struct LiveQueryWindowTests {
    @Test func closingTheWindowStopsTheQuery() async throws {
        _ = NSApplication.shared
        let search = MockFileSearch()
        let windows = LiveQueryWindows(fileSearch: search)
        let query = LiveQuery(name: "PDFs", predicate: "kMDItemDisplayName == \"*a*\"cd")
        windows.open(query)
        windows.open(query)   // second open focuses the same window
        #expect(search.liveStarted == 1)
        #expect(search.liveRunning == 1)
        #expect(windows.openCount == 1)
        search.liveFeeds[0].push([hit("/Users/tester/new.pdf")])
        windows.close(query.id)
        await search.liveFeeds[0].ended()
        #expect(search.liveRunning == 0)
        #expect(windows.openCount == 0)
    }

    @Test func closeAllStopsEveryQuery() async throws {
        _ = NSApplication.shared
        let search = MockFileSearch()
        let windows = LiveQueryWindows(fileSearch: search)
        windows.open(LiveQuery(name: "A", predicate: "kMDItemDisplayName == \"*a*\"cd"))
        windows.open(LiveQuery(name: "B", predicate: "kMDItemDisplayName == \"*b*\"cd"))
        #expect(search.liveRunning == 2)
        windows.closeAll()
        for feed in search.liveFeeds { await feed.ended() }
        #expect(search.liveRunning == 0)
    }
}
