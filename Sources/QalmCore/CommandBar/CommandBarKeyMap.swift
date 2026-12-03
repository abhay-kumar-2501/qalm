import AppKit

/// What a key press in the command bar does (design spec 3.12).
public enum CommandBarKeyAction: Equatable, Sendable {
    /// Not ours: the field handles it (typing, caret movement, ⌘A, ⌘V…).
    case passThrough
    /// Ours, and nothing to do (Tab on a row with neither control nor completion).
    case consume
    case move(Int)
    /// Emoji grid movement.
    case moveGrid(dx: Int, dy: Int)
    /// ⌥↑ ⌥↓.
    case jumpSection(Int)
    case runPrimary
    /// ⌘↩: first secondary action.
    case runSecondary
    /// ⇧↩: paste the answer into the target app, or the row's ⇧↩ secondary.
    case pasteResult
    /// ⌘1…⌘9 (0-based).
    case runVisible(Int)
    case toggleActionPanel
    case closeActionPanel
    case actionPanelMove(Int)
    case actionPanelRun
    case actionPanelBackspace
    case actionPanelType(String)
    /// Tab on a row with an inline control.
    case focusControl
    /// Tab on a row with a completion.
    case acceptCompletion
    /// Tab or Esc while a control has focus.
    case leaveControl
    /// ← → while a control has focus; ⇧ multiplies by 4.
    case adjustControl(Double)
    /// Return while a control has focus: the change is already applied, the bar leaves.
    case closeBar
    case toggleDetail
    /// ⌘C with no text selection in the field.
    case copySelection
    /// ⌘⌫, or Esc on a non-empty field.
    case clearField
    /// Esc with nothing else to unwind: fade out and close.
    case close
}

/// The state the key map needs. Pure value; the controller fills it from its model.
public struct CommandBarKeyState: Equatable, Sendable {
    public var actionPanelOpen = false
    public var controlFocused = false
    /// The emoji grid is on screen and the selection is in it (← → move in the grid).
    public var emojiGrid = false
    public var fieldEmpty = true
    public var fieldHasSelection = false
    public var escClearsFirst = true
    public var selectedHasControl = false
    public var selectedHasCompletion = false
    /// An input method (Chinese, Japanese, Korean…) is composing text in the field: every key,
    /// Return and Esc included, belongs to the input method until it commits.
    public var composing = false

    public init(actionPanelOpen: Bool = false, controlFocused: Bool = false, emojiGrid: Bool = false,
                fieldEmpty: Bool = true, fieldHasSelection: Bool = false, escClearsFirst: Bool = true,
                selectedHasControl: Bool = false, selectedHasCompletion: Bool = false, composing: Bool = false) {
        self.composing = composing
        self.actionPanelOpen = actionPanelOpen
        self.controlFocused = controlFocused
        self.emojiGrid = emojiGrid
        self.fieldEmpty = fieldEmpty
        self.fieldHasSelection = fieldHasSelection
        self.escClearsFirst = escClearsFirst
        self.selectedHasControl = selectedHasControl
        self.selectedHasCompletion = selectedHasCompletion
    }
}

/// The command bar keyboard map (spec 3.12) as a pure function, so it is unit-tested.
public enum CommandBarKeyMap {
    public static let keypadEnter: UInt16 = 76
    /// Key codes of 1…9 on the main row.
    public static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    public static func action(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String? = nil,
                              state: CommandBarKeyState) -> CommandBarKeyAction {
        let mods = modifiers.intersection([.command, .option, .control, .shift])
        let code = UInt32(keyCode)
        let isReturn = code == KeyCode.returnKey || keyCode == keypadEnter

        // 0. Marked text: Return picks the input method's candidate, not the top result.
        if state.composing { return .passThrough }

        // 1. The ⌘K panel takes every key while open.
        if state.actionPanelOpen {
            switch code {
            case KeyCode.escape: return .closeActionPanel
            case KeyCode.upArrow: return .actionPanelMove(-1)
            case KeyCode.downArrow: return .actionPanelMove(1)
            case KeyCode.delete: return .actionPanelBackspace
            default: break
            }
            if isReturn { return .actionPanelRun }
            if mods == [.command], code == KeyCode.k { return .closeActionPanel }
            if mods == [.control], code == KeyCode.n { return .actionPanelMove(1) }
            if mods == [.control], code == KeyCode.p { return .actionPanelMove(-1) }
            if mods.isDisjoint(with: [.command, .control]), let characters, !characters.isEmpty,
               characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
                return .actionPanelType(characters)
            }
            return .consume
        }

        // 2. An inline control with key focus.
        if state.controlFocused {
            switch code {
            case KeyCode.escape, KeyCode.tab: return .leaveControl
            case KeyCode.leftArrow: return .adjustControl(mods.contains(.shift) ? -4 : -1)
            case KeyCode.rightArrow: return .adjustControl(mods.contains(.shift) ? 4 : 1)
            case KeyCode.upArrow: return .move(-1)
            case KeyCode.downArrow: return .move(1)
            default: break
            }
            if isReturn { return .closeBar }
            return .consume
        }

        // 3. The field.
        if code == KeyCode.escape {
            if !state.fieldEmpty, state.escClearsFirst { return .clearField }
            return .close
        }
        if isReturn {
            if mods.contains(.command) { return .runSecondary }
            if mods.contains(.shift) { return .pasteResult }
            return .runPrimary
        }
        if code == KeyCode.tab, mods.isEmpty {
            if state.selectedHasControl { return .focusControl }
            if state.selectedHasCompletion { return .acceptCompletion }
            return .consume
        }
        if state.emojiGrid, mods.isDisjoint(with: [.command, .option, .control]) {
            switch code {
            case KeyCode.leftArrow: return .moveGrid(dx: -1, dy: 0)
            case KeyCode.rightArrow: return .moveGrid(dx: 1, dy: 0)
            case KeyCode.upArrow: return .moveGrid(dx: 0, dy: -1)
            case KeyCode.downArrow: return .moveGrid(dx: 0, dy: 1)
            default: break
            }
        }
        switch code {
        case KeyCode.upArrow: return mods.contains(.option) ? .jumpSection(-1) : .move(-1)
        case KeyCode.downArrow: return mods.contains(.option) ? .jumpSection(1) : .move(1)
        default: break
        }
        if mods == [.control] {
            if code == KeyCode.n { return .move(1) }
            if code == KeyCode.p { return .move(-1) }
        }
        if mods == [.command] {
            switch code {
            case KeyCode.k: return .toggleActionPanel
            case KeyCode.y: return .toggleDetail
            case KeyCode.delete: return .clearField
            case KeyCode.c: return state.fieldHasSelection ? .passThrough : .copySelection
            default: break
            }
            if let index = digitKeyCodes.firstIndex(of: keyCode) { return .runVisible(index) }
        }
        return .passThrough
    }

    /// Selection after an arrow in the emoji grid. `start` is the flat index of the first cell,
    /// `count` the number of cells, `total` the number of rows in the whole list. Moving up out
    /// of the first grid row or down out of the last leaves the grid to the neighbouring row.
    public static func gridMove(from index: Int, dx: Int, dy: Int, start: Int, count: Int,
                                columns: Int = CommandBarLayout.emojiColumns, total: Int) -> Int {
        guard total > 0 else { return 0 }
        guard count > 0, index >= start, index < start + count else {
            return min(max(index + dx + dy, 0), total - 1)
        }
        let cell = index - start
        if dx != 0 {
            return start + min(max(cell + dx, 0), count - 1)
        }
        let target = cell + dy * columns
        if target < 0 { return start > 0 ? start - 1 : index }
        if target >= count {
            // Down from a cell above a partial last row lands on the last cell; from the last row, leave.
            let lastRow = (count - 1) / columns
            if cell / columns < lastRow { return start + count - 1 }
            return start + count < total ? start + count : index
        }
        return start + target
    }

    /// Wrapping selection move over `count` rows.
    public static func wrapped(_ index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + delta) % count + count) % count
    }
}
