import AppKit
import Foundation
import Testing
@testable import QalmCore

private let co: ModifierSet = [.control, .option]

@MainActor @Suite struct StatusMenuTests {
    let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    let registrar = FakeRegistrar()

    func makeCenter() -> HotkeyCenter {
        HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(),
                     registrar: registrar, observeWorkspace: false)
    }

    /// A menu item with a real target and action, like a feature builds.
    final class Counter: NSObject {
        var count = 0
        @objc func run() { count += 1 }
    }

    func makeItem(_ title: String, _ counter: Counter) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(Counter.run), keyEquivalent: "")
        item.target = counter
        return item
    }

    @Test func activeShortcutShowsNextToTheItem() {
        let center = makeCenter()
        center.declare(HotkeyDescriptor(id: "scale.toggle", title: "Trackpad scale", feature: .scale,
                                        defaultCombo: .k(KeyCode.s, co))) {}
        let item = makeItem("Trackpad Scale", Counter())
        MenuShortcut.decorate(item, hotkey: "scale.toggle", registry: center)
        #expect(item.keyEquivalent == "s")
        #expect(item.keyEquivalentModifierMask == co.eventFlags)
        #expect(item.subtitle == nil)
    }

    @Test func specialKeysAreRealKeyEquivalents() {
        let cases: [(UInt32, String)] = [
            (KeyCode.tab, "\t"), (KeyCode.space, " "), (KeyCode.returnKey, "\r"),
            (KeyCode.leftArrow, String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!)),
            (KeyCode.upArrow, String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)),
        ]
        for (code, expected) in cases {
            let item = makeItem("Item", Counter())
            MenuShortcut.decorate(item, state: .active(.k(code, co)))
            #expect(item.keyEquivalent == expected)
            #expect(item.title == "Item")
        }
    }

    /// The note names the real cause, not always "another app".
    @Test func noteFollowsTheConflictType() {
        let cases: [(HotkeyConflict, String)] = [
            (.registrationFailed(osStatus: -9878), "another app"),
            (.systemShortcutEnabled(name: "Select next source in Input menu"), "macOS setting"),
            (.reservedBySystem(name: "Spotlight"), "reserved by macOS"),
            (.duplicateInQalm("scale.toggle"), "another qalm feature"),
        ]
        for (conflict, words) in cases {
            let note = MenuShortcut.note(for: conflict)
            #expect(note.contains(words), "\(conflict)")
            #expect(note.hasSuffix("Settings › Shortcuts"))
        }
    }

    /// Claude has two keys: the note shows only when neither works.
    @Test func noteShowsOnlyWhenNoKeyWorks() {
        let center = makeCenter()
        registrar.refused[.k(KeyCode.a, co)] = -9878
        center.declare(HotkeyDescriptor(id: "claude.invoke", title: "Claude", feature: .claude,
                                        defaultCombo: .k(KeyCode.a, co))) {}
        center.declare(HotkeyDescriptor(id: "claude.chat", title: "Chat", feature: .claude,
                                        defaultCombo: .k(KeyCode.d, co))) {}
        let both = makeItem("Claude Chat", Counter())
        MenuShortcut.decorate(both, hotkeys: ["claude.chat", "claude.invoke"], registry: center)
        #expect(both.subtitle == nil && both.keyEquivalent == "d")
        center.rebind("claude.chat", to: nil)
        let none = makeItem("Claude Chat", Counter())
        MenuShortcut.decorate(none, hotkeys: ["claude.chat", "claude.invoke"], registry: center)
        #expect(none.subtitle != nil)
    }

    /// The bug: another app holds the key, qalm cannot register it, and the menu item must still
    /// work, with no shortcut shown and a plain note saying why.
    @Test func conflictedShortcutKeepsAWorkingItemWithANote() {
        let combo = KeyCombo.k(KeyCode.s, co)
        registrar.refused[combo] = -9878
        let center = makeCenter()
        center.declare(HotkeyDescriptor(id: "scale.toggle", title: "Trackpad scale", feature: .scale,
                                        defaultCombo: combo)) {}
        #expect(center.state(of: "scale.toggle").isConflict)
        let counter = Counter()
        let item = makeItem("Trackpad Scale", counter)
        MenuShortcut.decorate(item, hotkey: "scale.toggle", registry: center)
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.subtitle == "Shortcut in use by another app — change it in Settings › Shortcuts")
        #expect(item.isEnabled)
        _ = counter.perform(item.action!)
        #expect(counter.count == 1)
    }

    @Test func unboundAndDisabledLeaveTheItemAlone() {
        let item = makeItem("Plan & Time", Counter())
        MenuShortcut.decorate(item, state: .unbound)
        MenuShortcut.decorate(item, state: .featureDisabled(.k(KeyCode.s, co)))
        #expect(item.title == "Plan & Time" && item.keyEquivalent.isEmpty && item.subtitle == nil)
    }

    @Test func firstHotkeyWithAKeyIsShown() {
        let center = makeCenter()
        center.declare(HotkeyDescriptor(id: "claude.chat", title: "Claude chat", feature: .claude, defaultCombo: nil)) {}
        center.declare(HotkeyDescriptor(id: "claude.invoke", title: "Claude", feature: .claude,
                                        defaultCombo: .k(KeyCode.a, co))) {}
        let item = makeItem("Claude Chat", Counter())
        MenuShortcut.decorate(item, hotkeys: ["claude.chat", "claude.invoke"], registry: center)
        #expect(item.keyEquivalent == "a")
    }

    // MARK: Registry completeness

    /// Every feature is either in the menu or deliberately background-only, and has a group.
    @Test func everyFeatureHasAPlaceInTheMenu() {
        for feature in FeatureID.allCases {
            #expect(StatusMenuLayout.order.contains(feature), "\(feature) has no place in the menu order")
        }
        #expect(Set(StatusMenuLayout.order).count == StatusMenuLayout.order.count)
        #expect(StatusMenuLayout.backgroundOnly.isSubset(of: Set(FeatureID.allCases)))
    }

    @Test func itemsLandInTheirGroupsInOrder() {
        let a = NSMenuItem(title: "Telemetry Dashboard", action: nil, keyEquivalent: "")
        let b = NSMenuItem(title: "Command Bar", action: nil, keyEquivalent: "")
        let c = NSMenuItem(title: "Trackpad Scale", action: nil, keyEquivalent: "")
        let d = NSMenuItem(title: "Claude Chat", action: nil, keyEquivalent: "")
        let arranged = StatusMenuLayout.arrange([(.telemetry, [a]), (.scale, [c]), (.claude, [d]), (.launcher, [b]),
                                                 (.sensors, [])])
        #expect(arranged.map(\.group) == [.open, .tools, .system])
        #expect(arranged.map { $0.items.map(\.title) } == [["Command Bar", "Claude Chat"], ["Trackpad Scale"],
                                                          ["Telemetry Dashboard"]])
        #expect(StatusMenuGroup.allCases.map(\.title) == ["Open", "Tools", "System"])
    }

    /// Items that open a panel have no "…" (it means more input follows). The shell finds
    /// these by title, so a stray ellipsis would also lose the shortcut next to the item.
    @Test func panelOpenersHaveNoEllipsis() {
        for title in StatusMenuLayout.hotkeyByTitle.keys {
            #expect(!title.contains("…"), "\(title)")
        }
        #expect(StatusMenuLayout.hotkeyByTitle["Clipboard History"] == "clipboard.history")
        #expect(StatusMenuLayout.hotkeyByTitle["Spec Card"] == "telemetry.specCard")
    }

    // MARK: Cheat sheet

    @Test func unboundFeaturesSayHowToOpenThem() {
        let center = makeCenter()
        let list: [(HotkeyID, String, FeatureID)] = [
            ("time.panel", "Plan & time", .time), ("capture.ocr", "Text from screen", .capture),
            ("capture.colorPicker", "Colour picker", .capture), ("capture.snippets", "Snippets", .capture),
            ("claude.chat", "Claude chat", .claude), ("windows.picker", "Arrange Window", .windows),
            ("control.panel", "Control panel", .control), ("shell.cheatSheet", "Shortcut cheat sheet", .launcher),
            ("telemetry.specCard", "Spec card", .telemetry), ("other.thing", "Something New", .scale),
        ]
        for (id, title, feature) in list {
            center.declare(HotkeyDescriptor(id: id, title: title, feature: feature, defaultCombo: nil)) {}
        }
        let sheet = CheatSheet.make(center.all)
        #expect(sheet.unbound.count == list.count)
        #expect(sheet.row("capture.colorPicker")?.howToOpen == "Command Bar → type 'color'")
        #expect(sheet.row("other.thing")?.howToOpen == "Open from the menu bar")
        // A hotkey with no listed word never claims a word that finds nothing.
        #expect(CheatSheet.howToOpen(id: "other.thing") == "Open from the menu bar")
        #expect(CheatSheet.howToOpen(id: "claude.selection").hasPrefix("Select text"))
    }

    @Test func withTheLauncherOffTheSheetDoesNotPointAtTheCommandBar() {
        let center = makeCenter()
        center.declare(HotkeyDescriptor(id: "launcher.toggle", title: "Command bar", feature: .launcher,
                                        defaultCombo: .k(KeyCode.space, co))) {}
        center.declare(HotkeyDescriptor(id: "capture.ocr", title: "Text from screen", feature: .capture,
                                        defaultCombo: nil)) {}
        #expect(CheatSheet.make(center.all).row("capture.ocr")?.howToOpen == "Command Bar → type 'ocr'")
        settings.set(.featureEnabled(.launcher), false)
        let off = CheatSheet.make(center.all)
        #expect(off.row("capture.ocr")?.howToOpen == "Open from the menu bar")
    }

    @Test func theCheatSheetItselfAnswersToKeys() {
        let word = CheatSheet.commandBarWord(for: CheatSheet.hotkeyID)
        #expect(word == "keys")
        #expect(CheatSheet.score(query: word ?? "") != nil)
    }
}
