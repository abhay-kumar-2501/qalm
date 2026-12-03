import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmClipboard

// Review fixes on the P1 clipboard PR: full-length secret scans, fail-closed extras, dedupe with
// volatile extras, age cleanup while paused, browser Copy Image.

// MARK: Secrets anywhere in an extra

@MainActor struct ClipboardFullScanTests {
    @Test func pipelineEncodesExtrasOffMain() throws {
        var content = text("fine")
        content.extras = [PasteboardRepresentation(type: html, data: data("<i>fine</i>"))]
        let prepared = try #require(RawCapture.content(content).prepare())
        let blob = try #require(prepared.extrasData)
        #expect(try PropertyListDecoder().decode([PasteboardRepresentation].self, from: blob) == content.extras)
        #expect(RawCapture.content(text("plain")).prepare()?.extrasData == nil)
    }

    /// The detector itself stops at 1 MiB; the filter scans every byte of a 10 MB extra.
    @Test func aTokenPastTheFirstMegabyteIsCaught() {
        let filler = String(repeating: "lorem ipsum ", count: 1_500_000 / 12)
        let page = data("<p>\(filler)</p><a href='?t=\(githubToken)'>x</a>")
        #expect(page.count > 1_500_000)
        var content = text("clean words")
        content.extras = [PasteboardRepresentation(type: html, data: page)]
        #expect(RawCapture.content(content).prepare() == nil)
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyTypes([(PasteboardTypes.string, data("clean words")), (html, page)])
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
        rig.store.flushPendingIndexWrite()
        #expect(!diskText(rig.directory).contains(githubToken))
        // A token cut by a window boundary is still found (windows overlap).
        let edge = ClipboardFilter.scanWindow - githubToken.utf8.count / 2
        let split = Data(repeating: 0x20, count: edge) + data(githubToken) + Data(repeating: 0x20, count: 10)
        #expect(ClipboardFilter.bytesLookSecret(split))
        #expect(!ClipboardFilter.bytesLookSecret(Data(repeating: 0x20, count: 2 * ClipboardFilter.scanWindow)))
    }

    /// Fail closed: the declared type does not matter, and UTF-16 text is read as UTF-16.
    @Test func everyExtraIsScannedWhateverItsTypeOrEncoding() throws {
        let token = githubToken
        let withBOM = Data([0xFF, 0xFE]) + (try #require("<p>\(token)</p>".data(using: .utf16LittleEndian)))
        let noBOM = try #require("<html><p>\(token)</p></html>".data(using: .utf16LittleEndian))
        let bigEndian = try #require("<p>\(token)</p>".data(using: .utf16BigEndian))
        for extra in [PasteboardRepresentation(type: html, data: withBOM),
                      PasteboardRepresentation(type: html, data: noBOM),
                      PasteboardRepresentation(type: html, data: bigEndian),
                      PasteboardRepresentation(type: PasteboardTypes.png, data: data("binary? \(token)"))] {
            #expect(ClipboardFilter.extraLooksSecret(extra), "\(extra.type)")
        }
        #expect(!ClipboardFilter.extraLooksSecret(PasteboardRepresentation(type: PasteboardTypes.png,
                                                                          data: FakePasteboard.pngData())))
        #expect(!ClipboardFilter.extraLooksSecret(PasteboardRepresentation(
            type: html, data: try #require("<p>hello there</p>".data(using: .utf16LittleEndian)))))
    }

    @Test func richTextIsJudgedByItsParsedText() {
        let rich = CapturedContent(kind: .richText, data: data("{\\rtf1 {\\b \(githubToken)}}"), plain: "clean",
                                   preview: "clean", detail: nil)
        #expect(RawCapture.content(rich).prepare() == nil)
    }

    /// When `SecretDetector`'s rules change, stored extras are scanned again on load.
    @Test func storedExtrasAreRescannedWhenTheDetectorChanges() throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        try data("hello there").write(to: directory.appendingPathComponent("\(id.uuidString).bin"))
        let extras = try #require(ClipboardStore.encodeExtras([PasteboardRepresentation(type: html,
                                                                                         data: data("<p>\(githubToken)</p>"))]))
        try extras.write(to: directory.appendingPathComponent("\(id.uuidString).types"))
        func index(detector: Int) -> Data {
            data("{\"items\":[{\"blob\":\"\(id.uuidString).bin\",\"extrasBlob\":\"\(id.uuidString).types\","
                 + "\"byteSize\":11,\"date\":786000000,\"hash\":\"abc\",\"id\":\"\(id.uuidString)\",\"isPinned\":true,"
                 + "\"kind\":\"text\",\"preview\":\"hello there\"}],\"version\":3,\"detectorVersion\":\(detector)}")
        }
        try index(detector: SecretDetector.version).write(to: directory.appendingPathComponent("index.json"))
        let current = ClipboardStore(directory: directory)
        current.load()
        #expect(current.items.count == 1)   // already screened with these rules: no rescan
        try index(detector: SecretDetector.version - 1).write(to: directory.appendingPathComponent("index.json"))
        let stale = ClipboardStore(directory: directory)
        stale.load()
        #expect(stale.items.isEmpty)   // pinned or not
        #expect(!diskText(directory).contains(githubToken))
    }
}

// MARK: Dedupe, pause, Copy Image

@MainActor struct ClipboardReviewBehaviourTests {
    /// Docs and others put fresh ids in their HTML on every copy: still one item, newest extras.
    @Test func volatileExtrasDoNotDefeatDedupe() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyTypes([(PasteboardTypes.string, data("same words")), (html, data("<b id=guid-1>same words</b>"))])
        rig.monitor.tick()
        rig.pasteboard.copyText("between")
        rig.monitor.tick()
        rig.pasteboard.copyTypes([(PasteboardTypes.string, data("same words")), (html, data("<b id=guid-22>same words</b>"))])
        rig.monitor.tick()
        #expect(rig.store.items.map(\.preview) == ["same words", "between"])
        let item = rig.store.items[0]
        #expect(rig.store.extras(for: item) == [PasteboardRepresentation(type: html, data: data("<b id=guid-22>same words</b>"))])
        let blob = rig.directory.appendingPathComponent(try #require(item.extrasBlob))
        let blobSize = try #require(try FileManager.default.attributesOfItem(atPath: blob.path)[.size] as? Int)
        #expect(item.byteSize == data("same words").count + blobSize)
        // Copied again without formatting: the stale extras go.
        rig.pasteboard.copyText("same words")
        rig.monitor.tick()
        #expect(rig.store.items[0].extrasBlob == nil)
        #expect(rig.store.items[0].byteSize == data("same words").count)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: rig.directory.path).filter { $0.hasSuffix(".types") }
        #expect(leftovers.isEmpty)
    }

    @Test func ageCleanupStillRunsWhilePaused() {
        var limits = ClipboardStoreLimits()
        limits.maxAge = 3600
        let rig = Rig(limits: limits)
        defer { rig.cleanUp() }
        rig.monitor.setPaused(true)
        // Bypass add's own age check by inserting with a recent time, then letting it age.
        rig.store.add(text("soon old"), source: nil, now: Date().addingTimeInterval(-3599))
        #expect(rig.store.items.count == 1)
        rig.store.limits.maxAge = 60
        rig.power.change { $0.source = .battery }   // a power change while paused
        #expect(rig.store.items.isEmpty)
        #expect(!rig.monitor.hasTimer)
    }

    /// A browser's Copy Image puts the image, its URL as text and an <img> tag: the image wins.
    @Test func copyImageFromABrowserStaysAnImage() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let png = FakePasteboard.pngData()
        rig.pasteboard.copyTypes([(PasteboardTypes.png, png), (PasteboardTypes.string, data("https://example.com/cat.png")),
                                  (html, data("<img src=\"https://example.com/cat.png\">"))])
        rig.monitor.tick()
        let image = try #require(rig.store.items.first)
        #expect(image.kind == .image)
        #expect(rig.store.extras(for: image).map(\.type) == [html, PasteboardTypes.string])
        #expect(ClipboardExtras.isImageCaption(text("A cat"), html: data("<meta charset=utf-8><img src=a.png alt=\"A cat\">")))
        // Real text next to a picture of it (Excel, Docs) stays text.
        rig.pasteboard.copyTypes([(PasteboardTypes.string, data("Region\tSales\nNorth\t12")), (PasteboardTypes.png, png)])
        rig.monitor.tick()
        #expect(rig.store.items.first?.kind == .text)
        #expect(!ClipboardExtras.isImageCaption(text("see https://example.com"), html: nil))
        #expect(!ClipboardExtras.isImageCaption(text("caption"), html: data("<p>caption and more</p><img src=a.png>")))
        #expect(ClipboardExtras.isImageCaption(text("https://example.com/cat.png"), html: nil))
    }
}

// MARK: Raw RTF is always scanned (security re-verification)

@MainActor struct ClipboardRawRTFScanTests {
    /// Mail, Pages and TextEdit links: the parsed text is "link", the token sits in the field URL.
    static var hyperlinkRTF: String {
        "{\\rtf1\\ansi {\\field{\\*\\fldinst HYPERLINK \"https://x.test/?t=\(githubToken)\"}{\\fldrslt link}}}"
    }
    /// Hidden text (`\v`) is dropped by the parse but stays in the bytes.
    static var hiddenRTF: String { "{\\rtf1\\ansi visible {\\v \(githubToken)} words}" }

    @Test func aTokenOnlyInTheRawRTFIsCaught() {
        for rtf in [Self.hyperlinkRTF, Self.hiddenRTF] {
            let parsed = NSAttributedString(rtf: data(rtf), documentAttributes: nil)?.string ?? ""
            if rtf == Self.hyperlinkRTF { #expect(!parsed.contains(githubToken)) }   // the parse hides the URL
            let rich = CapturedContent(kind: .richText, data: data(rtf), plain: parsed, preview: parsed.clipboardPreview, detail: nil)
            #expect(RawCapture.content(rich).prepare() == nil)
            #expect(ClipboardFilter.looksSecret(rich))
        }
        let rig = Rig()
        defer { rig.cleanUp() }
        for rtf in [Self.hyperlinkRTF, Self.hiddenRTF] {
            rig.pasteboard.copyTypes([(PasteboardTypes.rtf, data(rtf)), (PasteboardTypes.string, data("link"))])
            rig.monitor.tick()
        }
        #expect(rig.store.items.isEmpty)
        rig.store.flushPendingIndexWrite()
        #expect(!diskText(rig.directory).contains(githubToken))
    }

    @Test func oversizeRTFIsRefusedBeforeParsing() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.pasteboard.copyTypes([(PasteboardTypes.rtf, Data(repeating: 0x41, count: ClipboardLimits.maxTextBytes + 1))])
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
    }

    /// The version-bump rescan reads both blobs of a rich-text item, raw RTF included.
    @Test func rescanReadsTheRawRTFBlob() throws {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID()
        try data(Self.hyperlinkRTF).write(to: directory.appendingPathComponent("\(id.uuidString).bin"))
        try data("link").write(to: directory.appendingPathComponent("\(id.uuidString).txt"))
        try data("{\"items\":[{\"blob\":\"\(id.uuidString).bin\",\"plainBlob\":\"\(id.uuidString).txt\","
                 + "\"byteSize\":10,\"date\":786000000,\"hash\":\"abc\",\"id\":\"\(id.uuidString)\",\"isPinned\":false,"
                 + "\"kind\":\"richText\",\"preview\":\"link\"}],\"version\":3,\"detectorVersion\":\(SecretDetector.version - 1)}")
            .write(to: directory.appendingPathComponent("index.json"))
        let store = ClipboardStore(directory: directory)
        store.load()
        #expect(store.items.isEmpty)
        #expect(!diskText(directory).contains(githubToken))
    }

    /// Malformed UTF-16 (a lone surrogate) is decoded lossily and still scanned.
    @Test func malformedUTF16IsStillScanned() throws {
        var bytes = Data([0xFF, 0xFE, 0x00, 0xD8])   // BOM, then a lone high surrogate
        bytes += try #require("<p>\(githubToken)</p>".data(using: .utf16LittleEndian))
        #expect(ClipboardFilter.extraLooksSecret(PasteboardRepresentation(type: html, data: bytes)))
        #expect(ClipboardFilter.lossyUTF16(Data([0x41, 0x00, 0x42, 0x00]), littleEndian: true) == "AB")
    }
}
