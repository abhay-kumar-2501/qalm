import AppKit
import Testing
@testable import QalmCore

@MainActor
@Suite struct MainMenuControllerTests {
    private final class Box { var calls: [String] = [] }

    private func make(help: Bool = true, active: Bool = true, box: Box = Box()) -> MainMenuController {
        MainMenuController(settings: { box.calls.append("settings") },
                           help: help ? { box.calls.append("help") } : nil,
                           isAppActive: { active },
                           terminate: { box.calls.append("quit") })
    }

    private func find(_ title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let hit = item.submenu.flatMap({ find(title, in: $0) }) { return hit }
        }
        return nil
    }

    private func allItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) }
    }

    private func check(_ title: String, _ sel: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let c = make()
        let item = find(title, in: c.buildMenu())
        #expect(item != nil, "\(title) missing", sourceLocation: sourceLocation)
        #expect(item?.action == sel, sourceLocation: sourceLocation)
        #expect(item?.keyEquivalent == key, sourceLocation: sourceLocation)
        if !key.isEmpty { #expect(item?.keyEquivalentModifierMask == mods, sourceLocation: sourceLocation) }
        #expect(item?.target == nil, "standard items use the responder chain", sourceLocation: sourceLocation)
    }

    @Test func topLevelMenus() {
        let c = make()
        #expect(c.buildMenu().items.map(\.submenu?.title) == ["qalm", "Edit", "Window", "Help"])
        #expect(make(help: false).buildMenu().items.map(\.submenu?.title) == ["qalm", "Edit", "Window"])
    }

    /// The menu bar is never drawn, so an item with no key equivalent cannot be reached.
    @Test func everyItemHasAKeyEquivalent() {
        for item in allItems(make().buildMenu()) where !item.isSeparatorItem && item.submenu == nil {
            #expect(!item.keyEquivalent.isEmpty, "\(item.title) is unreachable")
        }
        #expect(find("qalm Help", in: make().buildMenu()) == nil)
    }

    @Test func noHideOrFindItems() {
        let titles = allItems(make().buildMenu()).map(\.title)
        for banned in ["Hide qalm", "Hide Others", "Show All", "Find", "Find…", "Find Next", "Find Previous"] {
            #expect(!titles.contains(banned), "\(banned) must not be in the menu")
        }
    }

    @Test func editMenu() {
        check("Undo", Selector(("undo:")), "z")
        check("Redo", Selector(("redo:")), "z", [.command, .shift])
        check("Cut", #selector(NSText.cut(_:)), "x")
        check("Copy", #selector(NSText.copy(_:)), "c")
        check("Paste", #selector(NSText.paste(_:)), "v")
        check("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
        check("Select All", #selector(NSText.selectAll(_:)), "a")
    }

    @Test func windowMenuClosesWithPerformClose() {
        check("Close", #selector(NSWindow.performClose(_:)), "w")
        check("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
    }

    @Test func qalmItemsReachTheirActions() throws {
        let box = Box()
        let c = make(box: box)
        let menu = c.buildMenu()
        for (title, key, expected) in [("Settings…", ",", "settings"),
                                       ("Keyboard Shortcuts", "?", "help"), ("Quit qalm", "q", "quit")] {
            let item = try #require(find(title, in: menu))
            #expect(item.keyEquivalent == key)
            let target = try #require(item.target as? NSObject)
            #expect(target === c)
            target.perform(try #require(item.action), with: item)
            #expect(box.calls.last == expected)
        }
    }

    @Test func quitOnlyWorksWhenQalmIsActive() throws {
        let inactive = make(active: false)
        let quit = try #require(find("Quit qalm", in: inactive.buildMenu()))
        #expect(inactive.validateMenuItem(quit) == false)
        let active = make(active: true)
        let quit2 = try #require(find("Quit qalm", in: active.buildMenu()))
        #expect(active.validateMenuItem(quit2) == true)
        let settings = try #require(find("Settings…", in: inactive.buildMenu()))
        #expect(inactive.validateMenuItem(settings) == true)
    }

    /// Cmd-key combos the clipboard panel (ClipboardKeyMap) handles itself. Kept as a list because
    /// QalmClipboard is not importable here; update it if that map gains keys.
    private let clipboardCommandKeys: Set<String> = ["p", "k", "y", "e", "o", "r", "z", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
    /// Deliberate overlaps: Undo/Redo and Copy are standard; those panels route their own keys first.
    private let allowedOverlap: Set<String> = ["z", "c"]

    @Test func menuKeysDoNotCollideWithPanelKeys() {
        for item in allItems(make().buildMenu()) where !item.keyEquivalent.isEmpty {
            let key = item.keyEquivalent.lowercased()
            let mods = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
            guard mods.contains(.command), !allowedOverlap.contains(key) else { continue }
            if mods == .command {
                #expect(!clipboardCommandKeys.contains(key), "Cmd-\(key) (\(item.title)) collides with the clipboard panel")
            }
            // Command bar: uses the real map.
            let code = ["a": 0, "x": 7, "v": 9, "w": 13, "m": 46, "q": 12, ",": 43, "?": 44].compactMap { $0.key == key ? UInt16($0.value) : nil }.first
            if let code, mods == .command {
                let action = CommandBarKeyMap.action(keyCode: code, modifiers: .command, state: CommandBarKeyState())
                #expect(action == .passThrough, "Cmd-\(key) (\(item.title)) is claimed by the command bar")
            }
        }
    }
}
