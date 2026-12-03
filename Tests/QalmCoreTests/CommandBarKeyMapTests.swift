import AppKit
import Testing
@testable import QalmCore

@MainActor @Suite struct CommandBarKeyMapTests {
    func key(_ code: UInt32, _ mods: NSEvent.ModifierFlags = [], chars: String? = nil,
             _ state: CommandBarKeyState = CommandBarKeyState()) -> CommandBarKeyAction {
        CommandBarKeyMap.action(keyCode: UInt16(code), modifiers: mods, characters: chars, state: state)
    }

    func key(_ code: UInt32, _ state: CommandBarKeyState) -> CommandBarKeyAction {
        key(code, [], chars: nil, state)
    }

    @Test func anInputMethodKeepsEveryKeyWhileComposing() {
        let composing = CommandBarKeyState(fieldEmpty: false, composing: true)
        #expect(key(KeyCode.returnKey, composing) == .passThrough)            // commits the candidate
        #expect(CommandBarKeyMap.action(keyCode: CommandBarKeyMap.keypadEnter, modifiers: [], state: composing) == .passThrough)
        #expect(key(KeyCode.escape, composing) == .passThrough)               // cancels the composition
        #expect(key(KeyCode.downArrow, composing) == .passThrough)            // moves in the candidate list
        #expect(key(KeyCode.returnKey, .shift, composing) == .passThrough)
        #expect(key(KeyCode.returnKey, CommandBarKeyState(fieldEmpty: false)) == .runPrimary)
    }

    @Test func onlyConcreteBarActionsAreClaimedBeforeTheMenu() {
        func claims(_ code: UInt32, _ state: CommandBarKeyState = CommandBarKeyState(fieldEmpty: false)) -> Bool {
            CommandBarController.claimsKeyEquivalent(key(code, .command, state))
        }
        #expect(claims(KeyCode.k))
        #expect(claims(UInt32(CommandBarKeyMap.digitKeyCodes[0])))
        #expect(claims(KeyCode.y))
        #expect(claims(KeyCode.returnKey))
        #expect(claims(KeyCode.c))                                   // nothing selected: copy the row
        // Text editing and the app menu (#69: ⌘Q, ⌘W, ⌘,) stay with the menu and the field editor.
        #expect(!claims(KeyCode.c, CommandBarKeyState(fieldEmpty: false, fieldHasSelection: true)))
        for code in [KeyCode.v, KeyCode.x, KeyCode.a, KeyCode.z, KeyCode.q, KeyCode.w, 43 /* , */] {
            #expect(!claims(code), "key \(code)")
        }
        // Not even while the ⌘K panel or a slider has focus.
        for state in [CommandBarKeyState(actionPanelOpen: true, fieldEmpty: false),
                      CommandBarKeyState(controlFocused: true, fieldEmpty: false, selectedHasControl: true)] {
            for code in [KeyCode.q, KeyCode.w, KeyCode.v, 43] { #expect(!claims(code, state), "key \(code)") }
        }
    }

    @Test func aPanelThatIsNotKeyClaimsNothing() throws {
        let panel = CommandBarPanel()
        var calls = 0
        panel.keyEquivalentHandler = { _ in calls += 1; return true }
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "k",
                                                  charactersIgnoringModifiers: "k", isARepeat: false, keyCode: UInt16(KeyCode.k)))
        #expect(!panel.isKeyWindow)
        #expect(!panel.performKeyEquivalent(with: event))
        #expect(calls == 0)
        panel.close()
    }

    @Test func markedTextInTheFieldEditorCountsAsComposing() {
        let editor = NSTextView()
        #expect(!CommandBarPanel.isComposing(editor))
        editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(CommandBarPanel.isComposing(editor))
        editor.unmarkText()
        #expect(!CommandBarPanel.isComposing(editor))
        #expect(!CommandBarPanel.isComposing(nil))
    }

    @Test func movement() {
        #expect(key(KeyCode.upArrow) == .move(-1))
        #expect(key(KeyCode.downArrow) == .move(1))
        #expect(key(KeyCode.n, .control) == .move(1))
        #expect(key(KeyCode.p, .control) == .move(-1))
        #expect(key(KeyCode.upArrow, .option) == .jumpSection(-1))
        #expect(key(KeyCode.downArrow, .option) == .jumpSection(1))
        // ← → stay with the field outside the emoji grid.
        #expect(key(KeyCode.leftArrow) == .passThrough)
        #expect(key(KeyCode.rightArrow) == .passThrough)
    }

    @Test func returnFamily() {
        #expect(key(KeyCode.returnKey) == .runPrimary)
        #expect(CommandBarKeyMap.action(keyCode: CommandBarKeyMap.keypadEnter, modifiers: [], state: CommandBarKeyState()) == .runPrimary)
        #expect(key(KeyCode.returnKey, .command) == .runSecondary)
        #expect(key(KeyCode.returnKey, .shift) == .pasteResult)
    }

    @Test func commandShortcuts() {
        #expect(key(KeyCode.k, .command) == .toggleActionPanel)
        #expect(key(KeyCode.y, .command) == .toggleDetail)
        #expect(key(KeyCode.delete, .command) == .clearField)
        #expect(key(KeyCode.c, .command) == .copySelection)
        #expect(key(KeyCode.c, .command, CommandBarKeyState(fieldEmpty: false, fieldHasSelection: true)) == .passThrough)
        #expect(key(18, .command) == .runVisible(0))
        #expect(key(25, .command) == .runVisible(8))
        #expect(key(29, .command) == .passThrough)            // ⌘0 is not a row
        #expect(key(KeyCode.a, .command) == .passThrough)     // select all stays with the field
        #expect(key(KeyCode.delete) == .passThrough)          // plain backspace edits the query
    }

    @Test func tabFocusesControlThenCompletes() {
        #expect(key(KeyCode.tab, CommandBarKeyState(selectedHasControl: true, selectedHasCompletion: true)) == .focusControl)
        #expect(key(KeyCode.tab, CommandBarKeyState(selectedHasCompletion: true)) == .acceptCompletion)
        #expect(key(KeyCode.tab) == .consume)
    }

    @Test func escLadder() {
        let panel = CommandBarKeyState(actionPanelOpen: true, controlFocused: true, fieldEmpty: false)
        #expect(key(KeyCode.escape, panel) == .closeActionPanel)
        let control = CommandBarKeyState(controlFocused: true, fieldEmpty: false)
        #expect(key(KeyCode.escape, control) == .leaveControl)
        #expect(key(KeyCode.escape, CommandBarKeyState(fieldEmpty: false)) == .clearField)
        #expect(key(KeyCode.escape, CommandBarKeyState(fieldEmpty: false, escClearsFirst: false)) == .close)
        #expect(key(KeyCode.escape, CommandBarKeyState(fieldEmpty: true)) == .close)
    }

    @Test func actionPanelTakesEveryKey() {
        let open = CommandBarKeyState(actionPanelOpen: true)
        #expect(key(KeyCode.upArrow, open) == .actionPanelMove(-1))
        #expect(key(KeyCode.downArrow, open) == .actionPanelMove(1))
        #expect(key(KeyCode.n, .control, open) == .actionPanelMove(1))
        #expect(key(KeyCode.returnKey, open) == .actionPanelRun)
        #expect(key(KeyCode.delete, open) == .actionPanelBackspace)
        #expect(key(KeyCode.k, .command, open) == .closeActionPanel)
        #expect(key(KeyCode.c, chars: "c", open) == .actionPanelType("c"))
        #expect(key(KeyCode.c, .shift, chars: "C", open) == .actionPanelType("C"))
        #expect(key(KeyCode.c, .command, chars: "c", open) == .consume)
        #expect(key(KeyCode.leftArrow, chars: "\u{F702}", open) == .consume)
    }

    @Test func inlineControlKeys() {
        let focused = CommandBarKeyState(controlFocused: true)
        #expect(key(KeyCode.rightArrow, focused) == .adjustControl(1))
        #expect(key(KeyCode.leftArrow, focused) == .adjustControl(-1))
        #expect(key(KeyCode.rightArrow, .shift, focused) == .adjustControl(4))
        #expect(key(KeyCode.leftArrow, .shift, focused) == .adjustControl(-4))
        #expect(key(KeyCode.tab, focused) == .leaveControl)
        #expect(key(KeyCode.returnKey, focused) == .closeBar)
        #expect(key(KeyCode.downArrow, focused) == .move(1))
        #expect(key(KeyCode.a, chars: "a", focused) == .consume)
    }

    @Test func emojiGridArrows() {
        let grid = CommandBarKeyState(emojiGrid: true, fieldEmpty: false)
        #expect(key(KeyCode.leftArrow, grid) == .moveGrid(dx: -1, dy: 0))
        #expect(key(KeyCode.rightArrow, grid) == .moveGrid(dx: 1, dy: 0))
        #expect(key(KeyCode.upArrow, grid) == .moveGrid(dx: 0, dy: -1))
        #expect(key(KeyCode.downArrow, grid) == .moveGrid(dx: 0, dy: 1))
        #expect(key(KeyCode.downArrow, .option, grid) == .jumpSection(1))
    }

    @Test func gridMoveInTwoDimensions() {
        // Top hit row 0, grid of 20 cells at 1…20, one row after it (21); 22 rows in all.
        let move = { (index: Int, dx: Int, dy: Int) in
            CommandBarKeyMap.gridMove(from: index, dx: dx, dy: dy, start: 1, count: 20, total: 22)
        }
        #expect(move(1, 1, 0) == 2)
        #expect(move(1, -1, 0) == 1)          // clamps at the first cell
        #expect(move(20, 1, 0) == 20)         // and the last
        #expect(move(2, 0, 1) == 10)          // down one grid row (8 columns)
        #expect(move(10, 0, -1) == 2)
        #expect(move(2, 0, -1) == 0)          // up out of the grid to the row above
        #expect(move(15, 0, 1) == 20)         // above the partial last row: lands on the last cell
        #expect(move(19, 0, 1) == 21)         // from the last grid row: leaves to the next row
        #expect(CommandBarKeyMap.gridMove(from: 0, dx: 0, dy: -1, start: 0, count: 8, total: 8) == 0)
    }

    @Test func wrappedMove() {
        #expect(CommandBarKeyMap.wrapped(0, by: -1, count: 5) == 4)
        #expect(CommandBarKeyMap.wrapped(4, by: 1, count: 5) == 0)
        #expect(CommandBarKeyMap.wrapped(2, by: 1, count: 0) == 0)
    }
}
