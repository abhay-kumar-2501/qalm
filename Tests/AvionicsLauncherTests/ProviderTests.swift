import AppKit
import Foundation
import AvionicsCore
import Testing
@testable import AvionicsLauncher

private let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

private func app(_ name: String, _ path: String? = nil, id: String? = nil) -> AppEntry {
    AppEntry(name: name, path: path ?? "/Applications/\(name).app", bundleID: id ?? "test.\(name)")
}

@MainActor func waitUntil(timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition() {
        if ContinuousClock.now > deadline { Issue.record("condition not met in time"); return }
        try await Task.sleep(for: .milliseconds(10))
    }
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

    @Test func systemActionsMatchOnKeywords() {
        #expect(SystemAction.emptyTrash.score(for: "trash") != nil)
        #expect(SystemAction.toggleDarkMode.score(for: "dark") != nil)
        #expect(SystemAction.lock.score(for: "lock") != nil)
        #expect(SystemAction.sleep.score(for: "sle") != nil)
        #expect(SystemAction.sleep.score(for: "trash") == nil)
    }
}

@MainActor struct AppIndexTests {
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
        search.liveContinuations[0].yield([hit("/Applications/Safari.app", name: "Safari")])
        try await waitUntil { index.apps.count == 1 }
        search.liveContinuations[0].yield([hit("/Applications/Safari.app", name: "Safari"),
                                           hit("/Applications/Brand New.app", name: "Brand New")])
        try await waitUntil { index.apps.count == 2 }
        let provider = AppsProvider(index: index)
        let items = await collect(provider, "brand").first ?? []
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
        try await waitUntil { search.liveRunning == 0 }
        #expect(index.apps.isEmpty)
    }

    @Test func appRows() async {
        let index = AppIndex(fileSearch: MockFileSearch(), scopes: [])
        index.apply([hit("/Applications/Safari.app", name: "Safari"), hit("/System/Applications/Photo Booth.app", name: "Photo Booth")])
        let provider = AppsProvider(index: index)
        let items = await collect(provider, "saf").first ?? []
        #expect(items.map(\.title) == ["Safari"])
        #expect(items[0].secondary.map(\.title) == ["Reveal in Finder"])
        #expect(items[0].subtitle == "/Applications/Safari.app")
        #expect(await collect(provider, "").isEmpty)
        #expect(await collect(provider, "? saf").isEmpty)
    }
}

@MainActor struct FilesProviderTests {
    private func provider(_ search: MockFileSearch) -> FilesProvider {
        FilesProvider(fileSearch: search, pasteboardGuard: PasteboardGuard(), debounce: .milliseconds(5), home: home)
    }

    @Test func startsAtTwoCharacters() async {
        let search = MockFileSearch()
        search.searchHits = [hit("/Users/tester/Documents/notes.txt")]
        let provider = provider(search)
        #expect(await collect(provider, "n").isEmpty)
        #expect(await collect(provider, " n ").isEmpty)
        #expect(search.searches.isEmpty)
        let snapshots = await collect(provider, "no")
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

    @Test func cancellingTheConsumerStopsTheWork() async {
        let search = MockFileSearch()
        let provider = FilesProvider(fileSearch: search, pasteboardGuard: PasteboardGuard(), debounce: .seconds(5), home: home)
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
        #expect(search.searches.isEmpty)
    }
}

@MainActor struct CalculatorAndUnitsProviderTests {
    @Test func calculatorRow() async throws {
        let item = try #require(await collect(CalculatorProvider(pasteboardGuard: PasteboardGuard()), "2^10 + sqrt(16)").first?.first)
        #expect(item.title == "1028")
        #expect(item.score == 1.0)
        #expect(item.isFallback == false)
    }

    @Test func calculatorStaysQuietOtherwise() async {
        let provider = CalculatorProvider(pasteboardGuard: PasteboardGuard())
        for text in ["", "safari", "42", "1 +", "12 km in mi", "(((", "pi"] {
            #expect(await collect(provider, text).isEmpty, "\(text)")
        }
    }

    @Test func unitsRow() async throws {
        let provider = UnitsProvider(pasteboardGuard: PasteboardGuard())
        let km = try #require(await collect(provider, "12 km in mi").first?.first)
        #expect(km.title == "7.456 mi")
        #expect(km.score == 1.0)
        let f = try #require(await collect(provider, "70 F to C").first?.first)
        #expect(f.title == "21.11 °C")
        #expect(await collect(provider, "2+2").isEmpty)
    }

    /// Uses a private pasteboard: the test suite must never touch the user's clipboard.
    @Test func copyingMarksTheWriteAsOurOwn() async throws {
        let name = NSPasteboard.Name("dev.avionics.tests.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: name)
        defer { pasteboard.releaseGlobally() }
        let pasteboardGuard = PasteboardGuard()
        let provider = CalculatorProvider(pasteboardGuard: pasteboardGuard, pasteboardName: name)
        let item = try #require(await collect(provider, "6*7").first?.first)
        let outcome = await item.action(CommandContext(query: CommandQuery(text: "6*7", sequence: 1), host: MockHost(), targetApp: nil))
        #expect(isDismiss(outcome))
        #expect(pasteboard.string(forType: .string) == "42")
        #expect(pasteboardGuard.isOwnWrite(changeCount: pasteboard.changeCount))
    }
}

@MainActor struct LiveQueryWindowTests {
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
        search.liveContinuations[0].yield([hit("/Users/tester/new.pdf")])
        windows.close(query.id)
        try await waitUntil { search.liveRunning == 0 }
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
        try await waitUntil { search.liveRunning == 0 }
    }
}

@MainActor struct SystemActionsTests {
    @MainActor struct Rig {
        let actions: SystemActions
        let permissions = MockPermissions()
        let confirm = MockConfirm()
        let keys = MockKeystrokes()
        let scripts = MockScripts()
        let processes = MockProcesses()
        let notifier = MockNotifier()
        let host = MockHost()
        init() {
            actions = SystemActions(permissions: permissions, confirm: confirm, keystrokes: keys,
                                    scripts: scripts, processes: processes, notifier: notifier,
                                    settleDelay: .milliseconds(1))
            let host = host
            keys.hostVisibleAtPost = { host.isVisible }
        }
    }

    @Test func emptyTrashDoesNothingUnlessConfirmed() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("12\n")
        rig.confirm.answer = false
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.confirm.requests.count == 1)
        #expect(rig.scripts.ran == [SystemActions.trashCountScript])   // never the delete script
        #expect(rig.host.hideCount == 1)
    }

    @Test func confirmedEmptyTrashRunsAndShowsTheCount() async throws {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("12")
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        let request = try #require(rig.confirm.requests.first)
        #expect(request.style == .destructive)
        #expect(request.message.contains("12 items"))
        #expect(rig.scripts.ran == [SystemActions.trashCountScript, SystemActions.emptyTrashScript])
    }

    @Test func singularItem() async throws {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("1")
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(try #require(rig.confirm.requests.first).message.contains("1 item "))
    }

    @Test func emptyTrashWithNothingInIt() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("0")
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.confirm.requests.isEmpty)
        #expect(rig.scripts.ran.count == 1)
        #expect(rig.notifier.reports.first?.title == "The Trash is empty")
    }

    @Test func deniedAutomationIsReportedBeforeAnyEvent() async {
        let rig = Rig()
        rig.permissions.statuses[.automationFinder] = .denied
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.scripts.ran.isEmpty)
        #expect(rig.confirm.requests.isEmpty)
        #expect(rig.notifier.reports.first?.permission == .automationFinder)
    }

    @Test func automationRefusedAtRunTimeIsReported() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .notPermitted
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.notifier.reports.first?.permission == .automationFinder)
        #expect(rig.confirm.requests.isEmpty)
    }

    @Test func scriptFailureIsReportedAndNothingIsDeleted() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("3")
        rig.scripts.outcomes[SystemActions.emptyTrashScript] = .failed("boom")
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.notifier.reports.last?.message == "boom")
    }

    @Test func darkModeUsesSystemEvents() async {
        let rig = Rig()
        await rig.actions.run(.toggleDarkMode, host: rig.host)
        #expect(rig.scripts.ran == [SystemActions.darkModeScript])
        #expect(SystemActions.darkModeScript.contains("appearance preferences"))
        #expect(rig.notifier.reports.isEmpty)

        let denied = Rig()
        denied.permissions.statuses[.automationSystemEvents] = .denied
        await denied.actions.run(.toggleDarkMode, host: denied.host)
        #expect(denied.scripts.ran.isEmpty)
        #expect(denied.notifier.reports.first?.permission == .automationSystemEvents)

        let refused = Rig()
        refused.scripts.outcomes[SystemActions.darkModeScript] = .notPermitted
        await refused.actions.run(.toggleDarkMode, host: refused.host)
        #expect(refused.notifier.reports.first?.permission == .automationSystemEvents)
    }

    @Test func sleepLaunchesPmset() async {
        let rig = Rig()
        await rig.actions.run(.sleep, host: rig.host)
        #expect(rig.processes.launched.first?.0 == "/usr/bin/pmset")
        #expect(rig.processes.launched.first?.1 == ["sleepnow"])
    }

    @Test func lockHidesTheBarThenPostsTheKeystroke() async {
        let rig = Rig()
        await rig.actions.run(.lock, host: rig.host)
        #expect(rig.keys.posted == [.lockScreen])
        #expect(rig.keys.visibleWhenPosted == [false])
    }

    @Test func lockWithoutAccessibilityPointsToSettings() async {
        let rig = Rig()
        rig.keys.error = KeystrokeError.accessibilityNotGranted
        await rig.actions.run(.lock, host: rig.host)
        #expect(rig.notifier.reports.first?.permission == .accessibility)
    }

    @Test func providerListsActionsAndRunsThem() async throws {
        let rig = Rig()
        let provider = SystemProvider(actions: rig.actions)
        let items = try #require(await collect(provider, "trash").first)
        #expect(items.first?.title == "Empty Trash")
        #expect((items.first?.score ?? 0) > 0.5)
        let dark = try #require(await collect(provider, "dark").first?.first)
        #expect(dark.title == "Toggle Dark Mode")
        _ = await dark.action(CommandContext(query: CommandQuery(text: "dark", sequence: 1), host: rig.host, targetApp: nil))
        #expect(rig.scripts.ran == [SystemActions.darkModeScript])
        #expect(await collect(provider, "").isEmpty)
        #expect(await collect(provider, "? lock").isEmpty)
        #expect(await collect(provider, "xqzv").isEmpty)
    }
}
