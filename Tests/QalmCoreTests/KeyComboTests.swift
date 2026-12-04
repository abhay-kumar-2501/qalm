import Foundation
import Testing
@testable import QalmCore

@Suite struct KeyComboTests {
    @Test func displayStrings() {
        #expect(KeyCombo.k(49, [.control, .option, .command]).displayString == "⌃⌥⌘Space")
        #expect(KeyCombo.k(48, [.control, .option, .shift]).displayString == "⌃⌥⇧Tab")
        #expect(KeyCombo.k(123, [.control, .option]).displayString == "⌃⌥←")
        #expect(KeyCombo.k(9, [.command, .shift]).displayString == "⇧⌘V")
        #expect(KeyCombo.k(36, [.control, .option]).displayString == "⌃⌥Return")
        #expect(KeyCombo.k(103, []).displayString == "F11")
    }

    @Test func parsesDisplayForm() {
        #expect(KeyCombo(string: "⌃⌥⌘Space") == .k(49, [.control, .option, .command]))
        #expect(KeyCombo(string: "⌃⌥⇧Tab") == .k(48, [.control, .option, .shift]))
        #expect(KeyCombo(string: "⌃⌥←") == .k(123, [.control, .option]))
        #expect(KeyCombo(string: "⌃⌥⌘C") == .k(8, [.control, .option, .command]))
        #expect(KeyCombo(string: "⌘-") == .k(27, [.command]))
    }

    @Test func parsesWordForm() {
        #expect(KeyCombo(string: "ctrl+opt+cmd+space") == .k(49, [.control, .option, .command]))
        #expect(KeyCombo(string: "Control+Option+Left") == .k(123, [.control, .option]))
        #expect(KeyCombo(string: "cmd + shift + v") == .k(9, [.command, .shift]))
        #expect(KeyCombo(string: "alt+return") == .k(36, [.option]))
        #expect(KeyCombo(string: "ctrl+opt+u") == .k(32, [.control, .option]))
        #expect(KeyCombo(string: "f5") == .k(96, []))
        #expect(KeyCombo(string: "Keypad+") == .k(69, []))
    }

    @Test func rejectsGarbage() {
        #expect(KeyCombo(string: "") == nil)
        #expect(KeyCombo(string: "⌘") == nil)
        #expect(KeyCombo(string: "ctrl+") == nil)
        #expect(KeyCombo(string: "hyper+a") == nil)
        #expect(KeyCombo(string: "ctrl+nosuchkey") == nil)
    }

    @Test func displayStringRoundTripsForAllKnownKeys() {
        let modifierSets: [ModifierSet] = [[], [.command], [.control, .option], [.control, .option, .shift, .command]]
        for code in UInt32(0)...UInt32(127) {
            guard KeyCode.name(for: code) != nil else { continue }
            for mods in modifierSets {
                let combo = KeyCombo.k(code, mods)
                #expect(KeyCombo(string: combo.displayString) == combo, "\(combo.displayString)")
            }
        }
    }

    @Test func carbonFlags() {
        #expect(ModifierSet.command.carbonFlags == 0x100)
        #expect(ModifierSet.shift.carbonFlags == 0x200)
        #expect(ModifierSet.option.carbonFlags == 0x800)
        #expect(ModifierSet.control.carbonFlags == 0x1000)
        let all: ModifierSet = [.command, .option, .control, .shift]
        #expect(ModifierSet(carbonFlags: all.carbonFlags) == all)
        #expect(ModifierSet(carbonFlags: 0x1000 | 0x20000) == .control)   // fn flag ignored
    }

    @Test func rawValuesMatchContract() {
        #expect(ModifierSet.command.rawValue == 1 << 0)
        #expect(ModifierSet.option.rawValue == 1 << 1)
        #expect(ModifierSet.control.rawValue == 1 << 2)
        #expect(ModifierSet.shift.rawValue == 1 << 3)
    }

    @Test func codableRoundTrip() throws {
        let combo = KeyCombo.k(49, [.control, .option, .command])
        let data = try JSONEncoder().encode(combo)
        #expect(try JSONDecoder().decode(KeyCombo.self, from: data) == combo)

        let bindings: [String: KeyCombo?] = ["a.b": combo, "c.d": nil]
        let decoded = try JSONDecoder().decode([String: KeyCombo?].self, from: JSONEncoder().encode(bindings))
        #expect(decoded == bindings)
        #expect(decoded.keys.contains("c.d"))
    }

    @Test func hotkeyIDLiteral() {
        let id: HotkeyID = "windows.leftHalf"
        #expect(id.rawValue == "windows.leftHalf")
        #expect(id == HotkeyID(rawValue: "windows.leftHalf"))
    }
}

/// Dvorak types "v" on the key a US keyboard calls ".", "c" on its "I" key and "q" on its "X" key.
@Suite struct KeyboardLayoutTests {
    private let dvorak = KeyboardLayout.Table(plain: [47: "v", 34: "c", 7: "q", 9: "k", 8: "j", 12: "'"])

    @Test func withoutALayoutTheUSKeyCodesAreUsed() {
        #expect(KeyboardLayout.keyCode(forShortcut: "v", fallback: KeyCode.v) == 9)
        #expect(KeyCode.name(for: 9) == "V")
        #expect(KeyCode.name(for: 47) == ".")
    }

    @Test @MainActor func syntheticShortcutsFollowTheLayout() {
        KeyboardLayout.$override.withValue(dvorak) {
            #expect(KeystrokePoster.keyCode(for: .paste) == 47)
            #expect(KeystrokePoster.keyCode(for: .copy) == 34)
            #expect(KeystrokePoster.keyCode(for: .lockScreen) == 7)
        }
        #expect(KeystrokePoster.keyCode(for: .paste) == 9)
    }

    @Test func hotkeyLabelsFollowTheLayout() {
        KeyboardLayout.$override.withValue(dvorak) {
            #expect(KeyCode.name(for: 47) == "V")
            #expect(KeyCode.name(for: 9) == "K")
            #expect(KeyCombo(keyCode: 47, modifiers: [.control, .option]).displayString == "⌃⌥V")
            // Keys that do not type a character keep their name.
            #expect(KeyCode.name(for: KeyCode.space) == "Space")
            // Keys the layout table does not list keep the US label.
            #expect(KeyCode.name(for: 0) == "A")
        }
    }

    @Test func aShortcutLetterThatTheLayoutLacksFallsBack() {
        let russian = KeyboardLayout.Table(plain: [8: "ф"])   // no Latin "v" anywhere
        KeyboardLayout.$override.withValue(russian) {
            #expect(KeyboardLayout.keyCode(forShortcut: "v", fallback: KeyCode.v) == 9)
        }
    }

    @Test func commandLayoutDecidesTheShortcutKey() {
        // "Dvorak - QWERTY ⌘": letters are Dvorak, but ⌘ shortcuts use the QWERTY positions.
        let table = KeyboardLayout.Table(plain: [47: "v", 9: "k"], command: [9: "v"])
        KeyboardLayout.$override.withValue(table) {
            #expect(KeyboardLayout.keyCode(forShortcut: "v", fallback: 99) == 9)
        }
    }
}
