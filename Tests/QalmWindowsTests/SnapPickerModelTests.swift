import AppKit
import QalmCore
import Testing
@testable import QalmWindows

@Suite struct SnapPickerKeyMapTests {
    /// Every key of the spec 4.3 table.
    @Test func everyKeyMapsToItsCommand() {
        let table: [(PickerKey, PickerAction)] = [
            (.left, .command(.snap(.leftHalf))), (.right, .command(.snap(.rightHalf))),
            (.up, .command(.snap(.topHalf))), (.down, .command(.snap(.bottomHalf))),
            (.character("u"), .command(.snap(.topLeft))), (.character("i"), .command(.snap(.topRight))),
            (.character("j"), .command(.snap(.bottomLeft))), (.character("k"), .command(.snap(.bottomRight))),
            (.character("d"), .command(.snap(.firstThird))), (.character("f"), .command(.snap(.centerThird))),
            (.character("g"), .command(.snap(.lastThird))),
            (.character("m"), .command(.snap(.maximize))), (.space, .command(.snap(.maximize))),
            (.character("c"), .command(.snap(.center))), (.character("r"), .command(.restore)),
            (.character("n"), .command(.snap(.nextDisplay))), (.character("p"), .command(.snap(.previousDisplay))),
            (.character("s"), .beginSave),
            (.tab(backward: false), .cycleTarget(backward: false)), (.tab(backward: true), .cycleTarget(backward: true)),
            (.returnKey, .keep), (.escape, .revert), (.commandK, .openActions),
            (.character("x"), .ignored), (.backspace, .ignored),
        ]
        for (key, expected) in table { #expect(SnapPickerModel.action(for: key) == expected, "\(key)") }
        // Upper case works too (Caps Lock).
        #expect(SnapPickerModel.action(for: .character("U")) == .command(.snap(.topLeft)))
        for n in 1...9 { #expect(SnapPickerModel.action(for: .character("\(n)")) == .applyLayout(n - 1)) }
        #expect(SnapPickerModel.action(for: .character("0")) == .ignored)
    }

    @Test func nextDisplayStepsFollowDisplayOrder() {
        #expect(SnapPickerModel.nextDisplaySteps(from: 0, to: 0, screens: Layouts.sideBySide) == 0)
        #expect(SnapPickerModel.nextDisplaySteps(from: 0, to: 1, screens: Layouts.sideBySide) == 1)
        #expect(SnapPickerModel.nextDisplaySteps(from: 1, to: 0, screens: Layouts.sideBySide) == 1)
        let three = Layouts.sideBySide + [ScreenInfo(frame: rect(4030, 0, 1920, 1080), visibleFrame: rect(4030, 0, 1920, 1056))]
        #expect(SnapPickerModel.nextDisplaySteps(from: 0, to: 2, screens: three) == 2)
        #expect(SnapPickerModel.nextDisplaySteps(from: 2, to: 0, screens: three) == 1)
    }

    @Test func statusTextAndCycledIndex() {
        #expect(SnapPickerModel.statusText(frame: rect(0, 37, 960, 1080), display: rect(0, 0, 1470, 956)) == "960 × 1080 at 0, 37")
        #expect(SnapPickerModel.statusText(frame: rect(1480, -250, 100, 50), display: rect(1470, -284, 2560, 1440))
                == "100 × 50 at 10, 34")
        #expect(SnapPickerModel.cycledIndex(0, count: 3, backward: false) == 1)
        #expect(SnapPickerModel.cycledIndex(0, count: 3, backward: true) == 2)
        #expect(SnapPickerModel.cycledIndex(2, count: 3, backward: false) == 0)
        #expect(SnapPickerModel.cycledIndex(0, count: 0, backward: false) == 0)
    }

    @MainActor @Test func panelDecodesItsOwnKeyEvents() throws {
        func event(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: 0, context: nil, characters: chars,
                                          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }
        #expect(SnapPickerPanel.key(for: try event(123, "")) == .left)
        #expect(SnapPickerPanel.key(for: try event(124, "")) == .right)
        #expect(SnapPickerPanel.key(for: try event(126, "")) == .up)
        #expect(SnapPickerPanel.key(for: try event(125, "")) == .down)
        #expect(SnapPickerPanel.key(for: try event(36, "\r")) == .returnKey)
        #expect(SnapPickerPanel.key(for: try event(53, "\u{1b}")) == .escape)
        #expect(SnapPickerPanel.key(for: try event(49, " ")) == .space)
        #expect(SnapPickerPanel.key(for: try event(48, "\t", .shift)) == .tab(backward: true))
        #expect(SnapPickerPanel.key(for: try event(40, "k", .command)) == .commandK)
        #expect(SnapPickerPanel.key(for: try event(32, "u")) == .character("u"))
        #expect(SnapPickerPanel.key(for: try event(32, "u", .command)) == nil)
    }
}

@MainActor @Suite struct SnapPickerControllerTests {
    /// Built-in display: AX visible frame (0, 37, 1470, 849).
    let visible = rect(0, 37, 1470, 849)

    @Test func everyKeyGoesThroughTheCommandPathAndMovesTheWindow() {
        let h = PickerHarness()
        let picker = h.makeController()
        #expect(picker.handle(.character("u")))
        #expect(h.window.current == rect(0, 37, 735, 425))
        #expect(picker.handle(.character("g")))
        #expect(h.window.current == rect(980, 37, 490, 849))
        #expect(picker.handle(.space))
        #expect(h.window.current == visible)
        #expect(picker.handle(.down))
        #expect(h.window.current == rect(0, 462, 1470, 424))
        #expect(h.performed == [.snap(.topLeft), .snap(.lastThird), .snap(.maximize), .snap(.bottomHalf)])
        // The mini screen follows the snapper's returned frame; the status reads size and origin.
        #expect(picker.state.lastFrame == rect(0, 462, 1470, 424))
        #expect(picker.state.status == "1470 × 424 at 0, 462")
        #expect(picker.state.spec.windows.last?.emphasis == .target)
        #expect(!picker.handle(.character("x")))           // not ours: the panel passes it on
    }

    @Test func leftCyclesHalfTwoThirdsThird() {
        let h = PickerHarness()
        let picker = h.makeController()
        picker.handle(.left)
        #expect(h.window.current == rect(0, 37, 735, 849))
        picker.handle(.left)
        #expect(h.window.current == rect(0, 37, 980, 849))
        picker.handle(.left)
        #expect(h.window.current == rect(0, 37, 490, 849))
        picker.handle(.left)
        #expect(h.window.current == rect(0, 37, 735, 849))
    }

    @Test func escapeRevertsToTheFrameAtOpenWithinOnePoint() {
        let start = rect(123, 140, 801, 603)
        let h = PickerHarness(frame: start)
        let picker = h.makeController()
        #expect(picker.frameAtOpen == start)
        picker.handle(.left)
        picker.handle(.left)
        picker.handle(.character("k"))
        picker.handle(.character("c"))
        #expect(!SnapGeometry.matches(h.window.current, start))
        picker.handle(.escape)
        #expect(SnapGeometry.matches(h.window.current, start, tolerance: 1))
        #expect(h.closes == 1)
        #expect(picker.isClosed)
        #expect(!picker.handle(.left))                       // closed: nothing more
        // The picker session's restore frame is forgotten: Restore has nothing to do.
        #expect(h.snapper.restore() == .refused(.noRestoreFrame))
    }

    @Test func escapeKeepsARestoreFrameFromBeforeThePicker() {
        let original = rect(100, 100, 800, 600)
        let h = PickerHarness(frame: original)
        h.snapper.perform(.leftHalf)                         // a hotkey snap before the picker
        let picker = h.makeController()
        picker.handle(.right)
        picker.handle(.escape)
        #expect(h.window.current == rect(0, 37, 735, 849))
        #expect(h.snapper.restore() == .placed(frame: original))
    }

    @Test func returnKeepsAndCloses() {
        let h = PickerHarness()
        let picker = h.makeController()
        picker.handle(.right)
        picker.handle(.returnKey)
        #expect(h.window.current == rect(735, 37, 735, 849))
        #expect(h.closes == 1)
    }

    @Test func tabCyclesTheTargetAmongTheAppsWindowsAndEscRevertsBoth() {
        let h = PickerHarness()
        let picker = h.makeController()
        #expect(picker.targetCount == 2)
        #expect(picker.state.title == "Notes.txt")
        picker.handle(.left)
        picker.handle(.tab(backward: false))
        #expect(h.source.focusCalls == 1)
        #expect(picker.state.title == "Draft.txt")
        picker.handle(.right)
        #expect(h.other.current == rect(735, 37, 735, 849))
        #expect(h.window.current == rect(0, 37, 735, 849))
        picker.handle(.tab(backward: true))
        #expect(picker.state.title == "Notes.txt")
        picker.handle(.escape)
        #expect(h.window.current == rect(100, 100, 800, 600))
        #expect(h.other.current == rect(200, 200, 500, 400))
    }

    @Test func escAfterANumberedLayoutPutsEveryMovedWindowBack() {
        let h = PickerHarness()
        // The layout will move both windows; the picker must know about the second one too.
        h.layoutMoves = [(h.window, rect(100, 100, 800, 600)), (h.other, rect(200, 200, 500, 400))]
        let picker = h.makeController()
        picker.handle(.character("1"))
        h.window.current = rect(0, 37, 735, 849)
        h.other.current = rect(735, 37, 735, 849)
        picker.handle(.escape)
        #expect(h.window.current == rect(100, 100, 800, 600))
        #expect(h.other.current == rect(200, 200, 500, 400))
    }

    @Test func tabWithOneWindowBeeps() {
        let h = PickerHarness()
        h.source.windows.removeLast()
        let picker = h.makeController()
        picker.handle(.tab(backward: false))
        #expect(h.beeps == 1)
        #expect(h.source.focusCalls == 0)
    }

    @Test func digitsApplyLayoutsAndMissingOnesBeep() {
        let h = PickerHarness()
        let picker = h.makeController()
        picker.handle(.character("2"))
        #expect(h.applied == ["Writing"])
        picker.handle(.character("9"))
        #expect(h.applied == ["Writing"])
        #expect(h.beeps == 1)
        #expect(picker.state.layouts == ["Desk", "Writing"])
    }

    @Test func sSavesALayoutInlineWithNoAlert() {
        let h = PickerHarness()
        let picker = h.makeController()
        picker.handle(.character("s"))
        #expect(picker.state.isSaving)
        #expect(picker.state.saveName == "Layout 1")
        for _ in 0..<8 { picker.handle(.backspace) }
        #expect(picker.state.saveName == "")
        picker.handle(.character("H"))
        picker.handle(.character("o"))
        picker.handle(.space)
        picker.handle(.character("m"))                       // typed, not Maximize
        #expect(h.performed.isEmpty)
        picker.handle(.returnKey)
        #expect(h.saved.map(\.name) == ["Ho m"])
        #expect(!picker.state.isSaving)
        #expect(picker.state.layouts.last == "Ho m")
        #expect(h.closes == 0)                               // Return saved; the picker stays
        // Esc while naming cancels the name, not the picker.
        picker.handle(.character("s"))
        picker.handle(.escape)
        #expect(!picker.state.isSaving)
        #expect(h.closes == 0)
        // Nothing on screen to record: beep, no field.
        h.capture = nil
        picker.handle(.character("s"))
        #expect(!picker.state.isSaving)
        #expect(h.beeps == 1)
    }

    @Test func fullScreenWindowsCannotBeArranged() {
        let h = PickerHarness(fullScreen: true)
        let picker = h.makeController()
        #expect(picker.state.isFullScreen)
        #expect(picker.state.title == SnapPickerModel.fullScreenTitle)
        #expect(picker.handle(.left))
        #expect(h.performed.isEmpty)
        #expect(h.beeps == 1)
        picker.apply(.snap(.maximize))                       // a tile click does nothing either
        #expect(h.performed.isEmpty)
        picker.handle(.returnKey)
        #expect(h.closes == 1)
    }

    @Test func hoveringATileShowsItsGhostOnTheMiniScreen() throws {
        let h = PickerHarness()
        let picker = h.makeController()
        picker.hover(tile: .snap(.rightHalf))
        let ghost = try #require(picker.state.shownSpec.ghost)
        let display = rect(0, 0, 1470, 956)
        #expect(ghost == MiniScreenSpec.unitRect(rect(735, 37, 735, 849), in: display))
        picker.hover(tile: nil)
        #expect(picker.state.shownSpec.ghost == nil)
        picker.hover(tile: .restore)
        #expect(picker.state.shownSpec.ghost == nil)
        picker.hover(layout: "Desk")
        #expect(picker.state.shownSpec == MiniScreenSpec(aspect: 1.6))
        picker.hover(layout: nil)
        #expect(picker.state.layoutPreview == nil)
    }

    @Test func displayMenuMovesWithNextDisplay() {
        let h = PickerHarness(screens: Layouts.sideBySide)
        let picker = h.makeController()
        #expect(picker.state.displayNames == ["Display 1", "Display 2"])
        #expect(picker.state.displayIndex == 0)
        picker.moveToDisplay(1)
        #expect(h.performed == [.snap(.nextDisplay)])
        #expect(picker.state.displayIndex == 1)
        picker.moveToDisplay(1)                               // already there
        #expect(h.performed.count == 1)
    }

    @Test func commandKOpensActionsThatTakeOverTheKeys() {
        let h = PickerHarness()
        let picker = h.makeController()
        picker.handle(.commandK)
        #expect(picker.state.actions.isOpen)
        picker.handle(.left)                                   // not a snap while the panel is open
        #expect(h.performed.isEmpty)
        picker.handle(.character("n"))                         // filter "n" → first match
        picker.handle(.returnKey)
        #expect(!picker.state.actions.isOpen)
        #expect(h.performed.count + h.closes >= 1)
        picker.handle(.commandK)
        picker.handle(.escape)
        #expect(!picker.state.actions.isOpen)
    }
}
