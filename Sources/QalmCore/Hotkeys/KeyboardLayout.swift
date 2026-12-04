import Carbon
import Foundation
import Synchronization

/// Which virtual key types which character on the keyboard layout in use.
///
/// Virtual key codes are positions on the keyboard, not letters: key code 9 is "V" on a US
/// keyboard but "." on Dvorak and "Ä" on a Swedish one. qalm needs the letter in two places: to
/// post ⌘C, ⌘V and ⌃⌘Q (`KeystrokePoster`), and to write a hotkey the way the user sees it on
/// the keys (`KeyCode.name(for:)`).
///
/// `refresh()` reads the layout through Text Input Sources (main thread only) and stores a small
/// table; every reader just looks in that table, from any thread. Until the first refresh, and
/// when the layout cannot be read, everything falls back to the US (ANSI) key codes.
public enum KeyboardLayout {
    /// Characters typed by each virtual key (0...50) without modifiers, and with ⌘ held.
    /// "With ⌘" matters for layouts like "Dvorak - QWERTY ⌘", where shortcuts use QWERTY.
    public struct Table: Sendable, Equatable {
        public var plain: [UInt32: String]
        public var command: [UInt32: String]
        public init(plain: [UInt32: String], command: [UInt32: String]? = nil) {
            self.plain = plain
            self.command = command ?? plain
        }
    }

    private static let live = Mutex<Table?>(nil)
    /// Tests install a table for the duration of a closure; it is task-local, so tests that run
    /// in parallel never see each other's layout.
    @TaskLocal public static var override: Table?

    private static var current: Table? { override ?? live.withLock { $0 } }

    /// Reads the current layout. Call on the main thread at launch and after every input source
    /// change. Leaves the previous table in place if the layout cannot be read.
    @MainActor public static func refresh() {
        guard let table = readCurrent() else { return }
        live.withLock { $0 = table }
    }

    /// The key that types `character` (a lowercase letter) as a ⌘ shortcut on the current layout.
    /// `fallback` is the US key code, used when the layout is unknown or has no such key.
    public static func keyCode(forShortcut character: Character, fallback: UInt32) -> UInt32 {
        guard let table = current else { return fallback }
        let wanted = String(character).lowercased()
        for code in KeyCode.characterKeyCodes.sorted() where table.command[code]?.lowercased() == wanted {
            return code
        }
        return fallback
    }

    /// The label of the key on the current layout ("V", "Ä", "."), or nil when unknown. With
    /// `command` it is what the key means under ⌘ (differs on "Dvorak - QWERTY ⌘").
    public static func label(forKeyCode code: UInt32, command: Bool = false) -> String? {
        guard KeyCode.isCharacterKey(code), let table = current,
              let text = (command ? table.command[code] : table.plain[code]) ?? table.plain[code],
              !text.isEmpty else { return nil }
        let upper = text.uppercased()
        return upper.count == 1 ? upper : text   // "ß" stays "ß", not "SS"
    }

    /// The key whose label is `text` on the current layout (the inverse of `label`), or nil.
    public static func keyCode(forLabel text: String, command: Bool = false) -> UInt32? {
        guard text.count == 1 else { return nil }
        let wanted = text.lowercased()
        return KeyCode.characterKeyCodes.sorted().first { label(forKeyCode: $0, command: command)?.lowercased() == wanted }
    }

    // MARK: Reading the layout

    @MainActor private static func readCurrent() -> Table? {
        // One layout for everything. A non-Latin layout (Russian, Arabic) cannot type "v": macOS
        // then uses the Latin layout for shortcuts, so all labels come from that one, never a mix.
        guard let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        var source = current
        if !isASCIICapable(current), let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            source = ascii
        }
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        return makeTable(plain: { translate($0, data: data, modifiers: 0) },
                         command: { translate($0, data: data, modifiers: UInt32(cmdKey >> 8)) })
    }

    @MainActor private static func isASCIICapable(_ source: TISInputSource) -> Bool {
        guard let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else { return true }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(property).takeUnretainedValue())
    }

    /// Builds the table from per-key lookups, keeping only Latin characters. Pure (tests).
    static func makeTable(plain: (UInt32) -> String?, command: (UInt32) -> String?) -> Table? {
        var plainMap: [UInt32: String] = [:]
        var commandMap: [UInt32: String] = [:]
        for code in KeyCode.characterKeyCodes {
            if let text = plain(code), isLatin(text) { plainMap[code] = text }
            if let text = command(code), isLatin(text) { commandMap[code] = text }
        }
        return plainMap.isEmpty ? nil : Table(plain: plainMap, command: commandMap)
    }

    /// Accepts digits, punctuation and Latin letters; rejects Cyrillic, Arabic and the like.
    private static func isLatin(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.value < 0x250 }
    }

    private static func translate(_ code: UInt32, data: CFData, modifiers: UInt32) -> String? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), modifiers,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                           &deadKeys, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length)
        return text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F } ? text : nil
    }
}
