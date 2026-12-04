import AppKit
import QalmCore

/// Everything a key in the history panel can mean (design spec 6.4).
enum PanelKey: Equatable, Sendable {
    case up, down, previousSection, nextSection
    case paste, pastePlain, copyOnly
    case togglePin, delete, undo
    case actions
    /// ⌘1…⌘9: paste the nth visible item.
    case quickPaste(Int)
    /// ⌥⌘1…⌥⌘5: copy the selected colour as the nth `ColorFormat`.
    case copyColorFormat(Int)
    case nextChip, previousChip
    case zoom, edit, open, reveal
    /// Leave zoom or edit › close the action panel › clear the field › close.
    case escape
    /// ⌘↩ while editing: paste the edited text.
    case pasteEdited
    /// Typing and backspace while the ⌘K panel is open (they filter its list).
    case actionType(String)
    case actionBackspace
    /// Consumed and ignored (keys the open action panel does not use).
    case ignore
}

/// The state of the panel that changes what a key means.
struct ClipboardKeyContext: Equatable, Sendable {
    var editing = false
    var actionsOpen = false
    /// The search field has text: ⌘⌫ and ⌘Z edit the field instead of the history.
    var hasQuery = false
}

/// Key code + modifiers → `PanelKey` (design spec 6.4). Pure; nil means "let the focused field
/// have it" (typing in the search field or the edit view).
enum ClipboardKeyMap {
    /// Key codes of the digit row 1…9.
    static let digitCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    static let keypadEnter: UInt16 = 76

    static func key(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?,
                    context: ClipboardKeyContext) -> PanelKey? {
        let mods = flags.intersection([.command, .shift, .option, .control])
        let isReturn = keyCode == UInt16(KeyCode.returnKey) || keyCode == keypadEnter

        if context.actionsOpen {
            switch keyCode {
            case UInt16(KeyCode.upArrow): return .up
            case UInt16(KeyCode.downArrow): return .down
            case UInt16(KeyCode.escape): return .escape
            case UInt16(KeyCode.delete) where mods.isEmpty: return .actionBackspace
            case UInt16(KeyCode.k) where mods == .command: return .actions
            default: break
            }
            if isReturn { return .paste }
            if mods.isDisjoint(with: [.command, .control]), let characters, !characters.isEmpty,
               characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
                return .actionType(characters)
            }
            return .ignore
        }

        if context.editing {
            if isReturn && mods == .command { return .pasteEdited }
            if keyCode == UInt16(KeyCode.escape) { return .escape }
            if keyCode == UInt16(KeyCode.e) && mods == .command { return .edit }
            return nil
        }

        if isReturn {
            if mods.isEmpty { return .paste }
            if mods == .shift { return .pastePlain }
            if mods == .command { return .copyOnly }
            return nil
        }
        if let index = digitCodes.firstIndex(of: keyCode) {
            if mods == .command { return .quickPaste(index + 1) }
            if mods == [.command, .option], index < ColorFormat.allCases.count { return .copyColorFormat(index + 1) }
            return nil
        }
        switch keyCode {
        case UInt16(KeyCode.upArrow):
            if mods.isEmpty { return .up }
            return mods == .option ? .previousSection : nil
        case UInt16(KeyCode.downArrow):
            if mods.isEmpty { return .down }
            return mods == .option ? .nextSection : nil
        case UInt16(KeyCode.tab):
            if mods.isEmpty { return .nextChip }
            return mods == .shift ? .previousChip : nil
        case UInt16(KeyCode.escape):
            return .escape
        default:
            break
        }
        guard mods == .command else { return nil }
        if context.hasQuery, keyCode == UInt16(KeyCode.delete) || keyCode == UInt16(KeyCode.z) {
            return nil   // the field's own delete-to-start and undo
        }
        switch keyCode {
        case UInt16(KeyCode.p): return .togglePin
        case UInt16(KeyCode.delete): return .delete
        case UInt16(KeyCode.z): return .undo
        case UInt16(KeyCode.k): return .actions
        case UInt16(KeyCode.y): return .zoom
        case UInt16(KeyCode.e): return .edit
        case UInt16(KeyCode.o): return .open
        case UInt16(KeyCode.r): return .reveal
        default: return nil
        }
    }
}

extension ClipboardKeyMap {
    /// ⌘Z and ⇧⌘Z for the focused text field. qalm has no Edit menu, so the panel sends these
    /// actions down the responder chain itself; only for keys the map above left to the field.
    static func fieldEditAction(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Selector? {
        let mods = flags.intersection([.command, .shift, .option, .control])
        guard keyCode == UInt16(KeyCode.z) else { return nil }
        if mods == .command { return Selector(("undo:")) }
        if mods == [.command, .shift] { return Selector(("redo:")) }
        return nil
    }
}
