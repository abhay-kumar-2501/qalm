import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmClipboard

// P1 polish: keys with a query, multi-type capture and paste-back, full-text search, dedupe,
// live panel, attribution at copy time, pause, render-time work moved off main.

let html = "public.html"
let pdf = "com.adobe.pdf"

func data(_ s: String) -> Data { Data(s.utf8) }

/// A credential-shaped string built at run time, so nothing in the source looks like a key.
var githubToken: String {
    let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    var state: UInt64 = 7
    let body = (0..<36).map { _ -> Character in
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return chars[Int((state >> 33) % UInt64(chars.count))]
    }
    return "gh" + "p_aZ7" + String(body.dropFirst(3))
}

@MainActor func diskText(_ directory: URL) -> String {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.compactMap { try? Data(contentsOf: directory.appendingPathComponent($0)) }
        .map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
}

@MainActor private func eventually(_ done: () -> Bool) async {
    for _ in 0..<200 where !done() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

// MARK: 1. ⌘⌫ and ⌘Z belong to the search field while it has text

struct ClipboardQueryKeyTests {
    func key(_ code: UInt32, _ flags: NSEvent.ModifierFlags, query: Bool) -> PanelKey? {
        ClipboardKeyMap.key(keyCode: UInt16(code), flags: flags, characters: nil,
                            context: ClipboardKeyContext(hasQuery: query))
    }

    @Test func deleteAndUndoPassThroughWhileTyping() {
        #expect(key(KeyCode.delete, .command, query: true) == nil)
        #expect(key(KeyCode.z, .command, query: true) == nil)
        #expect(key(KeyCode.delete, .command, query: false) == .delete)
        #expect(key(KeyCode.z, .command, query: false) == .undo)
        // Other history keys still work while searching.
        #expect(key(KeyCode.p, .command, query: true) == .togglePin)
        #expect(key(KeyCode.k, .command, query: true) == .actions)
        #expect(key(KeyCode.returnKey, [], query: true) == .paste)
    }

    @Test func fieldGetsUndoAndRedoActions() {
        #expect(ClipboardKeyMap.fieldEditAction(keyCode: UInt16(KeyCode.z), flags: .command) == Selector(("undo:")))
        #expect(ClipboardKeyMap.fieldEditAction(keyCode: UInt16(KeyCode.z), flags: [.command, .shift]) == Selector(("redo:")))
        #expect(ClipboardKeyMap.fieldEditAction(keyCode: UInt16(KeyCode.z), flags: []) == nil)
        #expect(ClipboardKeyMap.fieldEditAction(keyCode: UInt16(KeyCode.a), flags: .command) == nil)
    }

    @MainActor @Test func modelReportsTheQuery() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("a"), source: nil)
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        #expect(!model.keyContext.hasQuery)
        model.query = "inv"
        #expect(model.keyContext.hasQuery)
        // The panel window itself lets ⌘⌫ through to the field and keeps it for the history otherwise.
        _ = NSApplication.shared
        let panel = ClipboardPanel(size: CGSize(width: 200, height: 100))
        var seen: [PanelKey] = []
        panel.onKey = { seen.append($0) }
        panel.keyContext = { model.keyContext }
        let commandDelete = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                             windowNumber: panel.windowNumber, context: nil, characters: "\u{8}",
                                             charactersIgnoringModifiers: "\u{8}", isARepeat: false,
                                             keyCode: UInt16(KeyCode.delete))!
        panel.sendEvent(commandDelete)
        #expect(seen.isEmpty)
        model.query = ""
        panel.sendEvent(commandDelete)
        #expect(seen == [.delete])
    }
}

// MARK: 1b. The panel takes its ⌘-shortcuts before the main menu

@MainActor struct ClipboardPanelKeyEquivalentTests {
    func event(_ code: UInt32, _ panel: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                         windowNumber: panel.windowNumber, context: nil, characters: "",
                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
    }

    @Test func commandShortcutsAreHandledByThePanel() {
        _ = NSApplication.shared
        let panel = ClipboardPanel(size: CGSize(width: 200, height: 100))
        var seen: [PanelKey] = []
        var context = ClipboardKeyContext()
        panel.onKey = { seen.append($0) }
        panel.keyContext = { context }
        // A panel that is not key takes no shortcuts.
        #expect(!panel.isKeyWindow)
        _ = panel.performKeyEquivalent(with: event(KeyCode.p, panel))
        #expect(seen.isEmpty)
        panel.shortcutsNeedKeyWindow = false
        let expected: [(UInt32, PanelKey)] = [
            (KeyCode.z, .undo), (KeyCode.e, .edit), (KeyCode.p, .togglePin), (KeyCode.k, .actions),
            (KeyCode.y, .zoom), (KeyCode.o, .open), (KeyCode.r, .reveal), (KeyCode.delete, .delete),
        ]
        for (code, key) in expected {
            #expect(panel.performKeyEquivalent(with: event(code, panel)), "\(key)")
        }
        #expect(seen == expected.map(\.1))
        // While the query has text, ⌘Z and ⌘⌫ go on to the menu and the field.
        seen.removeAll()
        context.hasQuery = true
        _ = panel.performKeyEquivalent(with: event(KeyCode.z, panel))
        _ = panel.performKeyEquivalent(with: event(KeyCode.delete, panel))
        #expect(seen.isEmpty)
        #expect(panel.performKeyEquivalent(with: event(KeyCode.p, panel)))
        #expect(seen == [.togglePin])
    }
}

// MARK: 3. Every useful type is kept and written back

@MainActor struct ClipboardMultiTypeTests {
    @Test func textFromABrowserKeepsItsHTMLAndPicture() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let png = FakePasteboard.pngData()
        rig.pasteboard.copyTypes([
            (html, data("<b>Hello</b> world")),
            (PasteboardTypes.string, data("Hello world")),
            (PasteboardTypes.png, png),
            ("org.chromium.web-custom-data", data("private")),
            ("dyn.ah62d4rv4gu8yc6durvwwaznwmuuha2pxsvw0e55bsmwca7d3sbwu", data("dynamic")),
            ("public.utf16-external-plain-text", Data("Hello world".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })),
        ])
        rig.monitor.tick()
        let item = try #require(rig.store.items.first)
        #expect(item.kind == .text)   // text wins over the picture of it
        #expect(item.preview == "Hello world")
        let extras = [PasteboardRepresentation(type: html, data: data("<b>Hello</b> world")),
                      PasteboardRepresentation(type: PasteboardTypes.png, data: png)]
        #expect(rig.store.extras(for: item) == extras)
        let content = try #require(rig.store.pasteContent(for: item))
        #expect(content == .withExtras(.text("Hello world"), extras))

        // Write-back puts every captured type on the pasteboard again.
        _ = rig.pasteboard.write(content)
        #expect(rig.pasteboard.declared == [PasteboardTypes.string, html, PasteboardTypes.png])
        #expect(rig.pasteboard.data(for: html) == data("<b>Hello</b> world"))
        #expect(rig.pasteboard.data(for: PasteboardTypes.png) == png)

        // And it survives a relaunch.
        rig.store.flushPendingIndexWrite()
        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        #expect(reopened.pasteContent(for: try #require(reopened.items.first)) == content)
    }

    @Test func richTextKeepsHTMLAndImageOnlyCopyStaysAnImage() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyTypes([(PasteboardTypes.rtf, data("{\\rtf1 hi}")), (PasteboardTypes.string, data("hi there")),
                                  (html, data("<i>hi</i> there"))])
        rig.monitor.tick()
        let rich = try #require(rig.store.items.first)
        #expect(rich.kind == .richText)
        #expect(rig.store.pasteContent(for: rich) ==
                .withExtras(.rich(rtf: data("{\\rtf1 hi}"), plain: "hi there"),
                            [PasteboardRepresentation(type: html, data: data("<i>hi</i> there"))]))

        rig.pasteboard.copyTypes([(PasteboardTypes.png, FakePasteboard.pngData()), (html, data("<img src=a.png>"))])
        rig.monitor.tick()
        let image = try #require(rig.store.items.first)
        #expect(image.kind == .image)
        #expect(rig.store.extras(for: image).map(\.type) == [html])
    }

    @Test func extrasStayWithinTheSizeCap() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let big = Data(repeating: 0x20, count: 6_000_000)
        rig.pasteboard.copyTypes([(PasteboardTypes.string, data("cells")), (html, big), ("com.apple.flat-rtfd", big),
                                  ("com.apple.webarchive", data("archive")), (pdf, data("%PDF"))])
        rig.monitor.tick()
        let item = try #require(rig.store.items.first)
        let extras = rig.store.extras(for: item)
        // The RTFD did not fit, a small type after it did; PDF is never kept.
        #expect(extras.map(\.type) == [html, "com.apple.webarchive"])
        #expect(extras.reduce(0) { $0 + $1.data.count } <= ClipboardLimits.maxExtraBytes)
    }

    @Test func typeFilter() {
        #expect(ClipboardExtras.isWorthKeeping(html))
        #expect(ClipboardExtras.isWorthKeeping("public.png"))
        #expect(ClipboardExtras.isWorthKeeping("com.apple.flat-rtfd"))
        #expect(ClipboardExtras.isWorthKeeping("com.apple.webarchive"))
        #expect(!ClipboardExtras.isWorthKeeping(pdf))
        #expect(!ClipboardExtras.isWorthKeeping("public.url"))
        #expect(!ClipboardExtras.isWorthKeeping("public.jpeg"))
        #expect(ClipboardExtras.imageType(in: ["public.tiff", "public.png"]) == "public.png")
        #expect(!ClipboardExtras.isWorthKeeping("public.utf8-plain-text"))
        #expect(!ClipboardExtras.isWorthKeeping("public.file-url"))
        #expect(!ClipboardExtras.isWorthKeeping("org.chromium.web-custom-data"))
        #expect(!ClipboardExtras.isWorthKeeping("dyn.ah62d4rv4gu8y"))
        #expect(!ClipboardExtras.isWorthKeeping("org.nspasteboard.ConcealedType"))
    }

    /// The real `NSPasteboard` writer, on a private pasteboard (never the user's).
    @Test func systemPasteboardWritesEveryType() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("qalm-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let system = SystemPasteboard(board)
        let png = FakePasteboard.pngData()
        _ = system.write(.withExtras(.rich(rtf: data("{\\rtf1 hi}"), plain: "hi"),
                                     [PasteboardRepresentation(type: html, data: data("<b>hi</b>")),
                                      PasteboardRepresentation(type: PasteboardTypes.png, data: png)]))
        #expect(Set(system.types).isSuperset(of: [PasteboardTypes.rtf, PasteboardTypes.string, html, PasteboardTypes.png]))
        #expect(system.string() == "hi")
        #expect(system.data(for: html) == data("<b>hi</b>"))
        #expect(system.data(for: PasteboardTypes.png) == png)
        #expect(board.pasteboardItems?.count == 1)
        _ = system.write(.text("plain"))
        #expect(system.string() == "plain")
        #expect(system.data(for: html) == nil)
    }

    /// An index written before extra types existed (version 2) loads and pastes as before.
    @Test func version2IndexStillLoads() throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        try data("old text").write(to: directory.appendingPathComponent("\(id.uuidString).bin"))
        let old = """
        {"items":[{"blob":"\(id.uuidString).bin","byteSize":8,"date":786000000,"hash":"abc",\
        "id":"\(id.uuidString)","isPinned":false,"kind":"text","preview":"old text","flavor":"text"}],"version":2}
        """
        try data(old).write(to: directory.appendingPathComponent("index.json"))
        let store = ClipboardStore(directory: directory)
        store.load()
        let item = try #require(store.items.first)
        #expect(item.extrasBlob == nil)
        #expect(store.pasteContent(for: item) == .text("old text"))
        let index = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("index.json"))) as? [String: Any]
        #expect(index?["version"] as? Int == 3)
    }
}

// MARK: 3. Secret screening covers every text type

@MainActor struct ClipboardExtraSecretTests {
    @Test func aTokenInAnyTextTypeDropsTheWholeCopy() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let token = githubToken
        let cases: [[(String, Data)]] = [
            [(PasteboardTypes.string, data("clean words")), (html, data("<a href='x?t=\(token)'>link</a>"))],
            [(PasteboardTypes.string, data("clean words")), ("com.apple.webarchive", data("archive \(token) end"))],
            [(PasteboardTypes.string, data("clean words")), ("com.apple.flat-rtfd", data("rtfd \(token) body"))],
            [(PasteboardTypes.rtf, data("{\\rtf1 \(token)}")), (PasteboardTypes.string, data("clean words"))],
            [(PasteboardTypes.png, FakePasteboard.pngData()), (html, data("<p>\(token)</p>"))],
        ]
        for types in cases {
            rig.pasteboard.copyTypes(types)
            rig.monitor.tick()
            #expect(rig.store.items.isEmpty, "\(types.map(\.0))")
        }
        rig.store.flushPendingIndexWrite()
        #expect(!diskText(rig.directory).contains(token))
        // A binary type is not read as text, and clean copies are kept.
        rig.pasteboard.copyTypes([(PasteboardTypes.string, data("clean words")), (html, data("<b>clean</b>"))])
        rig.monitor.tick()
        #expect(rig.store.items.count == 1)
    }

    @Test func pipelineScansExtrasOffMain() {
        var content = text("fine")
        content.extras = [PasteboardRepresentation(type: html, data: data("<i>\(githubToken)</i>"))]
        #expect(RawCapture.content(content).prepare() == nil)
        #expect(RawCapture.png(FakePasteboard.pngData(), extras: content.extras).prepare() == nil)
        content.extras = [PasteboardRepresentation(type: html, data: data("<i>fine</i>"))]
        #expect(RawCapture.content(content).prepare() != nil)
    }
}

// MARK: 4. Search past the preview

@MainActor struct ClipboardFullTextSearchTests {
    static let longText = String(repeating: "lorem ipsum dolor ", count: 60) + "zanzibar invoice"

    @Test func wordsPastThe200CharacterPreviewAreFound() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let long = try #require(rig.store.add(text(Self.longText), source: nil))
        rig.store.add(text("something else"), source: nil)
        #expect(!long.preview.contains("zanzibar"))
        #expect(ClipboardSearch.rank(rig.store.items, query: "zanzibar").isEmpty)   // preview only: missed
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.query = "Zanzibar invoice"
        #expect(model.rows.map(\.id) == [long.id])
        model.query = "zanzibar nowhere"
        #expect(model.rows.isEmpty)
    }

    @Test func textPastThePrefixIsNotIndexed() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let item = try #require(rig.store.add(text(String(repeating: "a ", count: 3000) + "farfetched"), source: nil))
        #expect((rig.store.searchPrefix(for: item.id)?.count ?? 0) <= ClipboardLimits.searchPrefixBytes)
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.query = "farfetched"
        #expect(model.rows.isEmpty)
    }

    @Test func prefixesOfStoredItemsLoadOffMainAfterLaunch() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let long = try #require(rig.store.add(text(Self.longText), source: nil))
        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        await reopened.searchIndexLoad?.value
        #expect(reopened.searchPrefix(for: long.id) != nil)
        #expect(ClipboardSearch.rank(reopened.items, query: "zanzibar",
                                     fullText: { reopened.searchPrefix(for: $0) }).map(\.id) == [long.id])
    }

    @Test func searchIndexStaysWithinItsMemoryBudget() throws {
        var limits = ClipboardStoreLimits()
        limits.maxUnpinned = 100
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        rig.store.searchIndexBudget = 20_000
        var ids: [UUID] = []
        for i in 0..<30 {
            ids.append(try #require(rig.store.add(text("item \(i) " + String(repeating: "word\(i) ", count: 800)), source: nil)).id)
            #expect(rig.store.searchIndexBytes <= 20_000)
        }
        #expect(rig.store.searchPrefix(for: ids.last!) != nil)   // the newest is kept
        #expect(rig.store.searchPrefix(for: ids.first!) == nil)  // the oldest gave way
        rig.store.delete(id: ids.last!)
        #expect(rig.store.searchPrefix(for: ids.last!) == nil)
        // The default budget holds a full default history of long items.
        #expect(ClipboardLimits.searchIndexBudget
                >= (ClipboardLimits.maxUnpinned + ClipboardLimits.maxPinned) * ClipboardLimits.searchPrefixBytes)
    }
}

// MARK: 5. Dedupe and a live panel

@MainActor struct ClipboardDedupeAndLivePanelTests {
    @Test func recopyingAnOlderItemMovesItToTheTop() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text("a"), source: nil))
        rig.store.add(text("b"), source: nil)
        rig.store.add(text("c"), source: nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: rig.directory.path).count
        let again = try #require(rig.store.add(text("a"), source: SourceApp(bundleID: "com.apple.Notes", name: "Notes")))
        #expect(again.id == a.id)
        #expect(rig.store.items.map(\.preview) == ["a", "c", "b"])
        #expect(rig.store.items[0].sourceName == "Notes")
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.directory.path).count == files)
    }

    @Test func openPanelFollowsTheStore() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text("first"), source: nil))
        rig.store.add(text("second"), source: nil)
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.selectedID = a.id
        rig.pasteboard.copyText("copied while open")
        rig.monitor.tick()
        await eventually { model.rows.first?.preview == "copied while open" }
        #expect(model.rows.map(\.preview) == ["copied while open", "second", "first"])
        #expect(model.selectedID == a.id)   // the selection stays put
        // A second change is seen too (the observation re-arms).
        rig.store.add(text("first"), source: nil)
        await eventually { model.rows.first?.preview == "first" }
        #expect(model.rows.first?.preview == "first")
        // After tearDown nothing is observed any more.
        model.tearDown()
        rig.store.add(text("late"), source: nil)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.rows.first?.preview == "first")
    }
}

// MARK: 6. The app in front when the copy happened, and Pause

@MainActor struct ClipboardAttributionTests {
    @Test func copyInAnExcludedAppThenAQuickSwitchIsStillDropped() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.excluded.value = ["com.example.vault"]
        rig.activate(SourceApp(bundleID: "com.example.vault", name: "Vault"))
        rig.pasteboard.copyText("account number 12345")
        // No poll ran before the switch: the activation reads the change and charges the vault.
        rig.activate(SourceApp(bundleID: "com.apple.TextEdit", name: "TextEdit"))
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
        rig.pasteboard.copyText("fine")
        rig.monitor.tick()
        #expect(rig.store.items.map(\.sourceName) == ["TextEdit"])
    }

    @Test func copyIsNamedAfterTheAppItCameFrom() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.activate(SourceApp(bundleID: "com.apple.Safari", name: "Safari"))
        rig.pasteboard.copyText("from safari")
        rig.activate(SourceApp(bundleID: "com.apple.Notes", name: "Notes"))
        rig.monitor.tick()
        #expect(rig.store.items.first?.sourceName == "Safari")
    }

    @Test func pauseRecordsNothingAndResumeSkipsWhatWasCopiedMeanwhile() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.monitor.setPaused(true)
        #expect(!rig.monitor.hasTimer)
        rig.pasteboard.copyText("private while paused")
        rig.monitor.tick()
        rig.activate(SourceApp(bundleID: "com.apple.Notes", name: "Notes"))
        rig.power.change { $0.source = .battery }   // a power change must not restart the timer
        #expect(!rig.monitor.hasTimer)
        rig.monitor.setPaused(false)
        #expect(rig.monitor.hasTimer)
        #expect(rig.store.items.isEmpty)
        rig.pasteboard.copyText("after resume")
        rig.monitor.tick()
        #expect(rig.store.items.map(\.preview) == ["after resume"])
    }
}

// MARK: 7. Render-time work happens once, off main, and the cache is capped

@MainActor struct ClipboardDetailPreparationTests {
    @Test func loaderPreparesRichTextStatsAndCode() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let json = try #require(rig.store.add(text("{\"a\":1,\"b\":[true,false]}"), source: nil))
        let rich = try #require(rig.store.add(CapturedContent(kind: .richText, data: data("{\\rtf1 {\\b bold} plain}"),
                                                             plain: "bold plain", preview: "bold plain", detail: nil), source: nil))
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.selectedID = json.id
        model.loadDetailSynchronously()
        let code = try #require(model.detail?.code)
        #expect(code.text == CodePreview.displayText("{\"a\":1,\"b\":[true,false]}", language: "json"))
        #expect(code.lineCount == code.text.split(separator: "\n", omittingEmptySubsequences: false).count)
        #expect(code.tinted != nil)
        #expect(model.detail?.stats?.characters == 24)
        model.selectedID = rich.id
        model.loadDetailSynchronously()
        #expect(model.detail?.attributed.map { String($0.characters) } == "bold plain")
        #expect(model.detail?.stats == ClipboardTextStats(characters: 10, words: 2, lines: 1))
        let grid = ClipboardPanelText.metadata(for: try #require(model.selectedItem), detail: model.detail,
                                               now: Date(), calendar: .current)
        #expect(grid.contains { $0 == ("Words", "2") })
    }

    @Test func longTextIsClippedOnceInTheLoader() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let long = try #require(rig.store.add(text(String(repeating: "x", count: 12_000)), source: nil))
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.selectedID = long.id
        model.loadDetailSynchronously()
        #expect(model.detail?.visibleText?.count == TextPreview.limit)
        #expect(model.detail?.isTruncated == true)
    }

    @Test func detailCacheStaysWithinItsCountAndMemoryBudget() throws {
        var limits = ClipboardStoreLimits()
        limits.maxUnpinned = 50
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        var ids: [UUID] = []
        for i in 0..<12 {
            ids.append(try #require(rig.store.add(text("\(i) " + String(repeating: "text \(i) ", count: 50_000)), source: nil)).id)
        }
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.detailCacheBudget = 2_000_000
        for id in ids {
            model.selectedID = id
            model.loadDetailSynchronously()
            #expect(model.detailCacheBytes <= model.detailCacheBudget || model.detailCacheCount == 1)
            #expect(model.detailCacheCount <= ClipboardPanelModel.detailCacheSize)
        }
        model.detailCacheBudget = ClipboardPanelModel.defaultDetailCacheBudget
        for id in ids {
            model.selectedID = id
            model.loadDetailSynchronously()
        }
        #expect(model.detailCacheCount == ClipboardPanelModel.detailCacheSize)
        #expect(model.detailCacheBytes <= ClipboardPanelModel.defaultDetailCacheBudget)
    }
}
