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

    /// The label printed on the key on the current layout ("V", "Ä", "."), or nil when unknown.
    public static func label(forKeyCode code: UInt32) -> String? {
        guard KeyCode.isCharacterKey(code), let text = current?.plain[code], !text.isEmpty else { return nil }
        let upper = text.uppercased()
        return upper.count == 1 ? upper : text   // "ß" stays "ß", not "SS"
    }

    // MARK: Reading the layout

    @MainActor private static func readCurrent() -> Table? {
        // A non-Latin layout (Russian, Arabic) cannot type "v": macOS then uses the Latin layout
        // for shortcuts, so ask it too.
        let sources = [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()]
        var plain: [UInt32: String] = [:]
        var command: [UInt32: String] = [:]
        for case let unmanaged? in sources {
            let source = unmanaged.takeRetainedValue()
            guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
            for code in KeyCode.characterKeyCodes {
                if plain[code] == nil, let text = translate(code, data: data, modifiers: 0), Self.isLatin(text) {
                    plain[code] = text
                }
                if command[code] == nil, let text = translate(code, data: data, modifiers: UInt32(cmdKey >> 8)),
                   Self.isLatin(text) {
                    command[code] = text
                }
            }
        }
        return plain.isEmpty ? nil : Table(plain: plain, command: command)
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
