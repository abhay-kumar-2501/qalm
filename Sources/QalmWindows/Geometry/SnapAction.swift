import CoreGraphics
import QalmCore

/// Every keyboard placement action. The raw value is the hotkey ID suffix (`windows.<rawValue>`).
enum SnapAction: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird
    case maximize, center
    case nextDisplay, previousDisplay

    var hotkeyID: HotkeyID { HotkeyID(rawValue: "windows.\(rawValue)") }

    var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeft: return "Top Left Quarter"
        case .topRight: return "Top Right Quarter"
        case .bottomLeft: return "Bottom Left Quarter"
        case .bottomRight: return "Bottom Right Quarter"
        case .firstThird: return "First Third"
        case .centerThird: return "Center Third"
        case .lastThird: return "Last Third"
        case .maximize: return "Maximize"
        case .center: return "Center"
        case .nextDisplay: return "Move to Next Display"
        case .previousDisplay: return "Move to Previous Display"
        }
    }

    /// The name in the shortcut list: sentence case ("Top left quarter").
    var shortcutTitle: String { String(title.prefix(1)) + title.dropFirst().lowercased() }

    /// v2 defaults (spec 2.1): hold ⌃⌥ and press one key. Only the halves, maximize and center
    /// carry one; quarters, thirds and the display moves are command-bar commands that can be
    /// bound in Settings > Shortcuts.
    var defaultCombo: KeyCombo? {
        let ctrlOpt: ModifierSet = [.control, .option]
        switch self {
        case .leftHalf: return KeyCombo(keyCode: KeyCode.leftArrow, modifiers: ctrlOpt)
        case .rightHalf: return KeyCombo(keyCode: KeyCode.rightArrow, modifiers: ctrlOpt)
        case .topHalf: return KeyCombo(keyCode: KeyCode.upArrow, modifiers: ctrlOpt)
        case .bottomHalf: return KeyCombo(keyCode: KeyCode.downArrow, modifiers: ctrlOpt)
        case .maximize: return KeyCombo(keyCode: KeyCode.returnKey, modifiers: ctrlOpt)
        case .center: return KeyCombo(keyCode: KeyCode.c, modifiers: ctrlOpt)
        case .topLeft, .topRight, .bottomLeft, .bottomRight,
             .firstThird, .centerThird, .lastThird, .nextDisplay, .previousDisplay:
            return nil
        }
    }

    /// The side halves cycle 1/2, 2/3, 1/3 when the same key is pressed again (spec 2.6). The
    /// top and bottom halves are always the half.
    var cyclesSize: Bool {
        switch self {
        case .leftHalf, .rightHalf: return true
        default: return false
        }
    }

    /// Actions that change the window's size. `center` and the display moves keep the size when
    /// it fits, so they need only the position to be settable (a non-resizable window can still
    /// be centred or moved to another display).
    var resizes: Bool {
        switch self {
        case .center, .nextDisplay, .previousDisplay: return false
        default: return true
        }
    }

    var displayOffset: Int? {
        switch self {
        case .nextDisplay: return 1
        case .previousDisplay: return -1
        default: return nil
        }
    }
}
