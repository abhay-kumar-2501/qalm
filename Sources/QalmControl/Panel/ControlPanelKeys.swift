import Foundation
import QalmCore

/// What a key does in the control panel (design spec 5.1).
enum ControlPanelKey: Equatable, Sendable {
    /// ↑ (-1) / ↓ (+1): move focus.
    case move(Int)
    /// ← / →: adjust the focused control by this many steps (⇧ for 4).
    case adjust(Int)
    /// Space or Return: toggle or press the focused control.
    case activate
    /// 1…9: pick the nth output device (0-based).
    case pickOutput(Int)
    case mute, micMute, keepAwake, darkMode, lock
    case close
    /// Any other letter: close and open the command bar with it.
    case handOff(String)
}

/// The panel's key map. Pure: the panel's `sendEvent` feeds it the event's fields.
enum ControlPanelKeyMap {
    struct Input: Equatable, Sendable {
        var keyCode: UInt32
        /// `charactersIgnoringModifiers` (case follows ⇧).
        var characters: String
        var shift = false
        /// ⌘, ⌃ or ⌥ held: never ours, so menus and system shortcuts keep working.
        var otherModifiers = false
    }

    static func key(for input: Input) -> ControlPanelKey? {
        guard !input.otherModifiers else { return nil }
        let steps = input.shift ? 4 : 1
        switch input.keyCode {
        case KeyCode.upArrow: return .move(-1)
        case KeyCode.downArrow: return .move(1)
        case KeyCode.leftArrow: return .adjust(-steps)
        case KeyCode.rightArrow: return .adjust(steps)
        case KeyCode.space, KeyCode.returnKey, 76: return input.shift ? nil : .activate
        case KeyCode.escape: return .close
        default: break
        }
        guard input.characters.count == 1, let scalar = input.characters.unicodeScalars.first else { return nil }
        if !input.shift, let digit = Int(input.characters), (1...9).contains(digit) { return .pickOutput(digit - 1) }
        guard CharacterSet.letters.contains(scalar) else { return nil }
        let lower = input.characters.lowercased()
        switch lower {
        case "m": return input.shift ? .micMute : .mute
        case "a" where !input.shift: return .keepAwake
        case "d" where !input.shift: return .darkMode
        case "l" where !input.shift: return .lock
        default: return .handOff(input.characters)
        }
    }
}
