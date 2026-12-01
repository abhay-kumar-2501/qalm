import CoreGraphics
import AvionicsCore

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

    /// Section 4.1 defaults: ⌃⌥ for placement, ⌃⌥⌘ arrows for moving between displays.
    var defaultCombo: KeyCombo {
        let ctrlOpt: ModifierSet = [.control, .option]
        let ctrlOptCmd: ModifierSet = [.control, .option, .command]
        switch self {
        case .leftHalf: return KeyCombo(keyCode: KeyCode.leftArrow, modifiers: ctrlOpt)
        case .rightHalf: return KeyCombo(keyCode: KeyCode.rightArrow, modifiers: ctrlOpt)
        case .topHalf: return KeyCombo(keyCode: KeyCode.upArrow, modifiers: ctrlOpt)
        case .bottomHalf: return KeyCombo(keyCode: KeyCode.downArrow, modifiers: ctrlOpt)
        case .topLeft: return KeyCombo(keyCode: KeyCode.u, modifiers: ctrlOpt)
        case .topRight: return KeyCombo(keyCode: KeyCode.i, modifiers: ctrlOpt)
        case .bottomLeft: return KeyCombo(keyCode: KeyCode.j, modifiers: ctrlOpt)
        case .bottomRight: return KeyCombo(keyCode: KeyCode.k, modifiers: ctrlOpt)
        case .firstThird: return KeyCombo(keyCode: KeyCode.d, modifiers: ctrlOpt)
        case .centerThird: return KeyCombo(keyCode: KeyCode.f, modifiers: ctrlOpt)
        case .lastThird: return KeyCombo(keyCode: KeyCode.g, modifiers: ctrlOpt)
        case .maximize: return KeyCombo(keyCode: KeyCode.returnKey, modifiers: ctrlOpt)
        case .center: return KeyCombo(keyCode: KeyCode.c, modifiers: ctrlOpt)
        case .nextDisplay: return KeyCombo(keyCode: KeyCode.rightArrow, modifiers: ctrlOptCmd)
        case .previousDisplay: return KeyCombo(keyCode: KeyCode.leftArrow, modifiers: ctrlOptCmd)
        }
    }

    /// Halves cycle 1/2, 2/3, 1/3 when the same key is pressed again.
    var cyclesSize: Bool {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return true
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
