import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmClipboard

// MARK: Fakes and helpers

@MainActor final class FakePasteboard: PasteboardAccess {
    var changeCount = 1
    var declared: [String] = []
    var types: [String] { typeReads += 1; return declared }
    var datas: [String: Data] = [:]
    var text: String?
    var urls: [URL] = []
    private(set) var written: [PasteContent] = []
    private(set) var typeReads = 0

    private func reset() {
        changeCount += 1
        datas = [:]
        text = nil
        urls = []
        declared = []
    }

    func copyText(_ value: String, extraTypes: [String] = []) {
        reset()
        text = value
        declared = ["public.utf8-plain-text"] + extraTypes
    }

    func copyImage() {
        reset()
        datas[PasteboardTypes.png] = FakePasteboard.pngData()
        declared = [PasteboardTypes.png]
    }

    func copyFiles(_ files: [URL]) {
        reset()
        urls = files
        declared = [PasteboardTypes.fileURL]
    }

    func copyRich(rtf: String, plain: String) {
        reset()
        datas[PasteboardTypes.rtf] = Data(rtf.utf8)
        text = plain
        declared = [PasteboardTypes.rtf, "public.utf8-plain-text"]
    }

    func data(for type: String) -> Data? { datas[type] }
    func string() -> String? { text }
    func fileURLs() -> [URL] { urls }

    /// A copy that puts several types on the pasteboard at once, in order (`public.utf8-plain-text`
    /// becomes the string).
    func copyTypes(_ types: [(String, Data)]) {
        reset()
        for (type, data) in types {
            declared.append(type)
            if type == PasteboardTypes.string { text = String(decoding: data, as: UTF8.self) } else { datas[type] = data }
        }
    }

    func write(_ content: PasteContent) -> Int {
        written.append(content)
        if case .files(let files) = content.primary {
            copyFiles(files)
        } else {
            copyTypes((content.representations ?? []).map { ($0.type, $0.data) })
        }
        return changeCount
    }

    static func pngData() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    private var handlers: [UInt64: @MainActor () -> Void] = [:]
    private var next: UInt64 = 0

    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        next += 1
        let id = next
        handlers[id] = onChange
        return ObservationToken { [weak self] in
            Task { @MainActor in self?.handlers[id] = nil }
        }
    }

    var observerCount: Int { handlers.count }

    func change(_ body: (FakePower) -> Void) {
        body(self)
        handlers.values.forEach { $0() }
    }
}

func makeTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("qalm-clipboard-tests-\(UUID().uuidString)", isDirectory: true)
    return url
}

func text(_ value: String) -> CapturedContent {
    CapturedContent(kind: .text, data: Data(value.utf8), plain: nil, preview: value.clipboardPreview, detail: nil)
}

@MainActor struct Rig {
    let directory = makeTempDirectory()
    let pasteboard = FakePasteboard()
    let power = FakePower()
    let guardian = PasteboardGuard()
    let store: ClipboardStore
    let monitor: ClipboardMonitor
    let frontmost = Box<SourceApp?>(SourceApp(bundleID: "com.example.editor", name: "Editor"))
    let excluded = Box<[String]>(ClipboardFilter.defaultExcludedBundleIDs)
    let idleSeconds = Box<TimeInterval?>(0)

    init(limits: ClipboardStoreLimits = ClipboardStoreLimits()) {
        store = ClipboardStore(directory: directory, limits: limits)
        store.load()
        let front = frontmost, excl = excluded, idle = idleSeconds
        monitor = ClipboardMonitor(
            pasteboard: pasteboard, store: store, pasteboardGuard: guardian, power: power,
            excludedBundleIDs: { excl.value }, frontmostApp: { front.value },
            idleSeconds: { idle.value }, pipeline: InlineCapturePipeline(), log: Log())
        monitor.start()
    }

    /// Another app comes to the front, as `NSWorkspace` reports it.
    func activate(_ app: SourceApp?) {
        frontmost.value = app
        monitor.appDidActivate(app)
    }

    func cleanUp() {
        monitor.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

// MARK: Filters

@MainActor struct FilterTests {
    @Test func blockedTypesAreDetected() {
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                     "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
                     "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping"] {
            #expect(ClipboardFilter.declaresBlockedType(["public.utf8-plain-text", type]))
        }
        #expect(!ClipboardFilter.declaresBlockedType(["public.utf8-plain-text", "public.rtf"]))
    }

    @Test func excludedAppsAreMatchedByBundleID() {
        let list = ClipboardFilter.defaultExcludedBundleIDs
        #expect(list.contains("com.apple.Passwords"))
        #expect(ClipboardFilter.isExcluded(bundleID: "com.1password.1password", excluded: list))
        #expect(!ClipboardFilter.isExcluded(bundleID: "com.apple.TextEdit", excluded: list))
        #expect(!ClipboardFilter.isExcluded(bundleID: nil, excluded: list))
    }

    @Test func concealedTransientAndAutoGeneratedAreNeverRecorded() {
        let rig = Rig()
        defer { rig.cleanUp() }
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                     "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"] {
            rig.pasteboard.copyText("hunter2", extraTypes: [type])
            rig.monitor.tick()
        }
        #expect(rig.store.items.isEmpty)
    }

    @Test func excludedFrontmostAppIsNotRecorded() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.activate(SourceApp(bundleID: "com.bitwarden.desktop", name: "Bitwarden"))
        rig.pasteboard.copyText("secret")
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
        rig.activate(SourceApp(bundleID: "com.apple.TextEdit", name: "TextEdit"))
        rig.pasteboard.copyText("fine")
        rig.monitor.tick()
        #expect(rig.store.items.count == 1)
    }

    @Test func oversizeTextIsSkipped() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyText(String(repeating: "a", count: ClipboardLimits.maxTextBytes + 1))
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
        rig.pasteboard.copyText("   \n ")
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
    }
}

// MARK: Monitor

@MainActor struct MonitorTests {
    @Test func textImageAndFileAreRecordedInOrder() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyText("hello world")
        rig.monitor.tick()
        rig.pasteboard.copyImage()
        rig.monitor.tick()
        rig.pasteboard.copyFiles([URL(fileURLWithPath: "/tmp/report.pdf")])
        rig.monitor.tick()
        let kinds = rig.store.items.map(\.kind)
        #expect(kinds == [.files, .image, .text])
        #expect(rig.store.items[0].preview == "report.pdf")
        #expect(rig.store.items[1].detail == "4×3")
    }

    @Test func richTextKeepsPlainCompanion() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyRich(rtf: "{\\rtf1 hi}", plain: "hi there")
        rig.monitor.tick()
        let item = try! #require(rig.store.items.first)
        #expect(item.kind == .richText)
        #expect(rig.store.plainText(for: item) == "hi there")
        #expect(rig.store.pasteContent(for: item) == .rich(rtf: Data("{\\rtf1 hi}".utf8), plain: "hi there"))
    }

    @Test func ownWritesAreNotRecorded() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyText("from the user")
        rig.monitor.tick()
        let count = rig.pasteboard.write(.text("picked from history"))
        rig.guardian.markOwnWrite(changeCount: count)
        rig.monitor.tick()
        #expect(rig.store.items.count == 1)
        #expect(rig.store.items[0].preview == "from the user")
        // The next real copy still works.
        rig.pasteboard.copyText("later")
        rig.monitor.tick()
        #expect(rig.store.items.count == 2)
    }

    @Test func suspendedRecordingRecordsNothing() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let token = rig.guardian.suspendRecording()
        rig.pasteboard.copyText("during selection fallback")
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
        token.cancel()
    }

    @Test func unchangedCountReadsNothing() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyText("a")
        rig.monitor.tick()
        let reads = rig.pasteboard.typeReads
        rig.monitor.tick()
        rig.monitor.tick()
        #expect(rig.pasteboard.typeReads == reads)
        #expect(rig.store.items.count == 1)
    }

    @Test func identicalItemMovesToTheTopInsteadOfDuplicating() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyText("same")
        rig.monitor.tick()
        let first = rig.store.items[0]
        rig.pasteboard.copyText("same")
        rig.monitor.tick()
        #expect(rig.store.items.count == 1)
        #expect(rig.store.items[0].id == first.id)
        #expect(rig.store.items[0].date >= first.date)
        rig.pasteboard.copyText("other")
        rig.monitor.tick()
        rig.pasteboard.copyText("same")
        rig.monitor.tick()
        #expect(rig.store.items.map(\.preview) == ["same", "other"])
        #expect(rig.store.items[0].id == first.id)
    }
}

// MARK: Timer and power

@MainActor struct PowerTests {
    @Test func intervalFollowsPowerSource() {
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(rig.monitor.scheduledInterval == 0.5)
        rig.power.change { $0.source = .battery }
        #expect(rig.monitor.scheduledInterval == 1.0)
        rig.power.change { $0.isLowPowerMode = true }
        #expect(rig.monitor.scheduledInterval == 2.0)
        rig.power.change { $0.isLowPowerMode = false; $0.source = .ac }
        #expect(rig.monitor.scheduledInterval == 0.5)
    }

    @Test func timerStopsWhileLockedAndResumesOnUnlock() {
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(rig.monitor.hasTimer)
        rig.power.change { $0.isScreenAsleepOrLocked = true }
        #expect(!rig.monitor.hasTimer)
        #expect(rig.monitor.scheduledInterval == nil)
        rig.power.change { $0.isScreenAsleepOrLocked = false }
        #expect(rig.monitor.hasTimer)
    }

    @Test func changeWhileLockedIsCaughtOnUnlock() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.power.change { $0.isScreenAsleepOrLocked = true }
        rig.pasteboard.copyText("copied before unlock")
        #expect(rig.store.items.isEmpty)
        rig.power.change { $0.isScreenAsleepOrLocked = false }
        #expect(rig.store.items.count == 1)
    }

    @Test func stopRemovesTimerAndObserver() {
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(rig.power.observerCount == 1)
        rig.monitor.stop()
        #expect(!rig.monitor.hasTimer)
    }

    @Test func intervalTable() {
        #expect(ClipboardMonitor.interval(source: .ac, lowPower: false) == 0.5)
        #expect(ClipboardMonitor.interval(source: .battery, lowPower: false) == 1.0)
        #expect(ClipboardMonitor.interval(source: .ac, lowPower: true) == 2.0)
    }
}

// MARK: Store

@MainActor struct StoreTests {
    @Test func the501stUnpinnedItemEvictsTheOldest() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let first = rig.store.add(text("item 0"), source: nil)
        for i in 1...500 { rig.store.add(text("item \(i)"), source: nil) }
        #expect(rig.store.items.count == 500)
        #expect(!rig.store.items.contains { $0.id == first?.id })
        #expect(rig.store.items.first?.preview == "item 500")
        let blobs = try! FileManager.default.contentsOfDirectory(atPath: rig.directory.path)
        #expect(blobs.count == 501)   // 500 blobs + index.json
    }

    @Test func pinnedItemSurvivesEviction() {
        var limits = ClipboardStoreLimits()
        limits.maxUnpinned = 3
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        let pinned = rig.store.add(text("keep me"), source: nil)!
        #expect(rig.store.setPinned(id: pinned.id, true))
        for i in 0..<10 { rig.store.add(text("n\(i)"), source: nil) }
        #expect(rig.store.items.contains { $0.id == pinned.id })
        #expect(rig.store.unpinnedCount == 3)
        #expect(rig.store.items.filter { !$0.isPinned }.map(\.preview) == ["n9", "n8", "n7"])
    }

    @Test func totalBlobSizeNeverExceedsTheCap() {
        var limits = ClipboardStoreLimits()
        limits.maxTotalBytes = 1000
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        for i in 0..<20 {
            rig.store.add(text(String(repeating: Character(UnicodeScalar(65 + i)!), count: 300)), source: nil)
            #expect(rig.store.totalBytes <= 1000)
        }
        #expect(rig.store.items.count == 3)
        let onDisk = try! FileManager.default.contentsOfDirectory(atPath: rig.directory.path)
            .filter { $0 != "index.json" }
            .reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(
                atPath: rig.directory.appendingPathComponent($1).path)[.size] as? Int) ?? 0) }
        #expect(onDisk <= 1000)
    }

    @Test func pinnedCapIsEnforced() {
        var limits = ClipboardStoreLimits()
        limits.maxPinned = 2
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        let ids = (0..<3).map { rig.store.add(text("p\($0)"), source: nil)!.id }
        #expect(rig.store.setPinned(id: ids[0], true))
        #expect(rig.store.setPinned(id: ids[1], true))
        #expect(!rig.store.setPinned(id: ids[2], true))
        #expect(rig.store.pinnedCount == 2)
        #expect(rig.store.setPinned(id: ids[0], false))
        #expect(rig.store.setPinned(id: ids[2], true))
    }

    @Test func persistenceRoundTrip() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("one"), source: SourceApp(bundleID: "com.example.editor", name: "Editor"))
        let two = rig.store.add(text("two"), source: nil)!
        rig.store.setPinned(id: two.id, true)
        rig.store.add(CapturedContent(kind: .image, data: FakePasteboard.pngData(), plain: nil,
                                      preview: "Image", detail: "4×3"), source: nil)
        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        for (a, b) in zip(reopened.items, rig.store.items) {
            #expect(a.id == b.id && a.hash == b.hash && a.isPinned == b.isPinned && a.byteSize == b.byteSize)
            #expect(abs(a.date.timeIntervalSince(b.date)) < 0.001)
        }
        #expect(reopened.items.count == rig.store.items.count)
        #expect(reopened.items.map(\.kind) == [.image, .text, .text])
        let one = reopened.items[2]
        #expect(one.sourceName == "Editor")
        #expect(reopened.plainText(for: one) == "one")
        #expect(reopened.items[1].isPinned)
        #expect(reopened.data(for: reopened.items[0]) == FakePasteboard.pngData())
    }

    @Test func clearHistoryLeavesOnlyPinnedItemsOnDisk() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("a"), source: nil)
        let b = rig.store.add(text("b"), source: nil)!
        rig.store.add(text("c"), source: nil)
        rig.store.setPinned(id: b.id, true)
        rig.store.clearUnpinned()
        #expect(rig.store.items.map(\.preview) == ["b"])
        let files = Set(try! FileManager.default.contentsOfDirectory(atPath: rig.directory.path))
        #expect(files == ["index.json", b.blob])
        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        #expect(reopened.items.map(\.preview) == ["b"])
    }

    @Test func loadDropsMissingBlobsAndOrphans() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = rig.store.add(text("a"), source: nil)!
        rig.store.add(text("b"), source: nil)
        try FileManager.default.removeItem(at: rig.directory.appendingPathComponent(a.blob))
        try Data("x".utf8).write(to: rig.directory.appendingPathComponent("stray.bin"))
        let reopened = ClipboardStore(directory: rig.directory)
        reopened.load()
        #expect(reopened.items.map(\.preview) == ["b"])
        #expect(!FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent("stray.bin").path))
    }

    @Test func directoryIsPrivate() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let item = rig.store.add(text("x"), source: nil)!
        let attrs = try FileManager.default.attributesOfItem(atPath: rig.directory.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o700)
        let blobAttrs = try FileManager.default.attributesOfItem(
            atPath: rig.directory.appendingPathComponent(item.blob).path)
        #expect((blobAttrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func deleteAndTouch() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let a = rig.store.add(text("a"), source: nil)!
        rig.store.add(text("b"), source: nil)
        rig.store.touch(id: a.id)
        #expect(rig.store.items.map(\.preview) == ["a", "b"])
        rig.store.delete(id: a.id)
        #expect(rig.store.items.map(\.preview) == ["b"])
        #expect(!FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent(a.blob).path))
    }

    @Test func filesRoundTripToPasteContent() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyFiles([URL(fileURLWithPath: "/tmp/a b.txt"), URL(fileURLWithPath: "/tmp/c.txt")])
        rig.monitor.tick()
        let item = rig.store.items[0]
        #expect(item.detail == "2 files")
        #expect(rig.store.pasteContent(for: item) ==
                .files([URL(fileURLWithPath: "/tmp/a b.txt"), URL(fileURLWithPath: "/tmp/c.txt")]))
        #expect(rig.store.plainText(for: item) == "/tmp/a b.txt\n/tmp/c.txt")
    }
}

// MARK: Search

@MainActor struct SearchTests {
    @Test func pinnedFirstThenScoreThenRecency() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.store.add(text("invoice march"), source: SourceApp(bundleID: nil, name: "Notes"))
        let pinned = rig.store.add(text("zebra"), source: nil)!
        rig.store.add(text("invoice april"), source: SourceApp(bundleID: nil, name: "Safari"))
        rig.store.setPinned(id: pinned.id, true)
        #expect(ClipboardSearch.rank(rig.store.items, query: "").map(\.preview)
                == ["zebra", "invoice april", "invoice march"])
        #expect(ClipboardSearch.rank(rig.store.items, query: "invoice").map(\.preview)
                == ["invoice april", "invoice march"])
        #expect(ClipboardSearch.rank(rig.store.items, query: "safari").map(\.preview) == ["invoice april"])
        #expect(ClipboardSearch.rank(rig.store.items, query: "qqq").isEmpty)
    }
}
