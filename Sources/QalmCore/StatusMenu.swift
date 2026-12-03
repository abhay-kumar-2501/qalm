import AppKit

/// Helpers for the menu bar menu: how a menu item shows its shortcut (or why it has none), and
/// which group each feature's items sit in. Pure AppKit values, no state.
@MainActor public enum MenuShortcut {
    /// Shown under a menu item whose shortcut could not be registered. The item itself still works.
    public static let conflictNote = "Shortcut in use by another app — change in Settings"

    /// Shows the shortcut of the first of `hotkeys` that has a key, or the conflict note when
    /// that key is in use by something else. Never disables the item: the menu always opens the feature.
    public static func decorate(_ item: NSMenuItem, hotkeys ids: [HotkeyID], registry: any HotkeyRegistering) {
        let states = ids.map { registry.state(of: $0) }
        decorate(item, state: states.first { $0.combo != nil } ?? .unbound)
    }

    public static func decorate(_ item: NSMenuItem, hotkey id: HotkeyID, registry: any HotkeyRegistering) {
        decorate(item, hotkeys: [id], registry: registry)
    }

    public static func decorate(_ item: NSMenuItem, state: HotkeyState) {
        switch state {
        case .active(let combo), .suspended(let combo):
            show(combo, on: item)
        case .conflict:
            item.keyEquivalent = ""
            item.subtitle = conflictNote
        case .unbound, .featureDisabled:
            break
        }
    }

    /// A letter or digit key becomes a real key equivalent (macOS draws it right-aligned);
    /// other keys (Tab, arrows, Return) are written after the title instead.
    private static func show(_ combo: KeyCombo, on item: NSMenuItem) {
        let name = KeyCode.name(for: combo.keyCode) ?? ""
        if name.count == 1, KeyCode.isCharacterKey(combo.keyCode), !combo.modifiers.isEmpty {
            item.keyEquivalent = name.lowercased()
            item.keyEquivalentModifierMask = combo.modifiers.eventFlags
        } else if !item.title.hasSuffix(combo.displayString) {
            item.title += "   " + combo.displayString
        }
    }
}

/// The groups of the menu bar menu and which feature's items go where. Every feature the user
/// can open has a place; features that only work in the background (`backgroundOnly`) have none.
public enum StatusMenuGroup: Int, CaseIterable, Sendable {
    case open, tools, mac

    public var title: String {
        switch self {
        case .open: "Open"
        case .tools: "Tools"
        case .mac: "Mac"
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
        case .telemetry, .control, .island, .sensors: .mac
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
        "Clipboard History…": "clipboard.history",
        "Telemetry Dashboard": "telemetry.dashboard",
        "Network Test": "telemetry.networkTest",
        "Spec Card…": "telemetry.specCard",
    ]
}
