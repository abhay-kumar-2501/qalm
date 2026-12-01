import AppKit
import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmCapture

@MainActor @Suite struct OCRServiceOutputTests {
    private func ready() -> (Rig, FakeGrabber, FakeSelector, FakeRecognizer, FakeAnalyzer) {
        let rig = Rig()
        rig.permissions.statuses[.screenRecording] = .granted
        let grabber = FakeGrabber()
        grabber.image = makeImage(width: 2000, height: 1200)
        let selector = FakeSelector()
        selector.result = OCRSelection(region: CGRect(x: 100, y: 100, width: 400, height: 200), viewSize: CGSize(width: 1000, height: 600))
        let recognizer = FakeRecognizer()
        recognizer.lines = [OCRText.Line(text: "Hello", box: CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.05)),
                            OCRText.Line(text: "world", box: CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.05))]
        return (rig, grabber, selector, recognizer, FakeAnalyzer())
    }

    private func run(_ rig: Rig, _ g: FakeGrabber, _ s: FakeSelector, _ r: FakeRecognizer, _ a: FakeAnalyzer) async -> OCRService.Result {
        await OCRService(context: rig.context, grabber: g, selector: s, recognizer: r, analyzer: a, pasteboard: rig.pasteboard).run()
    }

    @Test func passOneIsHandedToTheSelector() async {
        let (rig, g, s, r, a) = ready()
        defer { rig.tearDown() }
        a.snapshots = [OCRAnalysis(lines: [.init(text: "Hello", unitRect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05))])]
        s.readsAnalysis = true
        _ = await run(rig, g, s, r, a)
        #expect(a.analysed == 1)
        #expect(s.analyses == a.snapshots)
    }

    @Test func noPermissionMeansNoAnalysis() async {
        let (rig, g, s, r, a) = ready()
        defer { rig.tearDown() }
        rig.permissions.statuses[.screenRecording] = .denied
        #expect(await run(rig, g, s, r, a) == .notPermitted)
        #expect(a.analysed == 0)
    }

    @Test func textTheCardReadIsNotReadAgain() async {
        let (rig, g, s, r, a) = ready()
        defer { rig.tearDown() }
        s.result?.text = "From the card"
        #expect(await run(rig, g, s, r, a) == .copied(characters: 13))
        #expect(r.imagesRead == 0)
        #expect(rig.pasteboard.string(forType: .string) == "From the card")
    }

    @Test func oneLineJoinsTheBreaks() async {
        let (rig, g, s, r, a) = ready()
        defer { rig.tearDown() }
        s.result?.lineBreaks = false
        _ = await run(rig, g, s, r, a)
        #expect(rig.pasteboard.string(forType: .string) == "Hello world")
    }

    @Test func appendAddsToTheClipboardText() async {
        let (rig, g, s, r, a) = ready()
        defer { rig.tearDown() }
        rig.pasteboard.clearContents()
        rig.pasteboard.setString("Earlier", forType: .string)
        s.result?.output = .append
        #expect(await run(rig, g, s, r, a) == .copied(characters: 11))
        #expect(rig.pasteboard.string(forType: .string) == "Earlier\nHello\nworld")
        #expect(rig.pasteboardGuard.isOwnWrite(changeCount: rig.pasteboard.changeCount))
    }

    @Test func imageCopiesTheCropAsPNG() async throws {
        let (rig, g, s, r, a) = ready()
        defer { rig.tearDown() }
        s.result?.output = .image
        #expect(await run(rig, g, s, r, a) == .copiedImage)
        #expect(r.imagesRead == 0)
        let data = try #require(rig.pasteboard.data(forType: .png))
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide == 800 && rep.pixelsHigh == 400)
        #expect(rig.pasteboardGuard.isOwnWrite(changeCount: rig.pasteboard.changeCount))
    }

    @Test func textHelpers() {
        #expect(OCRText.oneLine("a  \n b\n\nc ") == "a b c")
        #expect(OCRText.appending("x", to: nil) == "x")
        #expect(OCRText.appending("x", to: "") == "x")
        #expect(OCRText.appending("x", to: "a\n") == "a\nx")
        #expect(OCRText.appending("x", to: "a") == "a\nx")
    }

    @Test func settingsDefaults() {
        #expect(OCRSettings.instant.name == "capture.ocr.instant")
        #expect(OCRSettings.instant.defaultValue == false)
        #expect(OCRSettings.keepLineBreaks.name == "capture.ocr.keepLineBreaks")
        #expect(OCRSettings.keepLineBreaks.defaultValue == true)
    }
}

@MainActor @Suite struct OCRCardTests {
    @Test func summaryWording() {
        let text = "The quick brown fox jumps over the lazy dog\nand keeps running."
        #expect(OCRCardText.summary(text, language: "English") == "62 characters · 2 lines · English")
        #expect(OCRCardText.summary("a", language: nil) == "1 character · 1 line")
    }

    @Test func languageIsDetectedForRealSentences() {
        let name = OCRCardText.languageName(of: "The quick brown fox jumps over the lazy dog", locale: Locale(identifier: "en_GB"))
        #expect(name == "English")
        #expect(OCRCardText.languageName(of: "ok", locale: Locale(identifier: "en_GB")) == nil)
    }

    @Test func oneLinkEmailOrPhoneIsOpenable() {
        #expect(OCRCardText.openableURL(in: " https://qalm.dev/docs \n")?.absoluteString == "https://qalm.dev/docs")
        #expect(OCRCardText.openableURL(in: "hello@qalm.dev")?.scheme == "mailto")
        #expect(OCRCardText.openableURL(in: "+44 20 7946 0958")?.absoluteString == "tel:+442079460958")
        #expect(OCRCardText.openableURL(in: "see https://qalm.dev for more") == nil)
        #expect(OCRCardText.openableURL(in: "https://a.dev https://b.dev") == nil)
        #expect(OCRCardText.openableURL(in: "") == nil)
        #expect(OCRCardText.openTitle(for: URL(string: "mailto:a@b.c")!) == "Write email")
        #expect(OCRCardText.openTitle(for: URL(string: "tel:1")!) == "Call")
        #expect(OCRCardText.openTitle(for: URL(string: "https://x.dev")!) == "Open link")
    }

    @Test func cardGoesUnderTheSelectionOrAboveIt() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let size = CGSize(width: 420, height: 180)
        let below = OCRCardText.placement(selection: CGRect(x: 100, y: 100, width: 300, height: 60), cardSize: size, bounds: bounds)
        #expect(below == CGRect(x: 100, y: 172, width: 420, height: 180))
        let above = OCRCardText.placement(selection: CGRect(x: 800, y: 420, width: 100, height: 60), cardSize: size, bounds: bounds)
        #expect(above == CGRect(x: 572, y: 228, width: 420, height: 180))
        // Tall selection, no room either side: inside, at the bottom.
        let inside = OCRCardText.placement(selection: CGRect(x: 0, y: 50, width: 300, height: 500), cardSize: size, bounds: bounds)
        #expect(inside.minX == 8 && inside.maxY == 592)
    }

    @Test func modelDisplaysWithOrWithoutBreaks() {
        let model = OCRCardModel()
        #expect(!model.hasText)
        model.content = .text("one\ntwo")
        #expect(model.displayText == "one\ntwo")
        model.keepLineBreaks = false
        #expect(model.displayText == "one two")
        #expect(model.openable == nil)
        model.content = .text("https://qalm.dev")
        #expect(model.openable != nil)
        model.content = .empty
        #expect(!model.hasText)
    }

    @Test func barcodeOnlySelectionsUseThePayload() {
        let code = OCRLine(id: 0, text: "https://qalm.dev", rect: .zero, isBarcode: true)
        let line = OCRLine(id: 1, text: "Hello", rect: .zero)
        #expect(OCROverlay.barcodeText([code]) == "https://qalm.dev")
        #expect(OCROverlay.barcodeText([code, line]) == nil)
        #expect(OCROverlay.barcodeText([]) == nil)
    }

    @Test func overlayStartsWithNothingOnScreen() {
        // Building the selector creates no window; only `select` does.
        let overlay = OCROverlay(settings: FakeSettings(), recognizer: FakeRecognizer())
        overlay.cancel()
        #expect(NSApp == nil || !NSApp.windows.contains { $0 is OCRSelectionPanel && $0.isVisible })
    }
}

@Suite struct OCRLoupeTests {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)

    @Test func loupeSitsBelowRightAndFlipsAtEdges() {
        #expect(OCRLoupe.frame(pointer: CGPoint(x: 100, y: 100), bounds: bounds) == CGRect(x: 124, y: 124, width: 120, height: 120))
        let corner = OCRLoupe.frame(pointer: CGPoint(x: 950, y: 560), bounds: bounds)
        #expect(corner == CGRect(x: 806, y: 416, width: 120, height: 120))
    }

    @Test func sourceIsTheDiameterOverTheMagnificationInPixels() {
        // 2× display: 120 pt at 4× shows 30 pt = 60 px around the pointer.
        let source = OCRLoupe.sourceRect(pointer: CGPoint(x: 100, y: 100), viewSize: bounds.size,
                                         imageSize: CGSize(width: 2000, height: 1200), magnification: 4)
        #expect(source == CGRect(x: 170, y: 170, width: 60, height: 60))
        let grid = OCRLoupe.sourceRect(pointer: CGPoint(x: 100, y: 100), viewSize: bounds.size,
                                       imageSize: CGSize(width: 2000, height: 1200), magnification: 8)
        #expect(grid.width == 30)
    }

    @Test func capsuleSitsBesideTheBottomRightCorner() {
        let size = CGSize(width: 80, height: 22)
        let frame = OCROverlayDrawing.capsuleFrame(size: size, beside: CGRect(x: 100, y: 100, width: 200, height: 50), bounds: bounds)
        #expect(frame == CGRect(x: 308, y: 128, width: 80, height: 22))
        let flipped = OCROverlayDrawing.capsuleFrame(size: size, beside: CGRect(x: 800, y: 100, width: 190, height: 50), bounds: bounds)
        #expect(flipped.maxX == 982)
    }
}
