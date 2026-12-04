import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

/// Tuesday 1 Dec 2026, 10:00 UTC.
private let fixedNow = Date(timeIntervalSince1970: 1_796_119_200)
private let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

struct PreviewBuilderTests {
    @Test func shortDates() {
        func days(_ n: Double) -> Date { fixedNow.addingTimeInterval(-n * 86_400) }
        #expect(LauncherPreviews.shortDate(days(0.1), now: fixedNow, calendar: utcCalendar) == "Today")
        #expect(LauncherPreviews.shortDate(days(1), now: fixedNow, calendar: utcCalendar) == "Yesterday")
        #expect(LauncherPreviews.shortDate(days(4), now: fixedNow, calendar: utcCalendar) == "Fri")
        #expect(LauncherPreviews.shortDate(days(29), now: fixedNow, calendar: utcCalendar) == "2 Nov")
        #expect(LauncherPreviews.shortDate(days(368), now: fixedNow, calendar: utcCalendar) == "28 Nov 2025")
    }

    @Test func quicklinkPartsMarkTheTypedArguments() throws {
        let parts = try #require(LauncherPreviews.quicklinkParts(template: "https://g.test/?q={query}&x={1}&y={2}",
                                                                 arguments: "swift testing"))
        #expect(parts.map(\.text) == ["https://g.test/?q=", "swift%20testing", "&x=", "swift", "&y=", "testing"])
        #expect(parts.map(\.isArgument) == [false, true, false, true, false, true])
        // The parts put together are exactly the URL Return opens.
        let url = try QuicklinkTemplate.expand("https://g.test/?q={query}&x={1}&y={2}", arguments: "swift testing").get()
        #expect(parts.map(\.text).joined() == url.absoluteString)
        #expect(LauncherPreviews.quicklinkParts(template: "https://g.test/{3}", arguments: "a")?.map(\.text) == ["https://g.test/"])
        #expect(LauncherPreviews.quicklinkParts(template: "file:///{query}", arguments: "a") == nil)
        #expect(LauncherPreviews.quicklinkParts(template: "https://g.test/{nope}", arguments: "a")?.map(\.text) == ["https://g.test/{nope}"])
    }

    @Test func scriptFactsAndBadges() {
        let url = URL(fileURLWithPath: "/tmp/deploy.sh")
        var metadata = ScriptMetadata()
        metadata.arguments = ["branch"]
        metadata.mode = .inline
        metadata.timeout = 90
        let entry = ScriptEntry(url: url, metadata: metadata, title: "Deploy", refusal: nil, contentHash: "h",
                                risks: [], head: "#!/bin/sh\necho hi")
        #expect(LauncherPreviews.scriptFacts(entry) == [
            CommandFact("Mode", "First line in the row"), CommandFact("Arguments", "<branch>"),
            CommandFact("Timeout", "1 min 30 s"), CommandFact("File", "/tmp/deploy.sh"),
        ])
        let known = ScriptDanger(confirmRequested: false, hashStatus: .known, risks: [])
        #expect(LauncherPreviews.dangerBadge(entry, danger: known) == ("Runs without asking", .normal))
        let fresh = ScriptDanger(confirmRequested: false, hashStatus: .new, risks: [])
        #expect(LauncherPreviews.dangerBadge(entry, danger: fresh).state == .caution)
        let refused = ScriptEntry(url: url, metadata: ScriptMetadata(), title: "Deploy", refusal: .notExecutable,
                                  contentHash: "", risks: [], head: "")
        #expect(LauncherPreviews.dangerBadge(refused, danger: known) == ("Refused", .warning))
        #expect(LauncherPreviews.scriptFacts(refused).first?.label == "Refused")
        #expect(LauncherPreviews.timeoutText(60) == "1 min")
        #expect(LauncherPreviews.timeoutText(5) == "5 s")
    }
}

@MainActor struct ProviderPresentationTests {
    @Test func appRowsSayWhenTheAppIsRunning() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Runner.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "test.running", "CFBundleName": "Runner"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let index = AppIndex(fileSearch: MockFileSearch(), scopes: [])
        index.apply([hit(app.path, name: "Runner"), hit(dir.appendingPathComponent("Runway.app").path, name: "Runway")])
        var reads = 0
        let provider = AppsProvider(index: index, runningBundleIDs: {
            reads += 1
            return ["test.running"]
        })
        let items = await firstSnapshot(provider, "run")
        #expect(reads == 1)   // once per query, not per row
        #expect(items.first { $0.title == "Runner" }?.accessory == .text("Running"))
        #expect(items.first { $0.title == "Runway" }?.accessory == nil)
        for item in items {
            guard case .app(let url) = item.preview else { Issue.record("no app preview"); continue }
            #expect(url.pathExtension == "app")
        }
        #expect(items.first?.secondaryInfo.first?.symbol == "folder")
        #expect(await firstSnapshot(provider, "zzzz").isEmpty)
        #expect(reads == 1)   // no matches, no read
    }

    @Test func fileRowsCarryTheirDateAndAPreview() async throws {
        let search = MockFileSearch()
        search.searchHits = [hit("/Users/tester/Documents/notes.txt", modified: fixedNow.addingTimeInterval(-86_400)),
                             hit("/Users/tester/Documents/notes-old.txt")]
        let provider = FilesProvider(fileSearch: search, pasteboardGuard: PasteboardGuard(), debounce: .milliseconds(1),
                                     home: URL(fileURLWithPath: "/Users/tester"), now: { fixedNow })
        let items = try #require(await collect(provider, "notes").first)
        let dated = try #require(items.first { $0.title == "notes.txt" })
        #expect(dated.accessory == .text("Yesterday"))
        guard case .file(let url) = dated.preview else { Issue.record("no file preview"); return }
        #expect(url.path == "/Users/tester/Documents/notes.txt")
        #expect(items.first { $0.title == "notes-old.txt" }?.accessory == nil)
        #expect(dated.secondaryInfo.map(\.symbol) == ["folder", "doc.on.doc"])
        #expect(dated.resolvedGroup == .files)
    }

    @Test func quicklinkRowsCompleteTheKeywordAndPreviewTheURL() async throws {
        let settings = FakeSettings()
        settings.set(.launcherQuicklinks, [Quicklink(name: "Code search", keyword: "gh", urlTemplate: "https://g.test/?q={query}")])
        let provider = QuicklinksProvider(settings: settings, workspace: FakeWorkspace())
        let byName = try #require(await collect(provider, "code sea").first?.first)
        #expect(byName.completion == "gh ")
        #expect(byName.resolvedGroup == .links)
        let typed = try #require(await collect(provider, "gh swift").first?.first)
        guard case .custom = typed.preview else { Issue.record("no custom preview"); return }
        #expect(typed.completion == nil)
    }

    @Test func scriptRowsCompleteArgumentsAndPreview() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.title Search Notes\n# @qalm.argument1 term\necho\n", named: "s.sh", in: rig.dir)
        try rig.trust(url)
        try writeScript("#!/bin/sh\necho\n", named: "plain.sh", in: rig.dir)
        try writeScript("#!/bin/sh\necho\n", named: "locked.sh", in: rig.dir, permissions: 0o600)
        let provider = ScriptsProvider(controller: rig.controller)
        let search = try #require(await collect(provider, "search notes").first?.first)
        #expect(search.completion == "Search Notes ")
        #expect(search.accessory == nil)   // trusted
        guard case .custom = search.preview else { Issue.record("no custom preview"); return }
        let plain = try #require(await collect(provider, "plain").first?.first)
        #expect(plain.completion == nil)
        #expect(plain.accessory == .tag("Asks first", .caution))   // never run before
        let locked = try #require(await collect(provider, "locked").first?.first)
        #expect(locked.accessory == .tag("Refused", .warning))
        #expect(locked.secondaryInfo.first?.symbol == "folder")
    }
}
