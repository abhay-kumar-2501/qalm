import Foundation
import AvionicsCore
import Testing
@testable import AvionicsLauncher

struct LiveQueryParserTests {
    let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

    private func parse(_ text: String) throws -> ParsedLiveQuery {
        try LiveQueryParser.parse(text, home: home).get()
    }

    @Test func specExample() throws {
        let parsed = try parse("kind:pdf modified:7d")
        #expect(parsed.predicate == "kMDItemContentTypeTree == \"com.adobe.pdf\" && kMDItemContentModificationDate >= $time.today(-7)")
        #expect(parsed.scopes.isEmpty)
        #expect(parsed.summary == "kind:pdf modified:7d")
    }

    @Test(arguments: [
        ("kind:image", "kMDItemContentTypeTree == \"public.image\""),
        ("kind:FOLDER", "kMDItemContentTypeTree == \"public.folder\""),
        ("kind:code", "kMDItemContentTypeTree == \"public.source-code\""),
        ("kind:video", "kMDItemContentTypeTree == \"public.movie\""),
        ("name:report", "kMDItemDisplayName == \"*report*\"cd"),
        ("created:30d", "kMDItemContentCreationDate >= $time.today(-30)"),
        ("modified:3", "kMDItemContentModificationDate >= $time.today(-3)"),
        ("tag:red", "kMDItemUserTags == \"red\""),
        ("invoice", "(kMDItemTextContent == \"*invoice*\"cd || kMDItemDisplayName == \"*invoice*\"cd)"),
    ])
    func singleTerms(text: String, predicate: String) throws {
        #expect(try parse(text).predicate == predicate)
    }

    @Test func everyKindProducesAValidPredicate() throws {
        for kind in LiveQueryParser.kinds.keys {
            let parsed = try parse("kind:\(kind)")
            #expect(FileSearch.metadataPredicate(from: parsed.predicate) != nil, "\(kind)")
        }
    }

    @Test func allTermTypesTogetherAreAValidMetadataQuery() throws {
        let parsed = try parse("kind:pdf name:\"annual report\" modified:7d created:90d tag:work budget in:~/Documents in:/tmp")
        #expect(FileSearch.metadataPredicate(from: parsed.predicate) != nil)
        #expect(parsed.predicate.components(separatedBy: " && ").count == 6)
        #expect(parsed.predicate.contains("*annual report*"))
        #expect(parsed.scopes.map(\.path) == ["/Users/tester/Documents", "/tmp"])
    }

    @Test func userTextIsEscaped() throws {
        let parsed = try parse("name:\"a\\b*c?d\" tag:\"x\\y\"")
        #expect(parsed.predicate.contains("\"*a\\\\b\\*c\\?d*\"cd"))
        #expect(parsed.predicate.contains("kMDItemUserTags == \"x\\\\y\""))
        #expect(FileSearch.metadataPredicate(from: parsed.predicate) != nil)
    }

    /// `FileSearch` survives a syntax error (it catches the Objective-C exception), but a typed
    /// filter should still always produce a working query, so no user text may break the string.
    @Test func hostileTextNeverBreaksThePredicate() {
        var rng = SplitMix64(seed: 7)
        let alphabet = Array("ab \"\\*?()&|$'`~!@#%^-_=+[]{}<>,.;:/\n\t\r\u{0}\u{7}\u{2028}\u{202E}é日🙂")
        var predicates = ["\"", "\\", "*", "?", "\\\"", "\"\\", "\n", "a\u{0}b", "((", "||", "&&", "$time", "kind:", "$time.today(-1)"]
        for _ in 0..<300 {
            var text = ""
            for _ in 0..<Int(rng.next() % 12) { text.append(alphabet[Int(rng.next() % UInt64(alphabet.count))]) }
            predicates.append(text)
        }
        for text in predicates {
            let name = FilesProvider.predicate(for: text)
            #expect(FileSearch.metadataPredicate(from: name) != nil, "\(text.debugDescription)")
            for filter in ["name:\"\(text)\"", "tag:\"\(text)\"", "\"\(text)\"", text] {
                if case .success(let parsed) = LiveQueryParser.parse(filter) {
                    #expect(FileSearch.metadataPredicate(from: parsed.predicate) != nil, "\(filter.debugDescription)")
                }
            }
        }
    }

    @Test @MainActor func appIndexPredicateAndScopes() {
        #expect(FileSearch.metadataPredicate(from: AppIndex.predicate) != nil)
        let scopes = AppIndex.scopes(home: URL(fileURLWithPath: "/Users/tester")).map(\.path)
        #expect(scopes == ["/Applications", "/System/Applications", "/Users/tester/Applications",
                           "/System/Library/CoreServices/Applications"])
    }

    @Test func controlCharactersBecomeSpaces() {
        #expect(PredicateText.escape("a\nb\u{0}c") == "a b c")
        #expect(PredicateText.escape("a\"b") == "a\\\"b")
    }

    @Test func scopesAreDeduplicatedAndExpanded() throws {
        let parsed = try parse("kind:pdf in:~ in:/Users/tester")
        #expect(parsed.scopes.map(\.path) == ["/Users/tester"])
    }

    @Test(arguments: ["", "   ", "in:~/Documents"])
    func needsAtLeastOnePredicateTerm(text: String) {
        #expect(throws: LiveQueryError.empty) { try LiveQueryParser.parse(text, home: home).get() }
    }

    @Test func errors() {
        #expect(throws: LiveQueryError.unknownKind("xyz")) { try LiveQueryParser.parse("kind:xyz", home: home).get() }
        #expect(throws: LiveQueryError.emptyValue(key: "kind")) { try LiveQueryParser.parse("kind:", home: home).get() }
        #expect(throws: LiveQueryError.emptyValue(key: "name")) { try LiveQueryParser.parse("name:", home: home).get() }
        #expect(throws: LiveQueryError.badScope("docs")) { try LiveQueryParser.parse("kind:pdf in:docs", home: home).get() }
        #expect(throws: LiveQueryError.badNumber(term: "modified:soon")) { try LiveQueryParser.parse("modified:soon", home: home).get() }
        #expect(throws: LiveQueryError.badNumber(term: "created:-3d")) { try LiveQueryParser.parse("created:-3d", home: home).get() }
        for error in [LiveQueryError.empty, .unknownKind("x"), .badNumber(term: "modified:x"), .badScope("x"), .emptyValue(key: "k")] {
            #expect(!error.message.isEmpty)
        }
    }

    @Test func unknownKeysAreBareWords() throws {
        let parsed = try parse("foo:bar")
        #expect(parsed.predicate.contains("*foo:bar*"))
        #expect(FileSearch.metadataPredicate(from: parsed.predicate) != nil)
    }

    @Test func tokenizerKeepsQuotedRuns() {
        #expect(LiveQueryParser.tokenize("a  \"b c\" d:\"e f\" \"\"") == ["a", "b c", "d:e f", ""])
        #expect(LiveQueryParser.tokenize("   ") == [])
    }

    @Test func filterText() {
        #expect(LiveQueryParser.filterText(from: "? kind:pdf") == "kind:pdf")
        #expect(LiveQueryParser.filterText(from: "  ?") == "")
        #expect(LiveQueryParser.filterText(from: "kind:pdf") == nil)
    }
}

@MainActor struct LiveQueryStoreTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("avionics-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("live-queries.json")
    }

    @Test func roundTripThroughDisk() {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = LiveQueryStore(fileURL: file)
        #expect(store.queries.isEmpty)
        let saved = store.add(name: "Recent PDFs", predicate: "kMDItemContentTypeTree == \"com.adobe.pdf\"",
                              scopes: [URL(fileURLWithPath: "/tmp", isDirectory: true)])
        store.add(name: "Other", predicate: "kMDItemDisplayName == \"*x*\"cd", scopes: [])

        let reloaded = LiveQueryStore(fileURL: file)
        #expect(reloaded.queries.map(\.name) == ["Recent PDFs", "Other"])
        #expect(reloaded.query(id: saved.id)?.scopes.first?.path == "/tmp")

        var renamed = saved
        renamed.name = "PDFs this week"
        reloaded.update(renamed)
        reloaded.delete(id: reloaded.queries[1].id)
        let third = LiveQueryStore(fileURL: file)
        #expect(third.queries.map(\.name) == ["PDFs this week"])
    }

    @Test func fileHasTheSpecShape() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        LiveQueryStore(fileURL: file).add(name: "n", predicate: "p", scopes: [])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]]
        let keys = Set(try #require(json?.first).keys)
        #expect(keys == ["id", "name", "predicate", "scopes"])
    }

    @Test func corruptFileIsReportedNotFatal() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let store = LiveQueryStore(fileURL: file)
        #expect(store.queries.isEmpty)
        #expect(store.lastError != nil)
    }
}

@MainActor struct LiveQueryProviderTests {
    private func makeProvider(store: LiveQueryStore, search: MockFileSearch, prompter: MockPrompter) -> LiveQueryProvider {
        LiveQueryProvider(store: store, fileSearch: search, windows: LiveQueryWindows(fileSearch: search),
                          prompter: prompter, pasteboardGuard: PasteboardGuard(), debounce: .milliseconds(1),
                          home: URL(fileURLWithPath: "/Users/tester", isDirectory: true))
    }

    private func tempStore() -> LiveQueryStore {
        LiveQueryStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("avionics-tests-\(UUID().uuidString)/live-queries.json"))
    }

    @Test func builderShowsSaveRowThenResults() async throws {
        let search = MockFileSearch()
        search.searchHits = [hit("/Users/tester/a.pdf"), hit("/Users/tester/b.pdf")]
        let provider = makeProvider(store: tempStore(), search: search, prompter: MockPrompter())
        let snapshots = await collect(provider, "? kind:pdf modified:7d")
        #expect(snapshots.count == 2)
        #expect(snapshots[0].map(\.title) == ["Save as Live Query…"])
        #expect(snapshots[1].map(\.title) == ["Save as Live Query…", "a.pdf", "b.pdf"])
        #expect(snapshots[1][1].score > snapshots[1][2].score)
        #expect(snapshots[1][1].secondary.first?.title == "Save as Live Query…")
        #expect(search.searches.first?.predicate.contains("com.adobe.pdf") == true)
        #expect(search.searches.first?.limit == 30)
    }

    @Test func builderErrorsAreShownNotSearched() async {
        let search = MockFileSearch()
        let provider = makeProvider(store: tempStore(), search: search, prompter: MockPrompter())
        let snapshots = await collect(provider, "? kind:nope")
        #expect(snapshots.count == 1)
        #expect(snapshots[0][0].subtitle?.contains("Unknown kind") == true)
        #expect(search.searches.isEmpty)
        let hint = await collect(provider, "?")
        #expect(hint.first?.first?.title == "Live query")
    }

    @Test func savingNamesAndStoresTheQuery() async {
        let search = MockFileSearch()
        let store = tempStore()
        let prompter = MockPrompter()
        prompter.name = "My PDFs"
        let provider = makeProvider(store: store, search: search, prompter: prompter)
        let host = MockHost()
        let snapshots = await collect(provider, "? kind:pdf in:~/Documents")
        let save = snapshots[0][0]
        let outcome = await save.action(CommandContext(query: CommandQuery(text: "", sequence: 1), host: host, targetApp: nil))
        #expect(isDismiss(outcome))
        #expect(host.hideCount == 1)
        #expect(prompter.suggestions == ["kind:pdf in:~/Documents"])
        #expect(store.queries.count == 1)
        #expect(store.queries[0].name == "My PDFs")
        #expect(store.queries[0].scopes.map(\.path) == ["/Users/tester/Documents"])
        #expect(store.queries[0].predicate.contains("com.adobe.pdf"))
    }

    @Test func cancellingTheNamePromptSavesNothing() async {
        let store = tempStore()
        let provider = makeProvider(store: store, search: MockFileSearch(), prompter: MockPrompter())
        let save = await collect(provider, "? kind:pdf")[0][0]
        _ = await save.action(CommandContext(query: CommandQuery(text: "", sequence: 1), host: MockHost(), targetApp: nil))
        #expect(store.queries.isEmpty)
    }

    @Test func savedQueriesAppearByNameAndOpenAWindow() async {
        let search = MockFileSearch()
        let store = tempStore()
        let saved = store.add(name: "Recent PDFs", predicate: "kMDItemDisplayName == \"*a*\"cd", scopes: [])
        store.add(name: "Holiday photos", predicate: "kMDItemDisplayName == \"*b*\"cd", scopes: [])
        let windows = LiveQueryWindows(fileSearch: search)
        let provider = LiveQueryProvider(store: store, fileSearch: search, windows: windows, prompter: MockPrompter(),
                                         pasteboardGuard: PasteboardGuard())
        let items = await collect(provider, "recent").first ?? []
        #expect(items.map(\.title) == ["Recent PDFs"])
        #expect(items[0].score > 0.5 && items[0].score <= 0.9)
        #expect(await collect(provider, "zzz").isEmpty)
        #expect(await collect(provider, "").isEmpty)
        #expect(search.liveStarted == 0)   // nothing runs until a saved query is opened
        _ = await items[0].action(CommandContext(query: CommandQuery(text: "recent", sequence: 1), host: MockHost(), targetApp: nil))
        #expect(windows.isOpen(saved.id))
        windows.closeAll()
    }
}
