import AppKit

public struct ModifierSet: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let command = ModifierSet(rawValue: 1 << 0)
    public static let option  = ModifierSet(rawValue: 1 << 1)
    public static let control = ModifierSet(rawValue: 1 << 2)
    public static let shift   = ModifierSet(rawValue: 1 << 3)

    // Carbon modifier bits (Events.h): cmdKey 1<<8, shiftKey 1<<9, optionKey 1<<11, controlKey 1<<12.
    static let carbonCommand: UInt32 = 1 << 8
    static let carbonShift: UInt32   = 1 << 9
    static let carbonOption: UInt32  = 1 << 11
    static let carbonControl: UInt32 = 1 << 12
    static let carbonMask: UInt32 = carbonCommand | carbonShift | carbonOption | carbonControl

    /// cmdKey | optionKey | controlKey | shiftKey, as Carbon expects them.
    public var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.command) { flags |= Self.carbonCommand }
        if contains(.option)  { flags |= Self.carbonOption }
        if contains(.control) { flags |= Self.carbonControl }
        if contains(.shift)   { flags |= Self.carbonShift }
        return flags
    }

    /// Inverse of `carbonFlags`; other bits are ignored.
    public init(carbonFlags: UInt32) {
        var set: ModifierSet = []
        if carbonFlags & Self.carbonCommand != 0 { set.insert(.command) }
        if carbonFlags & Self.carbonOption  != 0 { set.insert(.option) }
        if carbonFlags & Self.carbonControl != 0 { set.insert(.control) }
        if carbonFlags & Self.carbonShift   != 0 { set.insert(.shift) }
        self = set
    }

    /// From `NSEvent.modifierFlags` (e.g. in a shortcut recorder). Other flags are ignored.
    public init(_ flags: NSEvent.ModifierFlags) {
        var set: ModifierSet = []
        if flags.contains(.command) { set.insert(.command) }
        if flags.contains(.option)  { set.insert(.option) }
        if flags.contains(.control) { set.insert(.control) }
        if flags.contains(.shift)   { set.insert(.shift) }
        self = set
    }

    public var eventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.option)  { flags.insert(.option) }
        if contains(.control) { flags.insert(.control) }
        if contains(.shift)   { flags.insert(.shift) }
        return flags
    }

    /// Symbols in Apple's standard order: ⌃⌥⇧⌘.
    public var displayString: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option)  { s += "⌥" }
        if contains(.shift)   { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
}

public struct KeyCombo: Hashable, Codable, Sendable, CustomStringConvertible {
    public var keyCode: UInt32               // kVK_* virtual key code
    public var modifiers: ModifierSet
    public init(keyCode: UInt32, modifiers: ModifierSet) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// e.g. "⌃⌥⌘Space", "⌃⌥←", "⌘⇧V" is written "⇧⌘V".
    public var displayString: String {
        modifiers.displayString + (KeyCode.name(for: keyCode, command: modifiers.contains(.command)) ?? "Key\(keyCode)")
    }

    public var description: String { displayString }

    /// Parses either the display form ("⌃⌥⌘Space", "⌃⌥⇧Tab", "⌃⌥←") or a word form
    /// ("ctrl+opt+cmd+space", "Control+Option+Left", "cmd+shift+v"). Case-insensitive.
    /// Returns nil for an unknown key name or an empty key.
    public init?(string: String) {
        var text = string.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        var mods: ModifierSet = []

        // Leading modifier symbols.
        while let first = text.first, let m = KeyCombo.symbolModifier(first) {
            mods.insert(m)
            text.removeFirst()
        }

        // Word form: tokens joined by "+". A key named "+" is not supported (it is ⇧= on ANSI).
        if KeyCode.code(named: text) == nil, text.count > 1, text.contains("+") {
            var tokens = text.split(separator: "+", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard let keyToken = tokens.popLast(), !keyToken.isEmpty else { return nil }
            for token in tokens {
                var t = Substring(token)
                while let f = t.first, let m = KeyCombo.symbolModifier(f) { mods.insert(m); t.removeFirst() }
                if t.isEmpty { continue }
                guard let m = KeyCombo.wordModifier(String(t)) else { return nil }
                mods.insert(m)
            }
            text = keyToken
            while let f = text.first, text.count > 1, let m = KeyCombo.symbolModifier(f) {
                mods.insert(m); text.removeFirst()
            }
        }

        guard let code = KeyCode.code(named: text, command: mods.contains(.command)) else { return nil }
        self.init(keyCode: code, modifiers: mods)
    }

    /// From a keyDown event (shortcut recorder).
    public init(event: NSEvent) {
        self.init(keyCode: UInt32(event.keyCode), modifiers: ModifierSet(event.modifierFlags))
    }

    private static func symbolModifier(_ c: Character) -> ModifierSet? {
        switch c {
        case "⌘": return .command
        case "⌥": return .option
        case "⌃": return .control
        case "⇧": return .shift
        default: return nil
        }
    }

    private static func wordModifier(_ word: String) -> ModifierSet? {
        switch word.lowercased() {
        case "cmd", "command", "super", "meta": return .command
        case "opt", "option", "alt": return .option
        case "ctrl", "control", "ctl": return .control
        case "shift": return .shift
        default: return nil
        }
    }
}

/// macOS virtual key codes (`kVK_*` from Carbon's Events.h) with display names.
public enum KeyCode {
    public static let a: UInt32 = 0, s: UInt32 = 1, d: UInt32 = 2, f: UInt32 = 3, h: UInt32 = 4
    public static let g: UInt32 = 5, z: UInt32 = 6, x: UInt32 = 7, c: UInt32 = 8, v: UInt32 = 9
    public static let b: UInt32 = 11, q: UInt32 = 12, w: UInt32 = 13, e: UInt32 = 14, r: UInt32 = 15
    public static let y: UInt32 = 16, t: UInt32 = 17, o: UInt32 = 31, u: UInt32 = 32, i: UInt32 = 34
    public static let p: UInt32 = 35, l: UInt32 = 37, j: UInt32 = 38, k: UInt32 = 40, n: UInt32 = 45
    public static let m: UInt32 = 46
    public static let returnKey: UInt32 = 36
    public static let tab: UInt32 = 48
    public static let space: UInt32 = 49
    public static let delete: UInt32 = 51
    public static let escape: UInt32 = 53
    public static let forwardDelete: UInt32 = 117
    public static let home: UInt32 = 115, end: UInt32 = 119, pageUp: UInt32 = 116, pageDown: UInt32 = 121
    public static let leftArrow: UInt32 = 123, rightArrow: UInt32 = 124
    public static let downArrow: UInt32 = 125, upArrow: UInt32 = 126

    /// (code, display name, extra accepted names)
    private static let table: [(UInt32, String, [String])] = {
        var t: [(UInt32, String, [String])] = [
            (0, "A", []), (1, "S", []), (2, "D", []), (3, "F", []), (4, "H", []), (5, "G", []),
            (6, "Z", []), (7, "X", []), (8, "C", []), (9, "V", []), (11, "B", []), (12, "Q", []),
            (13, "W", []), (14, "E", []), (15, "R", []), (16, "Y", []), (17, "T", []),
            (31, "O", []), (32, "U", []), (34, "I", []), (35, "P", []), (37, "L", []), (38, "J", []),
            (40, "K", []), (45, "N", []), (46, "M", []),
            (18, "1", []), (19, "2", []), (20, "3", []), (21, "4", []), (23, "5", []), (22, "6", []),
            (26, "7", []), (28, "8", []), (25, "9", []), (29, "0", []),
            (24, "=", ["equal", "equals"]), (27, "-", ["minus"]), (30, "]", ["rightbracket"]),
            (33, "[", ["leftbracket"]), (39, "'", ["quote"]), (41, ";", ["semicolon"]),
            (42, "\\", ["backslash"]), (43, ",", ["comma"]), (44, "/", ["slash"]),
            (47, ".", ["period"]), (50, "`", ["grave", "backtick"]), (10, "§", ["section"]),
            (36, "Return", ["↩", "enter", "ret"]), (48, "Tab", ["⇥"]), (49, "Space", ["spacebar", "␣"]),
            (51, "⌫", ["delete", "backspace"]), (53, "Esc", ["escape", "⎋"]),
            (117, "⌦", ["forwarddelete", "fwddelete", "del"]), (114, "Help", []),
            (115, "Home", ["↖"]), (119, "End", ["↘"]), (116, "PageUp", ["⇞", "pgup"]),
            (121, "PageDown", ["⇟", "pgdn"]),
            (123, "←", ["left", "leftarrow"]), (124, "→", ["right", "rightarrow"]),
            (125, "↓", ["down", "downarrow"]), (126, "↑", ["up", "uparrow"]),
            (65, "Keypad.", ["keypaddecimal"]), (67, "Keypad*", ["keypadmultiply"]),
            (69, "Keypad+", ["keypadplus"]), (71, "KeypadClear", []), (75, "Keypad/", ["keypaddivide"]),
            (76, "KeypadEnter", []), (78, "Keypad-", ["keypadminus"]), (81, "Keypad=", ["keypadequals"]),
            (82, "Keypad0", []), (83, "Keypad1", []), (84, "Keypad2", []), (85, "Keypad3", []),
            (86, "Keypad4", []), (87, "Keypad5", []), (88, "Keypad6", []), (89, "Keypad7", []),
            (91, "Keypad8", []), (92, "Keypad9", []),
        ]
        for (index, code) in functionKeyCodes.enumerated() {
            t.append((code, "F\(index + 1)", []))
        }
        return t
    }()

    /// F1 ... F20 in order.
    static let functionKeyCodes: [UInt32] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
                                             103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    static let arrowKeyCodes: Set<UInt32> = [123, 124, 125, 126]
    /// Letters, digits and punctuation: keys that type a character.
    static let characterKeyCodes: Set<UInt32> = Set(
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25,
         26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 50])

    private static let nameByCode: [UInt32: String] = Dictionary(
        table.map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })
    private static let codeByName: [String: UInt32] = {
        var d: [String: UInt32] = [:]
        for (code, name, aliases) in table {
            for n in [name] + aliases where d[n.lowercased()] == nil { d[n.lowercased()] = code }
        }
        return d
    }()

    /// What the key is called on the keyboard in use: letters, digits and punctuation follow the
    /// current layout (code 9 is "V" on US, "." on Dvorak); named keys (Space, arrows) never change.
    public static func name(for keyCode: UInt32, command: Bool = false) -> String? {
        KeyboardLayout.label(forKeyCode: keyCode, command: command) ?? nameByCode[keyCode]
    }

    /// The key called `name`. A single character is looked up on the current layout first, so what
    /// `name(for:)` prints parses back to the same key; other names (Space, F5, arrows) are fixed.
    public static func code(named name: String, command: Bool = false) -> UInt32? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let onLayout = KeyboardLayout.keyCode(forLabel: trimmed, command: command) { return onLayout }
        return codeByName[trimmed.lowercased()]
    }

    public static func isFunctionKey(_ code: UInt32) -> Bool { functionKeyCodes.contains(code) }
    public static func isArrowKey(_ code: UInt32) -> Bool { arrowKeyCodes.contains(code) }
    public static func isCharacterKey(_ code: UInt32) -> Bool { characterKeyCodes.contains(code) }
}
