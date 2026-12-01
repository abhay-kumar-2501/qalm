import Carbon

/// One entry of the system's symbolic hotkey table, as `CopySymbolicHotKeys` reports it.
public struct SystemShortcut: Sendable, Equatable {
    public var keyCode: UInt32
    /// Carbon modifier bits, possibly including the function-key flag `0x20000`.
    public var carbonModifiers: UInt32
    public var enabled: Bool
    public init(keyCode: UInt32, carbonModifiers: UInt32, enabled: Bool) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.enabled = enabled
    }
}

/// Source of the live system shortcut list (section 4.3 step 2). Injectable for tests.
public protocol SystemShortcutProviding: Sendable {
    func symbolicHotKeys() -> [SystemShortcut]
}

/// Reads the live table with `CopySymbolicHotKeys` (public Carbon API).
public struct LiveSystemShortcuts: SystemShortcutProviding {
    public init() {}

    public func symbolicHotKeys() -> [SystemShortcut] {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let array = unmanaged?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return array.compactMap { entry in
            guard let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                  let mods = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value
            else { return nil }
            let enabled = (entry[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue ?? false
            return SystemShortcut(keyCode: code, carbonModifiers: mods, enabled: enabled)
        }
    }
}

/// The static reserve list and the comparison rules of section 4.3 steps 1 and 2.
public enum SystemShortcutTable {
    /// Carbon `kEventKeyModifierFnMask`.
    public static let functionKeyFlag: UInt32 = 0x20000

    /// Combos Avionics never accepts, even when the system would allow them (section 4.2 "Never used").
    public static let reservedCombos: [(combo: KeyCombo, name: String)] = {
        func k(_ code: UInt32, _ mods: ModifierSet) -> KeyCombo { KeyCombo(keyCode: code, modifiers: mods) }
        var list: [(KeyCombo, String)] = [
            (k(KeyCode.space, [.command]), "Spotlight"),
            (k(KeyCode.space, [.command, .option]), "Finder search"),
            (k(KeyCode.space, [.control, .command]), "Emoji & Symbols"),
            (k(KeyCode.tab, [.command]), "App switcher"),
            (k(KeyCode.tab, [.command, .shift]), "App switcher"),
            (k(KeyCode.tab, [.control]), "Next tab in apps"),
            (k(KeyCode.tab, [.control, .shift]), "Previous tab in apps"),
            (k(KeyCode.leftArrow, [.control]), "Move one Space left"),
            (k(KeyCode.rightArrow, [.control]), "Move one Space right"),
            (k(KeyCode.upArrow, [.control]), "Mission Control"),
            (k(KeyCode.downArrow, [.control]), "App Exposé"),
            (k(KeyCode.q, [.control, .command]), "Lock Screen"),
            (k(KeyCode.f, [.control, .command]), "Full screen"),
            (k(KeyCode.d, [.control, .command]), "Look Up"),
            (k(KeyCode.d, [.option, .command]), "Show or hide the Dock"),
            (k(KeyCode.escape, [.option, .command]), "Force Quit"),
            (k(KeyCode.space, [.option]), "Types a non-breaking space"),
            (k(KeyCode.tab, [.option]), "Inserts a tab in table cells"),
            (k(KeyCode.tab, [.option, .shift]), "Option-Tab in apps"),
        ]
        // ⌃⇧⌘3/4/5/6: screenshots to the clipboard.
        for digit: UInt32 in [20, 21, 23, 22] {
            list.append((k(digit, [.control, .shift, .command]), "Screenshot to clipboard"))
        }
        return list
    }()

    /// Names for well-known system shortcuts, used to label step 2 hits.
    static let knownSystemNames: [KeyCombo: String] = {
        func k(_ code: UInt32, _ mods: ModifierSet) -> KeyCombo { KeyCombo(keyCode: code, modifiers: mods) }
        var d: [KeyCombo: String] = [
            k(KeyCode.space, [.control]): "Select the previous input source",
            k(KeyCode.space, [.control, .option]): "Select next source in Input menu",
            k(KeyCode.space, [.command]): "Spotlight",
            k(KeyCode.space, [.command, .option]): "Finder search window",
            k(KeyCode.leftArrow, [.control]): "Move left a space",
            k(KeyCode.rightArrow, [.control]): "Move right a space",
            k(KeyCode.upArrow, [.control]): "Mission Control",
            k(KeyCode.downArrow, [.control]): "Application windows",
            k(50, [.command]): "Move focus to next window",
            k(20, [.shift, .command]): "Screenshot",
            k(21, [.shift, .command]): "Screenshot of selected area",
            k(23, [.shift, .command]): "Screenshot and recording options",
            k(44, [.shift, .command]): "Show Help menu",
            k(KeyCode.d, [.option, .command]): "Turn Dock hiding on or off",
            k(28, [.option, .command]): "Zoom",
            k(28, [.control, .option, .command]): "Invert colors",
        ]
        let fNames = ["Move focus to the menu bar", "Move focus to the Dock",
                      "Move focus to active or next window", "Move focus to the window toolbar",
                      "Move focus to the floating window", "Turn keyboard access on or off",
                      "Move focus to status menus"]
        for (i, name) in fNames.enumerated() { d[k(KeyCode.functionKeyCodes[i + 1], [.control])] = name }
        return d
    }()

    /// Step 1. Returns the reason when `combo` is on the static reserve list.
    public static func reservedName(for combo: KeyCombo) -> String? {
        let mods = combo.modifiers
        if mods.isEmpty { return "Key without a modifier" }
        if mods == [.shift] { return "Shift-only combination (typing)" }
        if KeyCode.isCharacterKey(combo.keyCode) {
            if mods == [.command] || mods == [.command, .shift] {
                return "Application menu shortcut (\(combo.displayString))"
            }
            if mods == [.option] || mods == [.option, .shift] {
                return "Types a special character (\(combo.displayString))"
            }
        }
        return reservedCombos.first { $0.combo == combo }?.name
    }

    /// Step 2. True when an enabled entry of `shortcuts` uses `combo`. For arrow and function
    /// keys the function-key flag is ignored, which errs toward reporting a conflict. Other
    /// entries that require the Globe/fn key cannot clash with a Carbon hotkey.
    public static func enabledShortcutMatches(_ combo: KeyCombo, in shortcuts: [SystemShortcut]) -> Bool {
        let wanted = combo.modifiers.carbonFlags
        let ignoresFn = KeyCode.isArrowKey(combo.keyCode) || KeyCode.isFunctionKey(combo.keyCode)
        for entry in shortcuts where entry.enabled && entry.keyCode == combo.keyCode {
            var mods = entry.carbonModifiers
            if mods & functionKeyFlag != 0 {
                guard ignoresFn else { continue }
                mods &= ~functionKeyFlag
            }
            if mods & ModifierSet.carbonMask == wanted {
                return true
            }
        }
        return false
    }

    /// Best-effort name for a system shortcut (the symbolic hotkey table carries no names).
    public static func systemName(for combo: KeyCombo) -> String? {
        knownSystemNames[combo]
    }
}
