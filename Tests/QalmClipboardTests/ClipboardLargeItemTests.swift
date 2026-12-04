import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmClipboard

/// Random pixels do not compress, so a small noisy image has a PNG far over a small limit.
/// The limit is passed to `prepare` so the tests stay cheap; the real limit is 10 MB.
private func noisyBitmap(side: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    if let bytes = rep.bitmapData { arc4random_buf(bytes, rep.bytesPerRow * side) }
    return rep
}

private let smallLimit = 40_000

struct LargeImageTests {
    @Test func anOverLimitPNGIsScaledDownNotDropped() throws {
        let big = try #require(noisyBitmap(side: 200).representation(using: .png, properties: [:]))
        try #require(big.count > smallLimit)
        let prepared = try #require(RawCapture.png(big).prepare(maxImageBytes: smallLimit))
        #expect(prepared.content.kind == .image)
        #expect(prepared.content.data.count <= smallLimit)
        let size = try #require(ClipboardStore.pixelSize(of: prepared.content.data))
        #expect(size.width < 200)
        #expect(size.width == size.height)   // aspect ratio kept
        // The same image is dropped when it cannot be scaled (the old behavior for every big PNG).
        #expect(RawCapture.png(Data(count: smallLimit + 1)).prepare(maxImageBytes: smallLimit) == nil)
    }

    @Test func hugePixelCountsAreScaledOrRefusedBeforeDecoding() throws {
        let png = try #require(noisyBitmap(side: 100).representation(using: .png, properties: [:]))
        // Over the working size: decoded no larger than it, even though the bytes would fit.
        let scaled = try #require(RawCapture.pngFitting(png, limit: 10_000_000, workingPixels: 2_500, rejectPixels: 10_000))
        let size = try #require(ClipboardStore.pixelSize(of: scaled))
        #expect(size.width * size.height <= 2_500)
        // Over the refusal size: nothing is decoded.
        #expect(RawCapture.pngFitting(png, limit: 10_000_000, workingPixels: 2_500, rejectPixels: 5_000) == nil)
    }

    @Test @MainActor func aSmallPNGIsKeptByteForByte() throws {
        let png = FakePasteboard.pngData()
        #expect(try #require(RawCapture.png(png).prepare()).content.data == png)
    }

    @Test func anOverLimitTIFFIsScaledDownToo() throws {
        let tiff = try #require(noisyBitmap(side: 200).tiffRepresentation)
        let prepared = try #require(RawCapture.tiff(tiff, fallback: nil).prepare(maxImageBytes: smallLimit))
        #expect(prepared.content.kind == .image)
        #expect(prepared.content.data.count <= smallLimit)
    }

    @Test func aJPEGBecomesAPNG() throws {
        let jpeg = try #require(noisyBitmap(side: 64).representation(using: .jpeg, properties: [:]))
        let prepared = try #require(RawCapture.tiff(jpeg, fallback: nil).prepare())
        #expect(prepared.content.kind == .image)
        #expect(prepared.content.detail == "64×64")
        #expect(prepared.content.data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func dataThatIsNotAnImageStillFallsBack() {
        #expect(RawCapture.png(Data(count: ClipboardLimits.maxImageBytes + 1)).prepare() == nil)
        #expect(RawCapture.tooLarge.prepare() == nil)
    }

    @Test func jpegAndHeicAreImageTypes() {
        #expect(ClipboardExtras.imageType(in: ["public.jpeg"]) == "public.jpeg")
        #expect(ClipboardExtras.imageType(in: ["public.heic", "public.jpeg"]) == "public.jpeg")
        #expect(ClipboardExtras.imageType(in: ["public.heic"]) == "public.heic")
        #expect(ClipboardExtras.imageType(in: ["public.tiff", "public.jpeg"]) == "public.tiff")
    }
}

@MainActor struct LargeCopyMonitorTests {
    /// An over-limit PNG is handed on to be scaled down off the main thread, not dropped.
    @Test func anOverLimitScreenshotIsPassedOnNotDropped() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let big = Data(count: ClipboardLimits.maxImageBytes + 1)
        rig.pasteboard.copyTypes([(PasteboardTypes.png, big)])
        #expect(rig.monitor.readRaw(types: [PasteboardTypes.png]) == .png(big))
    }

    @Test func aJPEGCopyIsRecorded() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let jpeg = try #require(noisyBitmap(side: 40).representation(using: .jpeg, properties: [:]))
        rig.pasteboard.copyTypes([(PasteboardTypes.jpeg, jpeg)])
        rig.monitor.tick()
        #expect(rig.store.items.first?.kind == .image)
    }

    @Test func aHugeImageIsSkippedAndReported() {
        let rig = Rig()
        defer { rig.cleanUp() }
        var reports = 0
        rig.monitor.onTooLarge = { reports += 1 }
        rig.pasteboard.copyTypes([(PasteboardTypes.png, Data(count: ClipboardLimits.maxImageInputBytes + 1))])
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
        #expect(reports == 1)
    }

    @Test func hugeTextAndRichTextAreReportedWithoutBecomingStrings() {
        let rig = Rig()
        defer { rig.cleanUp() }
        var reports = 0
        rig.monitor.onTooLarge = { reports += 1 }
        // Bytes only: a size check on the data must refuse this before any String is built.
        rig.pasteboard.copyTypes([(PasteboardTypes.rtf, Data(repeating: 0x41, count: ClipboardLimits.maxTextBytes + 1))])
        rig.monitor.tick()
        rig.pasteboard.copyText(String(repeating: "a", count: ClipboardLimits.maxTextBytes + 1))
        rig.monitor.tick()
        #expect(rig.store.items.isEmpty)
        #expect(reports == 2)
        rig.pasteboard.copyText("   \n ")   // blank is not "too large"
        rig.monitor.tick()
        #expect(reports == 2)
    }

    @Test func plainTextIsSizedFromItsBytes() {
        let rig = Rig()
        defer { rig.cleanUp() }
        var reports = 0
        rig.monitor.onTooLarge = { reports += 1 }
        rig.pasteboard.copyTypes([(PasteboardTypes.string, Data(repeating: 0x61, count: 10))])
        rig.pasteboard.datas[PasteboardTypes.string] = Data(repeating: 0x61, count: ClipboardLimits.maxTextBytes + 1)
        rig.pasteboard.text = nil
        rig.monitor.tick()
        #expect(reports == 1)
        #expect(rig.store.items.isEmpty)
    }
}

// MARK: "Show all"

@MainActor struct ShowAllTextTests {
    private func textViews(in view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
    }

    @Test func expandedTextIsAReadOnlySelectableTextView() throws {
        let big = String(repeating: "A line of copied text.\n", count: 48_000)   // about 1.1 MB
        let host = NSHostingView(rootView: TextPreview(text: big, expanded: true, onShowAll: {}))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 500)
        host.layoutSubtreeIfNeeded()
        let view = try #require(textViews(in: host).first)
        #expect(!view.isEditable)
        #expect(view.isSelectable)
        #expect(view.string.utf8.count == big.utf8.count)
    }

    @Test func itLooksLikeTheTextItReplaces() {
        let view = NSTextView(frame: .zero)
        FullTextView.configure(view)
        #expect(view.font == NSFont.preferredFont(forTextStyle: .body))
        #expect(view.textColor == .labelColor)   // dynamic: follows light and dark
        #expect(view.textContainerInset == .zero)
        #expect(view.textContainer?.lineFragmentPadding == 0)
        #expect(!view.drawsBackground)
    }

    @Test func theCollapsedViewStillOffersShowAll() {
        let host = NSHostingView(rootView: TextPreview(text: String(repeating: "x", count: 20_000),
                                                       expanded: false, onShowAll: {}))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 500)
        host.layoutSubtreeIfNeeded()
        #expect(textViews(in: host).isEmpty)
    }
}
