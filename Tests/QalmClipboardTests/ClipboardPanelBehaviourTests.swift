import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmClipboard

// MARK: Store: classification, use count, old index

@MainActor struct ClipboardStoreFlavorTests {
    @Test func addClassifiesAndStampsFirstCopied() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let colour = try #require(rig.store.add(text("#559286"), source: nil, now: now))
        #expect(colour.flavor == .color)
        #expect(colour.firstCopied == now)
        let code = try #require(rig.store.add(text("{\"a\": 1, \"b\": [true]}"), source: nil))
        #expect(code.flavor == .code)
        #expect(code.language == "json")
        let image = try #require(rig.store.add(CapturedContent(kind: .image, data: FakePasteboard.pngData(), plain: nil,
                                                                preview: "Image", detail: "4×3"), source: nil))
        #expect(image.flavor == .image)
        #expect(image.pixelWidth == 4 && image.pixelHeight == 3)
    }

    @Test func pathRuleUsesTheInjectedExistenceCheck() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.fileExists = { $0 == "/Volumes/Work/plan.key" }
        #expect(rig.store.add(text("/Volumes/Work/plan.key"), source: nil)?.flavor == .path)
        #expect(rig.store.add(text("/Volumes/Work/other.key"), source: nil)?.flavor == .text)
    }

    @Test func touchCountsUses() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text("a"), source: nil))
        #expect(a.useCount == nil)
        rig.store.touch(id: a.id)
        rig.store.touch(id: a.id)
        #expect(rig.store.items.first?.useCount == 2)
        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        #expect(reopened.items.first?.useCount == 2)
    }

    /// An `index.json` written before flavours existed decodes with the new fields nil; the
    /// item is then classified lazily and written back.
    @Test func oldIndexDecodesAndIsBackfilled() throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        try Data("https://apple.com/macos".utf8).write(to: directory.appendingPathComponent("\(id.uuidString).bin"))
        let old = """
        {"items":[{"blob":"\(id.uuidString).bin","byteSize":23,"date":786000000,"detail":null,"hash":"abc",\
        "id":"\(id.uuidString)","isPinned":false,"kind":"text","preview":"https://apple.com/macos",\
        "sourceBundleID":"com.apple.Safari","sourceName":"Safari"}],"version":1}
        """
        try Data(old.utf8).write(to: directory.appendingPathComponent("index.json"))
        let store = ClipboardStore(directory: directory)
        store.load()
        let item = try #require(store.items.first)
        #expect(item.flavor == nil && item.language == nil && item.pixelWidth == nil && item.useCount == nil
                && item.firstCopied == nil)
        #expect(item.resolvedFlavor == .text)
        #expect(store.unclassifiedIDs == [id])
        #expect(store.classifyIfNeeded(id: id)?.flavor == .link)
        #expect(store.hasPendingIndexWrite)
        store.flushPendingIndexWrite()
        let reopened = ClipboardStore(directory: directory)
        reopened.load()
        #expect(reopened.items.first?.flavor == .link)
        #expect(reopened.unclassifiedIDs.isEmpty)
        #expect(store.classifyIfNeeded(id: id) == nil)
    }

    @Test func unknownFlavourDecodesAsText() throws {
        let json = Data(#"["hologram"]"#.utf8)
        #expect(try JSONDecoder().decode([ClipboardFlavor].self, from: json) == [.text])
    }
}

// MARK: Undo

@MainActor struct ClipboardUndoTests {
    @Test func deleteKeepsTheBlobUntilFinalised() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text("a"), source: nil))
        rig.store.add(text("b"), source: nil)
        let undo = ClipboardUndo(store: rig.store, window: .seconds(60))
        #expect(undo.delete(id: a.id) == 1)
        #expect(rig.store.items.map(\.preview) == ["b"])
        let blob = rig.directory.appendingPathComponent(a.blob)
        #expect(FileManager.default.fileExists(atPath: blob.path))
        // The index on disk no longer lists it.
        let index = try String(contentsOf: rig.directory.appendingPathComponent("index.json"), encoding: .utf8)
        #expect(!index.contains(a.id.uuidString))
        undo.finalize()
        #expect(!FileManager.default.fileExists(atPath: blob.path))
        #expect(undo.pending == nil)
        #expect(undo.undo() == nil)
    }

    @Test func undoRestoresTheEntryInPlace() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("c"), source: nil)
        let b = try #require(rig.store.add(text("b"), source: nil))
        rig.store.add(text("a"), source: nil)
        let undo = ClipboardUndo(store: rig.store, window: .seconds(60))
        undo.delete(id: b.id)
        #expect(rig.store.items.map(\.preview) == ["a", "c"])
        #expect(undo.undo()?.id == b.id)
        #expect(rig.store.items.map(\.preview) == ["a", "b", "c"])
        #expect(rig.store.plainText(for: rig.store.items[1]) == "b")
        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        #expect(reopened.items.map(\.preview) == ["a", "b", "c"])
    }

    @Test func aSecondDeleteFinalisesTheFirst() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text("a"), source: nil))
        let b = try #require(rig.store.add(text("b"), source: nil))
        let undo = ClipboardUndo(store: rig.store, window: .seconds(60))
        undo.delete(id: a.id)
        undo.delete(id: b.id)
        #expect(!FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent(a.blob).path))
        #expect(FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent(b.blob).path))
        #expect(undo.undo()?.id == b.id)
        #expect(rig.store.items.map(\.preview) == ["b"])
    }

    @Test func theWindowEndsByItself() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text("a"), source: nil))
        let undo = ClipboardUndo(store: rig.store, window: .milliseconds(20))
        undo.delete(id: a.id)
        for _ in 0..<100 where undo.pending != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(undo.pending == nil)
        #expect(!FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent(a.blob).path))
    }

    @Test func panelDeleteShowsTheToastAndCloseFinalises() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text("a"), source: nil))
        rig.store.add(text("b"), source: nil)
        let model = ClipboardPanelModel(store: rig.store)
        model.selectedID = a.id
        model.handle(.delete)
        #expect(model.footerText == "Deleted · Undo ⌘Z")
        #expect(model.rows.map(\.preview) == ["b"])
        model.handle(.undo)
        #expect(model.rows.map(\.preview) == ["b", "a"])
        #expect(model.selectedID == a.id)
        #expect(model.footerText == "2 kept · 0 pinned")
        model.handle(.delete)
        model.tearDown()
        #expect(!FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent(a.blob).path))
    }
}

// MARK: Key map (design spec 6.4)

struct ClipboardKeyMapTests {
    func key(_ code: UInt32, _ flags: NSEvent.ModifierFlags = [], chars: String? = nil,
             editing: Bool = false, actions: Bool = false) -> PanelKey? {
        ClipboardKeyMap.key(keyCode: UInt16(code), flags: flags, characters: chars,
                            context: ClipboardKeyContext(editing: editing, actionsOpen: actions))
    }

    @Test func browsingKeys() {
        #expect(key(KeyCode.upArrow) == .up)
        #expect(key(KeyCode.downArrow) == .down)
        #expect(key(KeyCode.upArrow, .option) == .previousSection)
        #expect(key(KeyCode.downArrow, .option) == .nextSection)
        #expect(key(KeyCode.returnKey) == .paste)
        #expect(key(76) == .paste)
        #expect(key(KeyCode.returnKey, .shift) == .pastePlain)
        #expect(key(KeyCode.returnKey, .command) == .copyOnly)
        #expect(key(KeyCode.returnKey, [.command, .shift]) == nil)
        #expect(key(KeyCode.p, .command) == .togglePin)
        #expect(key(KeyCode.delete, .command) == .delete)
        #expect(key(KeyCode.z, .command) == .undo)
        #expect(key(KeyCode.k, .command) == .actions)
        #expect(key(KeyCode.y, .command) == .zoom)
        #expect(key(KeyCode.e, .command) == .edit)
        #expect(key(KeyCode.o, .command) == .open)
        #expect(key(KeyCode.r, .command) == .reveal)
        #expect(key(KeyCode.tab) == .nextChip)
        #expect(key(KeyCode.tab, .shift) == .previousChip)
        #expect(key(KeyCode.escape) == .escape)
    }

    @Test func digitsPasteOrCopyFormats() {
        for (index, code) in ClipboardKeyMap.digitCodes.enumerated() {
            #expect(key(UInt32(code), .command) == .quickPaste(index + 1))
        }
        #expect(key(18, [.command, .option]) == .copyColorFormat(1))
        #expect(key(23, [.command, .option]) == .copyColorFormat(5))
        #expect(key(22, [.command, .option]) == nil)   // only five formats
        #expect(key(18) == nil)   // a plain digit is typed into the field
    }

    @Test func typingGoesToTheField() {
        #expect(key(KeyCode.a, chars: "a") == nil)
        #expect(key(KeyCode.delete) == nil)
        #expect(key(KeyCode.leftArrow) == nil)
    }

    @Test func editingLetsTheEditorHaveKeys() {
        #expect(key(KeyCode.returnKey, .command, editing: true) == .pasteEdited)
        #expect(key(KeyCode.escape, editing: true) == .escape)
        #expect(key(KeyCode.returnKey, editing: true) == nil)
        #expect(key(KeyCode.upArrow, editing: true) == nil)
        #expect(key(KeyCode.z, .command, editing: true) == nil)
        #expect(key(KeyCode.e, .command, editing: true) == .edit)
    }

    @Test func actionPanelTakesTypingAndArrows() {
        #expect(key(KeyCode.downArrow, actions: true) == .down)
        #expect(key(KeyCode.returnKey, actions: true) == .paste)
        #expect(key(KeyCode.escape, actions: true) == .escape)
        #expect(key(KeyCode.delete, actions: true) == .actionBackspace)
        #expect(key(KeyCode.c, chars: "c", actions: true) == .actionType("c"))
        #expect(key(KeyCode.k, .command, actions: true) == .actions)
        #expect(key(KeyCode.p, .command, chars: "p", actions: true) == .ignore)
        #expect(key(KeyCode.leftArrow, chars: "\u{F702}", actions: true) == .ignore)
    }
}

// MARK: Panel model

@MainActor struct ClipboardPanelModelTests {
    typealias F = TimelineFixture

    func seededRig() -> (Rig, [ClipboardItem]) {
        let rig = Rig()
        var added: [ClipboardItem] = []
        added.append(rig.store.add(text("yesterday's"), source: nil, now: F.date(2026, 11, 30, 10))!)
        added.append(rig.store.add(text("pinned note"), source: nil, now: F.date(2026, 11, 30, 11))!)
        rig.store.setPinned(id: added[1].id, true)
        added.append(rig.store.add(text("#559286"), source: SourceApp(bundleID: nil, name: "Figma"), now: F.date(2026, 12, 1, 13))!)
        added.append(rig.store.add(text("just copied"), source: SourceApp(bundleID: nil, name: "Safari"), now: F.date(2026, 12, 1, 14))!)
        return (rig, added)
    }

    func model(_ rig: Rig) -> ClipboardPanelModel {
        ClipboardPanelModel(store: rig.store, now: { F.now }, calendar: F.calendar)
    }

    @Test func selectionStartsOnTheFirstUnpinnedItemOfToday() {
        let (rig, added) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        #expect(m.sections.map(\.title) == ["Pinned", "Today", "Yesterday"])
        #expect(m.selectedID == added[3].id)
        #expect(ClipboardPanelModel.initialSelection([], now: F.now, calendar: F.calendar) == nil)
    }

    @Test func movingAndSections() {
        let (rig, added) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        m.handle(.up)
        #expect(m.selectedID == added[1].id)   // the pinned row above
        m.handle(.nextSection)
        #expect(m.selectedID == added[3].id)
        m.handle(.nextSection)
        #expect(m.selectedID == added[0].id)
        m.handle(.previousSection)
        #expect(m.selectedID == added[3].id)
        m.handle(.down)
        #expect(m.selectedID == added[2].id)
        m.handle(.previousSection)
        #expect(m.selectedID == added[3].id)
    }

    @Test func quickPastePicksTheNthVisibleRow() {
        let (rig, added) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        var chosen: [(UUID, PanelKey)] = []
        m.onChoose = { chosen.append(($0.id, $1)) }
        m.handle(.quickPaste(1))
        m.handle(.quickPaste(3))
        m.handle(.quickPaste(9))
        #expect(chosen.map(\.0) == [added[1].id, added[2].id])
        #expect(chosen.allSatisfy { $0.1 == .paste })
    }

    @Test func escapeLeavesEditThenClearsThenCloses() {
        let (rig, _) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        var closed = 0
        m.handlers.close = { closed += 1 }
        m.handle(.edit)
        #expect(m.isEditing)
        #expect(m.editText == "just copied")
        m.handle(.escape)
        #expect(!m.isEditing && closed == 0)
        m.query = "copied"
        m.handle(.escape)
        #expect(m.query.isEmpty && closed == 0)
        m.handle(.escape)
        #expect(closed == 1)
    }

    @Test func editedTextIsPastedThroughTheHandler() {
        let (rig, _) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        var pasted: [String] = []
        m.handlers.pasteText = { pasted.append($0) }
        m.handle(.pasteEdited)   // not editing: nothing
        m.handle(.edit)
        m.editText = "just copied, edited"
        m.handle(.pasteEdited)
        #expect(pasted == ["just copied, edited"])
        #expect(rig.store.items.count == 4)   // not stored as a new item
    }

    @Test func colourFormatsCopyThroughTheHandler() {
        let (rig, added) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        var copies: [PasteContent] = []
        m.handlers.copy = { content, _ in copies.append(content) }
        m.handle(.copyColorFormat(1))   // "just copied" is not a colour
        m.selectedID = added[2].id
        m.handle(.copyColorFormat(2))
        m.handle(.copyColorFormat(1))
        #expect(copies == [.text("rgb(85, 146, 134)"), .text("#559286")])
    }

    @Test func chipsFilterAndTabCycles() {
        let (rig, added) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        m.handle(.nextChip)
        #expect(m.chip == .text)
        m.chip = .colors
        #expect(m.rows.map(\.id) == [added[2].id])
        #expect(m.selectedID == added[2].id)
        m.handle(.previousChip)
        #expect(m.chip == .files)
        #expect(m.rows.isEmpty)
    }

    @Test func actionPanelEntriesFollowTheFlavour() {
        let (rig, added) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        m.selectedID = added[2].id
        m.handle(.actions)
        #expect(m.actions.isOpen)
        let titles = m.actions.entries.map(\.title)
        #expect(titles.contains("Copy as Hex") && titles.contains("Copy as Display P3"))
        #expect(titles.last == "Clear history…")
        #expect(m.actions.footnote == "Never recorded from Passwords, 1Password… Edit")
        m.handle(.actionType("p3"))
        #expect(m.actions.filtered.map(\.title) == ["Copy as Display P3"])
        m.handle(.escape)
        #expect(!m.actions.isOpen)
    }

    @Test func clearHistoryEntryUsesTheHandler() {
        let (rig, _) = seededRig()
        defer { rig.cleanUp() }
        let m = model(rig)
        var cleared = 0
        m.handlers.clearHistory = { cleared += 1 }
        m.handle(.actions)
        m.handle(.actionType("clear"))
        m.handle(.paste)
        #expect(cleared == 1)
        #expect(!m.actions.isOpen)
    }

    @Test func pinCapIsAToast() {
        var limits = ClipboardStoreLimits()
        limits.maxPinned = 1
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        let a = rig.store.add(text("a"), source: nil)!
        rig.store.add(text("b"), source: nil)
        rig.store.setPinned(id: a.id, true)
        let m = ClipboardPanelModel(store: rig.store)
        m.selectedID = m.rows.first { !$0.isPinned }?.id
        m.handle(.togglePin)
        #expect(m.footerText == "You can pin up to 1 items.")
    }

    /// Opening the panel, arrowing through the history and pressing Esc never touches the
    /// pasteboard (design spec 9) and makes no network request with link icons off.
    @Test func browsingLeavesAPrivatePasteboardUnchanged() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        for i in 0..<50 { rig.store.add(text(i % 3 == 0 ? "https://example.com/\(i)" : "item \(i)"), source: nil) }
        let board = NSPasteboard(name: NSPasteboard.Name("qalm.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("before", forType: .string)
        let before = board.changeCount
        let model = ClipboardPanelModel(store: rig.store)
        var fetches = 0
        model.fetchLinkInfo = { _ in fetches += 1; return nil }
        model.linkIconsEnabled = { false }
        model.handlers.close = {}
        for _ in 0..<50 { model.handle(.down) }
        for _ in 0..<10 { model.handle(.up) }
        model.handle(.nextChip)
        model.handle(.escape)
        model.tearDown()
        #expect(board.changeCount == before)
        #expect(board.string(forType: .string) == "before")
        #expect(fetches == 0)
    }

    @Test func linkMetadataWaitsForTheDwellAndTheSetting() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("https://apple.com/macos"), source: nil)
        let model = ClipboardPanelModel(store: rig.store)
        var fetched: [URL] = []
        model.fetchLinkInfo = { url in fetched.append(url); return LinkInfo(title: "macOS", icon: nil) }
        model.linkIconsEnabled = { true }
        model.loadDetail()
        #expect(fetched.isEmpty)   // not before 400 ms
        for _ in 0..<100 where model.linkInfo.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fetched == [URL(string: "https://apple.com/macos")!])
        #expect(model.linkInfo["https://apple.com/macos"]?.title == "macOS")
        model.tearDown()
        #expect(model.linkInfo.isEmpty)
    }
}

// MARK: Pure helpers

@MainActor struct ClipboardHelperTests {
    @Test func placementCentresThenRemembers() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let size = NSSize(width: 860, height: 540)
        let first = ClipboardPlacement.frame(saved: nil, visible: visible, defaultSize: size, minimumSize: NSSize(width: 640, height: 400))
        #expect(first.size == size)
        #expect(first.midX == visible.midX)
        #expect(abs(first.midY - 875 * 0.62) < 0.5)
        let saved = NSRect(x: 100, y: 100, width: 700, height: 450)
        #expect(ClipboardPlacement.frame(saved: saved, visible: visible, defaultSize: size, minimumSize: NSSize(width: 640, height: 400)) == saved)
        // Mostly off this display: back to the default.
        let off = NSRect(x: 1300, y: 100, width: 700, height: 450)
        #expect(ClipboardPlacement.frame(saved: off, visible: visible, defaultSize: size, minimumSize: NSSize(width: 640, height: 400)) == first)
        // Partly off: pulled back on screen.
        let edge = NSRect(x: 900, y: 100, width: 700, height: 450)
        #expect(ClipboardPlacement.frame(saved: edge, visible: visible, defaultSize: size, minimumSize: NSSize(width: 640, height: 400)).maxX == 1440)
    }

    @Test func detailHidesBelow720() {
        #expect(ClipboardPanelView.showsDetail(width: 860))
        #expect(ClipboardPanelView.showsDetail(width: 720))
        #expect(!ClipboardPanelView.showsDetail(width: 719))
    }

    @Test func actionHelpers() {
        #expect(ClipboardActions.markdownLink(url: "https://apple.com/macos", title: nil) == "[apple.com](https://apple.com/macos)")
        #expect(ClipboardActions.markdownLink(url: "https://a.com", title: "A [b]") == "[A [b\\]](https://a.com)")
        #expect(ClipboardActions.oneLine("  a\n\n b \n c") == "a b c")
        #expect(ClipboardActions.json("{\"b\":1,\"a\":[1,2]}", pretty: false) == "{\"b\":1,\"a\":[1,2]}"
                || ClipboardActions.json("{\"b\":1,\"a\":[1,2]}", pretty: false) == "{\"a\":[1,2],\"b\":1}")
        #expect(ClipboardActions.json("{\"b\":1}", pretty: true) == "{\n  \"b\" : 1\n}")
        #expect(ClipboardActions.registrableHost("www.apple.com") == "apple.com")
        #expect(ClipboardActions.registrableHost("news.bbc.co.uk") == "bbc.co.uk")
        #expect(ClipboardActions.registrableHost("developer.apple.com") == "apple.com")
    }

    @Test func descriptorsPerFlavour() {
        typealias F = TimelineFixture
        func ids(_ flavor: ClipboardFlavor, kind: ClipboardItem.Kind = .text, json: Bool = false) -> [ClipboardActions.ID] {
            ClipboardActions.descriptors(for: F.item("x", date: F.now, kind: kind, flavor: flavor), isJSON: json).map(\.id)
        }
        #expect(ids(.link).contains(.copyMarkdownLink) && ids(.link).contains(.open) && ids(.link).contains(.copyHost))
        #expect(ids(.code, json: true).contains(.copyMinified) && ids(.code, json: true).contains(.copyPretty))
        #expect(!ids(.code).contains(.copyMinified))
        #expect(ids(.image, kind: .image).contains(.saveImage) && ids(.image, kind: .image).contains(.textFromImage))
        #expect(!ids(.image, kind: .image).contains(.pastePlain))
        #expect(ids(.files, kind: .files).contains(.reveal) && ids(.files, kind: .files).contains(.copyPaths))
        #expect(ids(.text).contains(.edit))
        #expect(ids(.email).contains(.compose))
        #expect(ClipboardActions.descriptors(for: nil, isJSON: false).map(\.id) == [.editExclusions, .clearHistory])
        let delete = ClipboardActions.descriptors(for: F.item("x", date: F.now), isJSON: false).first { $0.id == .delete }
        #expect(delete?.role == .destructive)
    }

    @Test func panelText() {
        #expect(ClipboardPanelText.privacyFootnote(excluded: ClipboardFilter.defaultExcludedBundleIDs)
                == "Never recorded from Passwords, 1Password… Edit")
        #expect(ClipboardPanelText.privacyFootnote(excluded: ["com.apple.Passwords"]) == "Never recorded from Passwords Edit")
        let s = ClipboardPanelText.stats("one two\nthree  four\n")
        #expect(s.characters == 20 && s.words == 4 && s.lines == 3)
        #expect(ClipboardPanelText.stats("").lines == 0)
        #expect(ClipboardPanelText.usedText(nil) == "Not yet")
        #expect(ClipboardPanelText.usedText(3) == "3 times")
        #expect(ClipboardPanelText.actionBarHints.map(\.action) == ["Plain", "Copy"])
        typealias F = TimelineFixture
        var image = F.item("Image", date: F.now, kind: .image, flavor: .image, source: "Preview")
        image.pixelWidth = 1440
        image.pixelHeight = 900
        image.useCount = 3
        #expect(ClipboardPanelText.title(for: image) == "Image 1440 × 900")
        let grid = ClipboardPanelText.metadata(for: image, detail: nil, now: F.now, calendar: F.calendar,
                                               locale: Locale(identifier: "en_GB"))
        #expect(grid.map(\.0) == ["Source", "Copied", "Type", "Size", "Used", "Pixels"])
        #expect(grid.map(\.1) == ["Preview", "14:06", "PNG image", "10 bytes", "3 times", "1440 × 900"])
    }

    @Test func textAndCodeDisplayHelpers() {
        let long = String(repeating: "a", count: 12_000)
        #expect(TextPreview.visible(long, expanded: false).text.count == 10_000)
        #expect(TextPreview.visible(long, expanded: false).truncated)
        #expect(!TextPreview.visible(long, expanded: true).truncated)
        #expect(CodePreview.displayText("{\"a\":1}", language: "json") == "{\n  \"a\" : 1\n}")
        #expect(CodePreview.displayText("let a = 1", language: "swift") == "let a = 1")
        let parts = LinkPreview.parts(of: URL(string: "https://example.com:8080/a/b?q=1&r=two#top")!)
        #expect(parts.host == "example.com:8080")
        #expect(parts.pathLines == ["/a", "/b"])
        #expect(parts.query.map(\.0) == ["q", "r"] && parts.query.map(\.1) == ["1", "two"])
        #expect(parts.fragment == "top")
        #expect(NumberAlternates.alternates(for: "1,234").contains("0x4D2"))
    }
}

// MARK: Render smoke tests (one per preview)

@MainActor struct ClipboardPreviewRenderTests {
    func renders<V: View>(_ view: V, size: CGSize = CGSize(width: 520, height: 360)) -> Bool {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.clipboardOffscreen, true))
        return host.fittingSize.width > 0 && renderer.cgImage != nil
    }

    static func image() -> CGImage {
        let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        return context.makeImage()!
    }

    @Test func everyPreviewRenders() {
        #expect(renders(TextPreview(text: "Hello\nworld", expanded: false, onShowAll: {})))
        #expect(renders(RichTextPreview(attributed: RichTextPreview.attributed(Data("{\\rtf1 {\\b bold} plain}".utf8)), plain: "bold plain", showsPlain: .constant(false))))
        #expect(renders(CodePreview(code: ClassifierTests.swiftFunction, language: "swift")))
        #expect(renders(ColorPreview(color: RGBAColor(r: 0.3, g: 0.6, b: 0.5, a: 0.6)) { _ in }))
        #expect(renders(LinkPreview(url: URL(string: "https://apple.com/macos?x=1")!, info: LinkInfo(title: "macOS", icon: nil), linkIconsOn: true)))
        #expect(renders(ImagePreview(image: Self.image(), pixelWidth: 40, pixelHeight: 30)))
        #expect(renders(ImagePreview(image: nil, pixelWidth: nil, pixelHeight: nil)))
        let files = [ClipboardFileEntry(url: URL(fileURLWithPath: "/tmp"), size: nil, exists: true, isDirectory: true),
                     ClipboardFileEntry(url: URL(fileURLWithPath: "/nope/gone.pdf"), size: nil, exists: false, isDirectory: false)]
        #expect(renders(FilesPreview(files: files)))
        #expect(renders(HeroValuePreview(value: "1,234.5", flavor: .number)))
        #expect(renders(EditPreview(text: .constant("edit me"))))
        #expect(renders(ImageZoomView(image: Self.image(), title: "Image 40 × 30")))
        #expect(renders(MetadataGrid(rows: [("Source", "Safari"), ("Copied", "14:02"), ("Type", "Link")])))
    }

    @Test func wholePanelLaysOutAtMinimumAndDefaultSizes() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("#559286"), source: nil)
        rig.store.add(text(ClassifierTests.swiftFunction), source: nil)
        let model = ClipboardPanelModel(store: rig.store)
        for size in [ClipboardPanelView.defaultSize, ClipboardPanelView.minimumSize] {
            let host = NSHostingView(rootView: ClipboardPanelView(model: model))
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width >= ClipboardPanelView.minimumSize.width)
        }
        model.tearDown()
    }
}

// MARK: Full text, pinned bytes, "Copy as file", panel writes

@MainActor struct ClipboardFullTextAndFilesTests {
    private static let longURL = "https://example.com/" + String(repeating: "a", count: 4096) + "?q=1"

    /// The preview stops at 200 characters: open and copy must use the whole link.
    @Test func openAndCopyOnALongLinkUseTheWholeLink() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let item = try #require(rig.store.add(text(Self.longURL), source: nil))
        #expect(item.flavor == .link)
        #expect(item.preview.count < Self.longURL.count)
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.selectedID = item.id
        var opened: [URL] = []
        var copied: [PasteContent] = []
        model.handlers.open = { opened.append($0) }
        model.handlers.copy = { content, _ in copied.append(content) }
        model.run(.open)
        model.run(.copyValue)
        model.run(.copyMarkdownLink)
        #expect(opened.map(\.absoluteString) == [Self.longURL])
        #expect(copied.first == .text(Self.longURL))
        #expect(copied.last == .text(ClipboardActions.markdownLink(url: Self.longURL, title: nil)))
    }

    /// Pinned items can't be evicted, so they must not count against the history's byte cap.
    @Test func manyLargePinnedItemsStillLetNewCopiesRecord() throws {
        var limits = ClipboardStoreLimits()
        limits.maxTotalBytes = 1000
        limits.maxPinnedBytes = 100_000
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        for i in 0..<100 {
            let item = try #require(rig.store.add(text(String(repeating: "p", count: 600) + " \(i)"), source: nil))
            #expect(rig.store.setPinned(id: item.id, true))
        }
        #expect(rig.store.pinnedBytes > limits.maxTotalBytes)
        #expect(rig.store.add(text("new copy"), source: nil) != nil)
        #expect(rig.store.items.first?.preview == "new copy")
        #expect(rig.store.pinnedCount == 100)
    }

    @Test func pinningStopsAtThePinnedByteBudget() throws {
        var limits = ClipboardStoreLimits()
        limits.maxPinnedBytes = 1000
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        let a = try #require(rig.store.add(text(String(repeating: "a", count: 600)), source: nil))
        let b = try #require(rig.store.add(text(String(repeating: "b", count: 600)), source: nil))
        #expect(rig.store.setPinned(id: a.id, true))
        #expect(!rig.store.setPinned(id: b.id, true))
        let model = ClipboardPanelModel(store: rig.store)
        defer { model.tearDown() }
        model.selectedID = b.id
        model.handle(.togglePin)
        #expect(model.status == "Pinned items are using all their space. Unpin something first.")
    }

    @Test func copyAsFileUsesAFreshPrivateFileAndClearHistoryRemovesIt() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let png = FakePasteboard.pngData()
        let item = try #require(rig.store.add(CapturedContent(kind: .image, data: png, plain: nil,
                                                               preview: "Image", detail: "4×3"), source: nil))
        let first = try #require(rig.store.temporaryImageFile(for: item))
        let second = try #require(rig.store.temporaryImageFile(for: item))
        #expect(first != second)                                   // same size, never the same file
        #expect(first.lastPathComponent == "Image 4x3.png")
        #expect(try Data(contentsOf: first) == png)
        #expect(first.path.hasPrefix(rig.store.temporaryDirectory.path))
        let folder = first.deletingLastPathComponent().path
        let mode = try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        rig.store.clearUnpinned()
        #expect(!FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
        #expect(!FileManager.default.fileExists(atPath: second.deletingLastPathComponent().path))
    }

    /// The file the clipboard points to now survives Clear History and the day-old sweep.
    @Test func theImageFileOnTheClipboardIsKept() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let item = try #require(rig.store.add(CapturedContent(kind: .image, data: FakePasteboard.pngData(), plain: nil,
                                                               preview: "Image", detail: "4×3"), source: nil))
        let onClipboard = try #require(rig.store.temporaryImageFile(for: item))
        let other = try #require(rig.store.temporaryImageFile(for: item))
        let urls = [onClipboard]
        rig.store.clipboardFileURLs = { urls }
        rig.store.clearUnpinned()
        #expect(FileManager.default.fileExists(atPath: onClipboard.path))
        #expect(!FileManager.default.fileExists(atPath: other.path))

        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86_400)],
                                              ofItemAtPath: onClipboard.deletingLastPathComponent().path)
        let relaunched = ClipboardStore(directory: rig.directory)
        relaunched.clipboardFileURLs = { urls }
        relaunched.load()
        #expect(FileManager.default.fileExists(atPath: onClipboard.path))
    }

    @Test func copiedImageFilesGoAfterADay() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let item = try #require(rig.store.add(CapturedContent(kind: .image, data: FakePasteboard.pngData(), plain: nil,
                                                               preview: "Image", detail: "4×3"), source: nil))
        let old = try #require(rig.store.temporaryImageFile(for: item))
        let fresh = try #require(rig.store.temporaryImageFile(for: item))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86_400)],
                                              ofItemAtPath: old.deletingLastPathComponent().path)
        let relaunched = ClipboardStore(directory: rig.directory)
        relaunched.load()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))  // still fresh: kept
        #expect(relaunched.items.count == 1)                         // the history itself is untouched
    }

    /// The panel's writes still round-trip after moving to local-only writes.
    @Test func panelWritesRoundTripOnAPrivatePasteboard() {
        let board = NSPasteboard(name: NSPasteboard.Name("dev.qalm.tests.clipboard.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let system = SystemPasteboard(board)
        #expect(system.write(.text("hello")) == board.changeCount)
        #expect(system.string() == "hello")
        let urls = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b.txt")]
        _ = system.write(.files(urls))
        #expect(system.fileURLs() == urls)
    }

    @Test func aFailedImageSaveSaysSo() throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let notice = ClipboardPanelController.writeImage(Data([1, 2, 3]),
                                                         to: directory.appendingPathComponent("missing/Image.png"))
        #expect(notice?.id == ClipboardPanelController.saveFailedNoticeID)
        #expect(notice?.title == "Image not saved")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let saved = ClipboardPanelController.writeImage(Data([1, 2, 3]), to: directory.appendingPathComponent("Image.png"))
        #expect(saved == nil)
    }
}
