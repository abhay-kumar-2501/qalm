import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmCapture

@MainActor @Suite struct SnippetExpanderTests {
    private func sources(clipboard: String? = "clip", reads: ReadCounter = ReadCounter()) -> SnippetExpander.Sources {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // 2026-03-07 09:05 UTC
        let date = Date(timeIntervalSince1970: 1_772_874_300)
        let ids = IDSequence()
        return SnippetExpander.Sources(now: { date }, calendar: calendar,
                                       clipboard: { reads.count += 1; return clipboard },
                                       uuid: { ids.next() })
    }

    @Test func fillsDateTimeAndClipboard() {
        let text = SnippetExpander.expand("On {date} at {time}: {clipboard}", sources: sources())
        #expect(text == "On 2026-03-07 at 09:05: clip")
    }

    @Test func eachUUIDOccurrenceIsFresh() {
        let text = SnippetExpander.expand("{uuid} {uuid}", sources: sources())
        let parts = text.split(separator: " ")
        #expect(parts.count == 2)
        #expect(parts[0] != parts[1])
        #expect(UUID(uuidString: String(parts[0])) != nil)
    }

    @Test func unknownPlaceholdersAndPlainBracesStayAsTyped() {
        #expect(SnippetExpander.expand("{name} {date}x { }", sources: sources()) == "{name} 2026-03-07x { }")
    }

    @Test func clipboardIsReadOnlyWhenTheTextAsksForIt() {
        let reads = ReadCounter()
        _ = SnippetExpander.expand("no placeholder here", sources: sources(reads: reads))
        _ = SnippetExpander.expand("{date}", sources: sources(reads: reads))
        #expect(reads.count == 0)
        _ = SnippetExpander.expand("{clipboard}", sources: sources(reads: reads))
        #expect(reads.count == 1)
    }

    @Test func emptyClipboardExpandsToNothing() {
        #expect(SnippetExpander.expand("[{clipboard}]", sources: sources(clipboard: nil)) == "[]")
    }

    @Test func clipboardTextContainingPlaceholdersIsNotExpandedAgain() {
        #expect(SnippetExpander.expand("{clipboard}", sources: sources(clipboard: "{uuid} {date}")) == "{uuid} {date}")
    }
}

final class ReadCounter: @unchecked Sendable { var count = 0 }
final class IDSequence: @unchecked Sendable {
    private var n: UInt8 = 0
    func next() -> UUID {
        n += 1
        return UUID(uuid: (n, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
    }
}

@MainActor @Suite struct SnippetStoreTests {
    private func makeStore() -> (SnippetStore, URL) {
        let dir = makeTempDirectory()
        return (SnippetStore(fileURL: dir.appendingPathComponent("snippets.json")), dir)
    }

    @Test func savesAndReloadsAcrossInstances() throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try store.save(Snippet(name: "Signature", keyword: ";SIG", text: "Best,\nA"))
        #expect(store.snippets.first?.keyword == "sig")              // lowercased, ; removed
        let reopened = SnippetStore(fileURL: dir.appendingPathComponent("snippets.json"))
        reopened.load()
        #expect(reopened.snippets == store.snippets)
        #expect(reopened.snippet(keyword: ";sig")?.name == "Signature")
    }

    @Test func editingReplacesInPlaceAndKeepsTheKeywordUnique() throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var a = Snippet(name: "A", keyword: "a", text: "one")
        try store.save(a)
        try store.save(Snippet(name: "B", keyword: "b", text: "two"))
        a.text = "uno"
        try store.save(a)
        #expect(store.snippets.count == 2)
        #expect(store.snippet(keyword: "a")?.text == "uno")
        #expect(throws: SnippetValidationError.duplicateKeyword("a")) {
            try store.save(Snippet(name: "C", keyword: "A", text: "x"))
        }
    }

    @Test func validationMessages() {
        func check(_ s: Snippet) -> SnippetValidationError? { SnippetStore.validate(s, among: [], adding: true) }
        #expect(check(Snippet(name: "", keyword: "k", text: "t")) == .emptyName)
        #expect(check(Snippet(name: "n", keyword: "", text: "t")) != nil)
        #expect(check(Snippet(name: "n", keyword: "two words", text: "t")) != nil)
        #expect(check(Snippet(name: "n", keyword: "k", text: "")) == .emptyText)
        #expect(check(Snippet(name: "n", keyword: "k", text: String(repeating: "x", count: SnippetLimits.maxTextLength + 1))) == .textTooLong)
        #expect(check(Snippet(name: "n", keyword: "k", text: "t")) == nil)
        let full = (0..<SnippetLimits.maxCount).map { Snippet(name: "n\($0)", keyword: "k\($0)", text: "t") }
        #expect(SnippetStore.validate(Snippet(name: "n", keyword: "extra", text: "t"), among: full, adding: true) == .tooMany)
        for error in [SnippetValidationError.emptyName, .tooMany, .duplicateKeyword("x")] { #expect(!error.message.isEmpty) }
    }

    @Test func aCorruptFileIsSetAsideNotOverwritten() throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("snippets.json")
        try Data("{ not json".utf8).write(to: file)
        store.load()
        #expect(store.snippets.isEmpty)
        #expect(store.loadError != nil)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snippets.json.unreadable").path))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func deleteRemovesAndPersists() throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Snippet(name: "A", keyword: "a", text: "one")
        try store.save(s)
        store.delete(s.id)
        let reopened = SnippetStore(fileURL: dir.appendingPathComponent("snippets.json"))
        reopened.load()
        #expect(reopened.snippets.isEmpty)
    }

    @Test func lookupByNameOrKeyword() throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try store.save(Snippet(name: "Email Signature", keyword: "sig", text: "x"))
        #expect(store.snippet(named: "email signature") != nil)
        #expect(store.snippet(named: "SIG") != nil)
        #expect(store.snippet(named: "nope") == nil)
    }
}

@Suite struct SnippetCalendarTests {
    @Test @MainActor func theDefaultCalendarFollowsTheSystemTimeZone() {
        let sources = SnippetExpander.Sources(clipboard: { nil })
        #expect(sources.calendar == Calendar.autoupdatingCurrent)
    }
}

@Suite struct SnippetSearchTests {
    let library = [
        Snippet(name: "Email signature", keyword: "sig", text: "x"),
        Snippet(name: "Address", keyword: "addr", text: "x"),
        Snippet(name: "Standup notes", keyword: "su", text: "x"),
    ]

    @Test func semicolonAloneListsEverythingAlphabetically() {
        let names = SnippetSearch.matches(library, query: "").map(\.snippet.name)
        #expect(names == ["Address", "Email signature", "Standup notes"])
    }

    @Test func exactKeywordBeatsPrefixBeatsName() {
        let exact = SnippetSearch.matches(library, query: "sig")
        #expect(exact.first?.snippet.keyword == "sig")
        #expect(exact.first?.score == 1.0)
        let prefix = SnippetSearch.matches(library, query: "ad")
        #expect(prefix.first?.snippet.keyword == "addr")
        #expect(prefix.first?.score == 0.9)
        let byName = SnippetSearch.matches(library, query: "standup")
        #expect(byName.first?.snippet.name == "Standup notes")
    }

    @Test func nothingMatches() {
        #expect(SnippetSearch.matches(library, query: "zzzz").isEmpty)
    }

    @Test func filterOnlyAppliesToSemicolonQueries() {
        #expect(SnippetSearch.filter(from: ";sig") == "sig")
        #expect(SnippetSearch.filter(from: ";") == "")
        #expect(SnippetSearch.filter(from: "sig") == nil)
        #expect(SnippetSearch.filter(from: " ;sig") == nil)
    }
}

@MainActor @Suite struct SnippetInserterTests {
    private func inserter(_ rig: Rig, slept: SleepLog = SleepLog()) -> SnippetInserter {
        let permissions = rig.permissions
        let pasteBack = PasteBack(pasteboard: rig.pasteboard, keystrokes: rig.keystrokes, pasteboardGuard: rig.pasteboardGuard,
                                  notices: rig.notices, isTrusted: { permissions.status(.accessibility) == .granted },
                                  openAccessibilitySettings: { permissions.openSystemSettings(for: .accessibility) },
                                  frontmost: SnippetFrontmost(), sleep: { slept.record($0) })
        return SnippetInserter(context: rig.context, pasteboard: rig.pasteboard, pasteBack: pasteBack, sources: SnippetExpander.Sources(clipboard: { [pasteboard = rig.pasteboard] in pasteboard.string(forType: .string) }))
    }

    @Test func copyOnlyWritesTheExpandedTextAndMarksItOwn() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.pasteboard.setString("previous", forType: .string)
        let text = await inserter(rig).insert(Snippet(name: "n", keyword: "k", text: "was: {clipboard}"), target: nil, paste: false)
        #expect(text == "was: previous")
        #expect(rig.pasteboard.string(forType: .string) == "was: previous")
        #expect(rig.pasteboardGuard.isOwnWrite(changeCount: rig.pasteboard.changeCount))
        #expect(rig.keystrokes.posted.isEmpty)
    }

    @Test func pasteWithAccessibilityPostsCommandV() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.permissions.statuses[.accessibility] = .granted
        let slept = SleepLog()
        await inserter(rig, slept: slept).insert(Snippet(name: "n", keyword: "k", text: "hello"), target: nil, paste: true)
        #expect(rig.keystrokes.posted.count == 1)
        #expect(rig.keystrokes.posted.first == .paste)
        #expect(rig.notices.shown.isEmpty)
    }

    @Test func pastingPutsTheUsersClipboardBack() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.permissions.statuses[.accessibility] = .granted
        rig.pasteboard.setString("the user's own text", forType: .string)
        let slept = SleepLog()
        let inserter = inserter(rig, slept: slept)
        await inserter.insert(Snippet(name: "n", keyword: "k", text: "hello"), target: nil, paste: true)
        #expect(rig.keystrokes.posted == [.paste])
        // The injected sleep returns at once, so the restore has run (or is about to).
        for _ in 0..<20 where rig.pasteboard.string(forType: .string) != "the user's own text" { await Task.yield() }
        #expect(rig.pasteboard.string(forType: .string) == "the user's own text")
        #expect(slept.durations == [PasteBack.restoreDelay])
        #expect(rig.pasteboardGuard.isOwnWrite(changeCount: rig.pasteboard.changeCount))
    }

    @Test func pasteWithoutAccessibilityCopiesAndSaysSo() async {
        let rig = Rig()
        defer { rig.tearDown() }
        await inserter(rig).insert(Snippet(name: "n", keyword: "k", text: "hello"), target: nil, paste: true)
        #expect(rig.keystrokes.posted.isEmpty)
        #expect(rig.pasteboard.string(forType: .string) == "hello")
        #expect(rig.notices.shown.count == 1)
        #expect(rig.notices.shown.first?.message.contains("Accessibility") == true)
        #expect(rig.notices.shown.first?.actions.map(\.title) == ["Open Accessibility Settings"])
    }

    @Test func aFailedKeystrokeDoesNotThrow() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.permissions.statuses[.accessibility] = .granted
        rig.keystrokes.error = KeystrokeError.accessibilityNotGranted
        await inserter(rig).insert(Snippet(name: "n", keyword: "k", text: "hello"), target: nil, paste: true)
        #expect(rig.pasteboard.string(forType: .string) == "hello")
    }
}

@MainActor final class SnippetFrontmost: FrontmostAppWatching {
    var frontmostPID: pid_t? = 1
    var frontmostBundleID: String? = "com.example.editor"
    func activate(pid: pid_t) { frontmostPID = pid }
    func waitUntilFrontmost(pid: pid_t?, timeout: Duration) async -> Bool { true }
    func waitUntilNoOwnKeyWindow(timeout: Duration) async {}
}

final class SleepLog: @unchecked Sendable {
    private(set) var durations: [Duration] = []
    func record(_ d: Duration) { durations.append(d) }
}
