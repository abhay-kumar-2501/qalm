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

    @Test func keysWithoutACharacterAreWrittenAfterTheTitle() {
        let center = makeCenter()
        center.declare(HotkeyDescriptor(id: "windows.switcher", title: "Switcher", feature: .windows,
                                        defaultCombo: .k(KeyCode.tab, co))) {}
        let item = makeItem("Switch Windows", Counter())
        MenuShortcut.decorate(item, hotkey: "windows.switcher", registry: center)
        #expect(item.title.hasSuffix(KeyCombo.k(KeyCode.tab, co).displayString))
        #expect(item.keyEquivalent.isEmpty)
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
        #expect(item.subtitle == MenuShortcut.conflictNote)
        #expect(MenuShortcut.conflictNote == "Shortcut in use by another app — change in Settings")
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
        #expect(arranged.map(\.group) == [.open, .tools, .mac])
        #expect(arranged.map { $0.items.map(\.title) } == [["Command Bar", "Claude Chat"], ["Trackpad Scale"],
                                                          ["Telemetry Dashboard"]])
        #expect(StatusMenuGroup.allCases.map(\.title) == ["Open", "Tools", "Mac"])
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
        #expect(sheet.row("capture.colorPicker")?.howToOpen == "Command Bar → type 'colour'")
        #expect(sheet.row("other.thing")?.howToOpen == "Command Bar → type 'something new'")
        #expect(sheet.unbound.allSatisfy { $0.howToOpen.hasPrefix("Command Bar → type '") })
    }
}
