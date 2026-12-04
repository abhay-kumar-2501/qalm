import AppKit

/// Helpers for the menu bar menu: how a menu item shows its shortcut (or why it has none), and
/// which group each feature's items sit in. Pure AppKit values, no state.
@MainActor public enum MenuShortcut {
    /// Shown under a menu item whose shortcut could not be registered, in plain words and by cause.
    /// The item itself still works.
    public static func note(for conflict: HotkeyConflict) -> String {
        let fix = " — change it in Settings › Shortcuts"
        switch conflict {
        case .reservedBySystem: return "Shortcut reserved by macOS" + fix
        case .systemShortcutEnabled: return "Shortcut used by a macOS setting" + fix
        case .duplicateInQalm: return "Shortcut already used by another qalm feature" + fix
        case .registrationFailed: return "Shortcut in use by another app" + fix
        }
    }

    /// Shows the shortcut of the first of `hotkeys` that works. Only when none works and one
    /// clashes does it show that clash's note. Never disables the item: the menu always opens the feature.
    public static func decorate(_ item: NSMenuItem, hotkeys ids: [HotkeyID], registry: any HotkeyRegistering) {
        let states = ids.map { registry.state(of: $0) }
        let working = states.first { state in
            switch state {
            case .active, .suspended: true
            default: false
            }
        }
        decorate(item, state: working ?? states.first { $0.isConflict } ?? .unbound)
    }

    public static func decorate(_ item: NSMenuItem, hotkey id: HotkeyID, registry: any HotkeyRegistering) {
        decorate(item, hotkeys: [id], registry: registry)
    }

    public static func decorate(_ item: NSMenuItem, state: HotkeyState) {
        switch state {
        case .active(let combo), .suspended(let combo):
            if let key = keyEquivalent(for: combo.keyCode, command: combo.modifiers.contains(.command)) {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = combo.modifiers.eventFlags
            }
        case .conflict(_, let conflict):
            item.keyEquivalent = ""
            item.subtitle = note(for: conflict)
        case .unbound, .featureDisabled:
            break
        }
    }

    /// The character AppKit draws for a key: letters, digits and punctuation as themselves, plus
    /// Space, Tab, Return, Escape and the arrows. Nil for keys it cannot draw (function keys).
    static func keyEquivalent(for keyCode: UInt32, command: Bool = false) -> String? {
        switch keyCode {
        case KeyCode.space: return " "
        case KeyCode.tab: return "\t"
        case KeyCode.returnKey: return "\r"
        case KeyCode.escape: return "\u{1B}"
        case KeyCode.leftArrow: return String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!)
        case KeyCode.rightArrow: return String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!)
        case KeyCode.upArrow: return String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)
        case KeyCode.downArrow: return String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)
        default:
            guard KeyCode.isCharacterKey(keyCode), let name = KeyCode.name(for: keyCode, command: command), name.count == 1 else { return nil }
            return name.lowercased()
        }
    }
}

/// The groups of the menu bar menu and which feature's items go where. Every feature the user
/// can open has a place; features that only work in the background (`backgroundOnly`) have none.
public enum StatusMenuGroup: Int, CaseIterable, Sendable {
    case open, tools, system

    public var title: String {
        switch self {
        case .open: "Open"
        case .tools: "Tools"
        case .system: "System"
        }
    }
}

public enum StatusMenuLayout {
    /// Display order inside the menu, by feature.
    public static let order: [FeatureID] = [
        .launcher, .claude, .clipboard,
        .windows, .capture, .scale, .time, .autopilot, .automations,
        .telemetry, .control, .island, .sensors,
    ]

    /// Features with no menu item of their own: they show nothing until another feature uses them.
    public static let backgroundOnly: Set<FeatureID> = [.sensors]

    public static func group(for feature: FeatureID) -> StatusMenuGroup {
        switch feature {
        case .launcher, .claude, .clipboard: .open
        case .windows, .capture, .scale, .time, .autopilot, .automations: .tools
        case .telemetry, .control, .island, .sensors: .system
        }
    }

    /// Menu items already built by features, sorted into groups (empty groups left out).
    @MainActor public static func arrange(_ sections: [(feature: FeatureID, items: [NSMenuItem])])
        -> [(group: StatusMenuGroup, items: [NSMenuItem])] {
        StatusMenuGroup.allCases.compactMap { group in
            let items = sections
                .filter { group == Self.group(for: $0.feature) }
                .sorted { (order.firstIndex(of: $0.feature) ?? .max) < (order.firstIndex(of: $1.feature) ?? .max) }
                .flatMap(\.items)
            return items.isEmpty ? nil : (group, items)
        }
    }

    /// Menu items built by features whose own code the shell does not change (Clipboard, Telemetry):
    /// the shell adds their shortcut by title.
    public static let hotkeyByTitle: [String: HotkeyID] = [
        "Clipboard History": "clipboard.history",
        "Telemetry Dashboard": "telemetry.dashboard",
        "Network Test": "telemetry.networkTest",
        "Spec Card": "telemetry.specCard",
    ]
}
