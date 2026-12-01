import CoreGraphics
import Foundation
import Testing
@testable import QalmCapture

@Suite struct OCRSelectionModelTests {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)

    func model() -> OCRSelectionModel { OCRSelectionModel(bounds: bounds, lines: paragraphFixture) }

    @Test func startsIdleWithParagraphs() {
        let m = model()
        #expect(m.phase == .idle)
        #expect(m.rect == nil)
        #expect(m.paragraphs.count == 3)
    }

    @Test func clickingALineSelectsExactlyThatLine() {
        var m = model()
        #expect(m.mouseDown(at: CGPoint(x: 120, y: 125)) == .none)
        let up = m.mouseUp(at: CGPoint(x: 121, y: 125))         // under the click slop
        #expect(up.commit)
        #expect(m.phase == .card)
        #expect(m.selected == [1])
        #expect(m.rect == OCRBlocks.union(of: [1], in: paragraphFixture))
    }

    @Test func dragSelectsCoveredLinesAndSnapsToThem() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 95, y: 95))
        let drag = m.mouseDragged(to: CGPoint(x: 260, y: 140))
        // Lines 0 and 1 are covered by more than half; the edges are pulled onto their padded union.
        #expect(m.phase == .dragging)
        #expect(m.selected == [0, 1])
        #expect(drag.snapped)
        #expect(m.rect == OCRBlocks.union(of: [0, 1], in: paragraphFixture))
        // Staying snapped does not tick again.
        #expect(!m.mouseDragged(to: CGPoint(x: 259, y: 139)).snapped)
        let up = m.mouseUp(at: CGPoint(x: 259, y: 139))
        #expect(up.commit)
        #expect(m.phase == .card)
    }

    @Test func optionDisablesSnapping() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 95, y: 95))
        let drag = m.mouseDragged(to: CGPoint(x: 260, y: 140), option: true)
        #expect(!drag.snapped)
        #expect(m.rect == CGRect(x: 95, y: 95, width: 165, height: 45))
    }

    @Test func aTinyDragOverNothingClearsAndDoesNotCommit() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 700, y: 400))
        _ = m.mouseDragged(to: CGPoint(x: 705, y: 404))
        let up = m.mouseUp(at: CGPoint(x: 705, y: 404))
        #expect(!up.commit)
        #expect(m.phase == .idle)
        #expect(m.rect == nil)
    }

    @Test func shiftClickTogglesLines() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 120, y: 105))
        _ = m.mouseUp(at: CGPoint(x: 120, y: 105))
        #expect(m.selected == [0])
        #expect(m.mouseDown(at: CGPoint(x: 110, y: 145), shift: true).commit)
        #expect(m.selected == [0, 2])
        _ = m.mouseUp(at: CGPoint(x: 110, y: 145))
        _ = m.mouseDown(at: CGPoint(x: 120, y: 105), shift: true)
        #expect(m.selected == [2])
        // Removing the last line clears the selection.
        let last = m.mouseDown(at: CGPoint(x: 110, y: 145), shift: true)
        #expect(m.selected.isEmpty)
        #expect(m.phase == .idle)
        #expect(last.hideCard)
    }

    @Test func doubleClickSelectsTheParagraph() {
        var m = model()
        let update = m.mouseDown(at: CGPoint(x: 110, y: 145), clickCount: 2)
        #expect(update.commit)
        #expect(m.selected == [0, 1, 2])
        #expect(m.mouseUp(at: CGPoint(x: 110, y: 145)) == .none)
    }

    @Test func selectAllAndTab() {
        var m = model()
        #expect(m.key(.selectAll).commit)
        #expect(m.selected == Set(0...5))
        var t = model()
        _ = t.key(.tab(backward: false))
        #expect(t.selected == [0, 1, 2])
        _ = t.key(.tab(backward: false))
        #expect(t.selected == [3])
        _ = t.key(.tab(backward: true))
        #expect(t.selected == [0, 1, 2])
        _ = t.key(.tab(backward: true))
        #expect(t.selected == [4, 5])
    }

    @Test func arrowsNudgeByOneOrTen() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 120, y: 105))
        _ = m.mouseUp(at: CGPoint(x: 120, y: 105))
        let start = m.rect!
        #expect(m.key(.arrow(dx: 1, dy: 0, big: false, resize: false)).commit)
        #expect(m.rect == start.offsetBy(dx: 1, dy: 0))
        _ = m.key(.arrow(dx: 0, dy: -1, big: true, resize: false))
        #expect(m.rect == start.offsetBy(dx: 1, dy: -10))
    }

    @Test func optionArrowsResize() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 120, y: 105))
        _ = m.mouseUp(at: CGPoint(x: 120, y: 105))
        let start = m.rect!
        _ = m.key(.arrow(dx: 1, dy: 1, big: true, resize: true))
        #expect(m.rect == CGRect(x: start.minX, y: start.minY, width: start.width + 10, height: start.height + 10))
        // Never below the minimum side.
        let small = OCRSelectionModel.grown(CGRect(x: 0, y: 0, width: 10, height: 10), by: CGSize(width: -10, height: -10), in: bounds)
        #expect(small.size == CGSize(width: OCRGeometry.minimumSide, height: OCRGeometry.minimumSide))
        // Never past the bounds.
        let edge = OCRSelectionModel.grown(CGRect(x: 990, y: 0, width: 8, height: 10), by: CGSize(width: 10, height: 0), in: bounds)
        #expect(edge.maxX == 1000)
    }

    @Test func movingStaysInsideTheBounds() {
        let moved = OCRSelectionModel.moved(CGRect(x: 950, y: 10, width: 40, height: 20), by: CGSize(width: 100, height: -50), in: bounds)
        #expect(moved == CGRect(x: 960, y: 0, width: 40, height: 20))
    }

    @Test func resizeMathsForEveryHandle() {
        let r = CGRect(x: 100, y: 100, width: 200, height: 100)
        let p = CGPoint(x: 50, y: 250)
        #expect(OCRSelectionModel.resized(r, handle: .topLeft, to: CGPoint(x: 90, y: 80)) == CGRect(x: 90, y: 80, width: 210, height: 120))
        #expect(OCRSelectionModel.resized(r, handle: .right, to: p) == CGRect(x: 50, y: 100, width: 50, height: 100))   // flipped past the left edge
        #expect(OCRSelectionModel.resized(r, handle: .bottom, to: p) == CGRect(x: 100, y: 100, width: 200, height: 150))
        #expect(OCRSelectionModel.resized(r, handle: .bottomLeft, to: p) == CGRect(x: 50, y: 100, width: 250, height: 150))
        #expect(OCRSelectionModel.resized(r, handle: .top, to: CGPoint(x: 0, y: 120)) == CGRect(x: 100, y: 120, width: 200, height: 80))
        #expect(OCRSelectionModel.center(of: .bottomRight, in: r) == CGPoint(x: 300, y: 200))
        #expect(OCRSelectionModel.center(of: .left, in: r) == CGPoint(x: 100, y: 150))
        #expect(OCRSelectionModel.handle(at: CGPoint(x: 305, y: 196), of: r) == .bottomRight)
        #expect(OCRSelectionModel.handle(at: CGPoint(x: 200, y: 150), of: r) == nil)
    }

    @Test func draggingAHandleResizesAndShowsTheLoupe() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 120, y: 105))
        _ = m.mouseUp(at: CGPoint(x: 120, y: 105))
        let r = m.rect!
        #expect(m.mouseDown(at: CGPoint(x: r.maxX, y: r.maxY)) == .none)
        #expect(!m.isDraggingHandle)                                  // not until it moves
        let drag = m.mouseDragged(to: CGPoint(x: r.maxX, y: 160), option: true)
        #expect(drag.hideCard)
        #expect(m.isDraggingHandle)
        #expect(m.rect?.maxY == 160)
        #expect(m.selected == [0, 1, 2])
        #expect(m.mouseUp(at: CGPoint(x: r.maxX, y: 160)).commit)
        #expect(!m.isDraggingHandle)
    }

    @Test func draggingInsideMovesTheSelection() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 700, y: 300))
        _ = m.mouseDragged(to: CGPoint(x: 800, y: 350), option: true)
        _ = m.mouseUp(at: CGPoint(x: 800, y: 350))
        #expect(m.rect == CGRect(x: 700, y: 300, width: 100, height: 50))
        _ = m.mouseDown(at: CGPoint(x: 750, y: 320))
        _ = m.mouseDragged(to: CGPoint(x: 760, y: 330))
        #expect(m.rect == CGRect(x: 710, y: 310, width: 100, height: 50))
        #expect(m.mouseUp(at: CGPoint(x: 760, y: 330)).commit)
    }

    @Test func escLadderCardThenSelectionThenCancel() {
        var m = model()
        _ = m.mouseDown(at: CGPoint(x: 120, y: 105))
        _ = m.mouseUp(at: CGPoint(x: 120, y: 105))
        #expect(m.phase == .card)
        let first = m.key(.escape)
        #expect(first.hideCard && !first.cancel)
        #expect(m.phase == .selected)
        #expect(m.rect != nil)
        // Return brings the card back.
        #expect(m.key(.confirm).commit)
        _ = m.key(.escape)
        #expect(m.key(.escape).cancel)
        // From idle, Esc cancels at once.
        var idle = model()
        #expect(idle.key(.escape).cancel)
    }

    @Test func linesArrivingLaterAreCoveredByAnExistingRectangle() {
        var m = OCRSelectionModel(bounds: bounds)
        _ = m.mouseDown(at: CGPoint(x: 90, y: 90))
        _ = m.mouseDragged(to: CGPoint(x: 300, y: 165))
        _ = m.mouseUp(at: CGPoint(x: 300, y: 165))
        #expect(m.selected.isEmpty)
        m.setLines(paragraphFixture)
        #expect(m.selected == [0, 1, 2])
    }

    @Test func sizeLabel() {
        #expect(OCRSelectionModel.sizeLabel(CGRect(x: 0, y: 0, width: 412.4, height: 95.6)) == "412 × 96")
    }
}

@Suite struct OCRKeyMapTests {
    func cmd(_ code: UInt16, _ chars: String = "", _ mods: OCRModifiers = [], card: Bool = true, panel: Bool = false) -> OCRCommand? {
        OCRKeyMap.command(keyCode: code, characters: chars, modifiers: mods, cardVisible: card, panelOpen: panel)
    }

    @Test func cardKeys() {
        #expect(cmd(36) == .copy)
        #expect(cmd(76) == .copy)
        #expect(cmd(36, "\r", [.option]) == .copyOneLine)
        #expect(cmd(36, "\r", [.command]) == .append)
        #expect(cmd(8, "c", [.command, .shift]) == .copyImage)
        #expect(cmd(37, "l") == .toggleLineBreaks)
        #expect(cmd(31, "o", [.command]) == .open)
        #expect(cmd(40, "k", [.command]) == .actions)
    }

    @Test func selectionKeys() {
        #expect(cmd(53) == .selection(.escape))
        #expect(cmd(0, "a", card: false) == .selection(.selectAll))
        #expect(cmd(48, "\t") == .selection(.tab(backward: false)))
        #expect(cmd(48, "\t", [.shift]) == .selection(.tab(backward: true)))
        #expect(cmd(124) == .selection(.arrow(dx: 1, dy: 0, big: false, resize: false)))
        #expect(cmd(126, "", [.shift]) == .selection(.arrow(dx: 0, dy: -1, big: true, resize: false)))
        #expect(cmd(125, "", [.option]) == .selection(.arrow(dx: 0, dy: 1, big: false, resize: true)))
        #expect(cmd(123, "", [.option, .shift]) == .selection(.arrow(dx: -1, dy: 0, big: true, resize: true)))
    }

    @Test func cardKeysNeedTheCard() {
        #expect(cmd(37, "l", card: false) == nil)
        #expect(cmd(40, "k", [.command], card: false) == nil)
        #expect(cmd(36, card: false) == .selection(.confirm))
        #expect(cmd(36, "\r", [.option], card: false) == nil)
    }

    @Test func panelTakesTypingFirst() {
        #expect(cmd(53, panel: true) == .panelClose)
        #expect(cmd(126, panel: true) == .panelUp)
        #expect(cmd(125, panel: true) == .panelDown)
        #expect(cmd(36, panel: true) == .panelRun)
        #expect(cmd(51, panel: true) == .panelBackspace)
        #expect(cmd(0, "a", panel: true) == .panelType("a"))
        #expect(cmd(40, "k", [.command], panel: true) == .panelClose)
        #expect(cmd(8, "c", [.command], panel: true) == nil)
    }
}
