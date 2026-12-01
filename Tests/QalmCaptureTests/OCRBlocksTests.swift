import CoreGraphics
import Foundation
import Testing
@testable import QalmCapture

/// A line in view points; 8 pt per character unless `width` is given.
func ocrLine(_ id: Int, _ text: String, x: CGFloat, y: CGFloat, width: CGFloat? = nil, height: CGFloat = 16,
             barcode: Bool = false) -> OCRLine {
    OCRLine(id: id, text: text, rect: CGRect(x: x, y: y, width: width ?? CGFloat(text.count) * 8, height: height), isBarcode: barcode)
}

/// Two paragraphs in a left column and one in a right column.
let paragraphFixture: [OCRLine] = [
    ocrLine(0, "The quick brown fox", x: 100, y: 100),
    ocrLine(1, "jumps over the lazy", x: 102, y: 120),          // gap 4 < 0.6 × 16, left within 2 chars
    ocrLine(2, "dog.", x: 100, y: 140),
    ocrLine(3, "A second paragraph", x: 100, y: 180),           // gap 24 > 9.6: new paragraph
    ocrLine(4, "Sidebar text", x: 500, y: 100),                 // same row as line 0, far right
    ocrLine(5, "continues here", x: 501, y: 120),
]

@Suite struct OCRBlocksTests {
    @Test func visionBoxesBecomeTopLeftUnitRects() {
        let unit = OCRAnalysis.unitRect(fromVision: CGRect(x: 0.1, y: 0.7, width: 0.3, height: 0.1))
        #expect(abs(unit.minX - 0.1) < 1e-9 && abs(unit.minY - 0.2) < 1e-9)
        #expect(abs(unit.width - 0.3) < 1e-9 && abs(unit.height - 0.1) < 1e-9)
    }

    @Test func linesMapToViewPointsInReadingOrder() {
        let analysis = OCRAnalysis(lines: [
            .init(text: "second", unitRect: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.02)),
            .init(text: "right", unitRect: CGRect(x: 0.5, y: 0.1, width: 0.2, height: 0.02)),
            .init(text: "left", unitRect: CGRect(x: 0.1, y: 0.101, width: 0.2, height: 0.02)),
        ], barcodes: [.init(payload: "https://qalm.dev", symbology: "VNBarcodeSymbologyQR",
                            unitRect: CGRect(x: 0.8, y: 0.8, width: 0.1, height: 0.1))])
        let lines = OCRBlocks.lines(from: analysis, viewSize: CGSize(width: 1000, height: 500))
        #expect(lines.map(\.text) == ["left", "right", "second", "https://qalm.dev"])
        #expect(lines.map(\.id) == [0, 1, 2, 3])
        #expect(lines[0].rect == CGRect(x: 100, y: 50.5, width: 200, height: 10))
        #expect(lines[3].isBarcode)
    }

    @Test func atMostFourHundredBoxesBarcodesFirst() {
        let many = (0..<450).map { OCRAnalysis.Line(text: "l\($0)", unitRect: CGRect(x: 0, y: Double($0) / 500, width: 0.1, height: 0.001)) }
        let code = OCRAnalysis.Barcode(payload: "x", symbology: "QR", unitRect: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1))
        let capped = OCRAnalysis(lines: many, barcodes: [code]).capped()
        #expect(capped.lines.count + capped.barcodes.count == OCRAnalysis.maxBoxes)
        #expect(capped.barcodes.count == 1)
        #expect(OCRBlocks.lines(from: OCRAnalysis(lines: many), viewSize: CGSize(width: 100, height: 100)).count == 400)
    }

    @Test func halfResolutionSize() {
        #expect(OCRAnalysis.halfSize(of: CGSize(width: 2880, height: 1864)) == CGSize(width: 1440, height: 932))
        #expect(OCRAnalysis.halfSize(of: CGSize(width: 1, height: 3)) == CGSize(width: 1, height: 1))
    }

    @Test func paragraphsGroupByGapAndLeftEdge() {
        let paragraphs = OCRBlocks.paragraphs(from: paragraphFixture)
        #expect(paragraphs == [[0, 1, 2], [3], [4, 5]])
    }

    @Test func aShiftedLeftEdgeStartsANewParagraph() {
        // 3 character widths (24 pt) to the right: an indented quote, not the same paragraph.
        let lines = [ocrLine(0, "Body text here", x: 100, y: 100), ocrLine(1, "Indented quote", x: 124, y: 120)]
        #expect(OCRBlocks.paragraphs(from: lines) == [[0], [1]])
        // Within 2 widths (15 pt) it continues.
        let near = [ocrLine(0, "Body text here", x: 100, y: 100), ocrLine(1, "next line here", x: 115, y: 120)]
        #expect(OCRBlocks.paragraphs(from: near) == [[0, 1]])
    }

    @Test func barcodesAreParagraphsOfTheirOwn() {
        let lines = [ocrLine(0, "Scan me", x: 100, y: 100), ocrLine(1, "https://qalm.dev", x: 100, y: 118, barcode: true)]
        #expect(OCRBlocks.paragraphs(from: lines) == [[0], [1]])
    }

    @Test func hitTestingUsesThePaddedBox() {
        #expect(OCRBlocks.hit(CGPoint(x: 110, y: 108), in: paragraphFixture) == 0)
        #expect(OCRBlocks.hit(CGPoint(x: 99, y: 99), in: paragraphFixture) == 0)       // in the 2 pt padding
        #expect(OCRBlocks.hit(CGPoint(x: 90, y: 108), in: paragraphFixture) == nil)
        #expect(OCRBlocks.hit(CGPoint(x: 505, y: 125), in: paragraphFixture) == 5)
    }

    @Test func coverageAboveHalfSelects() {
        let box = CGRect(x: 0, y: 0, width: 100, height: 10)
        #expect(OCRBlocks.coverage(of: box, by: CGRect(x: 0, y: 0, width: 50, height: 10)) == 0.5)
        #expect(OCRBlocks.coverage(of: box, by: CGRect(x: -10, y: -10, width: 200, height: 200)) == 1)
        #expect(OCRBlocks.coverage(of: box, by: CGRect(x: 200, y: 0, width: 10, height: 10)) == 0)
        let lines = [OCRLine(id: 0, text: "a", rect: box), OCRLine(id: 1, text: "b", rect: box.offsetBy(dx: 0, dy: 20))]
        #expect(OCRBlocks.covered(lines, by: CGRect(x: 0, y: 0, width: 50, height: 10)).isEmpty)      // exactly half: no
        #expect(OCRBlocks.covered(lines, by: CGRect(x: 0, y: 0, width: 51, height: 40)) == [0, 1])
    }

    @Test func unionIsPadded() {
        let union = OCRBlocks.union(of: [0, 2], in: paragraphFixture)
        #expect(union == CGRect(x: 98, y: 98, width: 156, height: 60))
        #expect(OCRBlocks.union(of: [], in: paragraphFixture) == nil)
    }

    @Test func edgesWithinSixPointsSnap() {
        let target = CGRect(x: 100, y: 100, width: 200, height: 40)
        let near = OCRBlocks.snap(CGRect(x: 95, y: 104, width: 210, height: 30), to: target)
        #expect(near.rect == CGRect(x: 100, y: 100, width: 200, height: 40))
        #expect(near.snapped)
        // 7 pt away on the left: that edge stays; the others snap.
        let far = OCRBlocks.snap(CGRect(x: 93, y: 100, width: 207, height: 40), to: target)
        #expect(far.rect.minX == 93)
        #expect(far.rect.maxX == 300)
        let none = OCRBlocks.snap(CGRect(x: 0, y: 0, width: 10, height: 10), to: target)
        #expect(!none.snapped)
        #expect(OCRBlocks.snap(target, to: nil) == (target, false))
    }

    @Test func tabWalksParagraphsAndWraps() {
        let paragraphs = [[0, 1, 2], [3], [4, 5]]
        #expect(OCRBlocks.paragraphIndex(after: [], in: paragraphs, backward: false) == 0)
        #expect(OCRBlocks.paragraphIndex(after: [], in: paragraphs, backward: true) == 2)
        #expect(OCRBlocks.paragraphIndex(after: [0, 1, 2], in: paragraphs, backward: false) == 1)
        #expect(OCRBlocks.paragraphIndex(after: [4, 5], in: paragraphs, backward: false) == 0)
        #expect(OCRBlocks.paragraphIndex(after: [0, 1, 2], in: paragraphs, backward: true) == 2)
        // A partial selection lands on its own paragraph first.
        #expect(OCRBlocks.paragraphIndex(after: [1], in: paragraphs, backward: false) == 0)
        #expect(OCRBlocks.paragraphIndex(after: [], in: [], backward: false) == nil)
    }
}
