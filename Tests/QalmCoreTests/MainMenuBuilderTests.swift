import AppKit
import Testing
@testable import QalmCore

@MainActor
@Suite struct MainMenuBuilderTests {
    private final class Target: NSObject { @objc func a() {} @objc func b() {} @objc func c() {} }

    private func menu(help: Bool = true) -> NSMenu {
        let t = Target()
        return MainMenuBuilder.build(actions: .init(target: t, about: #selector(Target.a),
                                                    settings: #selector(Target.b), help: help ? #selector(Target.c) : nil))
    }

    private func find(_ title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let sub = item.submenu, let hit = find(title, in: sub) { return hit }
        }
        return nil
    }

    private func check(_ title: String, _ sel: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let item = find(title, in: menu())
        #expect(item != nil, "\(title) missing", sourceLocation: sourceLocation)
        #expect(item?.action == sel, sourceLocation: sourceLocation)
        #expect(item?.keyEquivalent == key, sourceLocation: sourceLocation)
        if !key.isEmpty { #expect(item?.keyEquivalentModifierMask == mods, sourceLocation: sourceLocation) }
        #expect(item?.target == nil || title.hasPrefix("About") || title.hasPrefix("Settings") || title.hasSuffix("Help"),
                "standard items must use the responder chain", sourceLocation: sourceLocation)
    }

    @Test func topLevelMenus() {
        #expect(menu().items.map(\.submenu?.title) == ["qalm", "Edit", "Window", "Help"])
        #expect(menu(help: false).items.map(\.submenu?.title) == ["qalm", "Edit", "Window"])
    }

    @Test func appMenu() {
        check("Settings…", Selector(("b")), ",")
        check("Hide qalm", #selector(NSApplication.hide(_:)), "h")
        check("Quit qalm", #selector(NSApplication.terminate(_:)), "q")
        #expect(find("About qalm", in: menu())?.action == #selector(Target.a))
    }

    @Test func editMenu() {
        check("Undo", Selector(("undo:")), "z")
        check("Redo", Selector(("redo:")), "z", [.command, .shift])
        check("Cut", #selector(NSText.cut(_:)), "x")
        check("Copy", #selector(NSText.copy(_:)), "c")
        check("Paste", #selector(NSText.paste(_:)), "v")
        check("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
        check("Delete", #selector(NSText.delete(_:)), "")
        check("Select All", #selector(NSText.selectAll(_:)), "a")
        #expect(find("Find", in: menu())?.submenu?.items.count == 4)
    }

    @Test func windowMenuClosesWithPerformClose() {
        check("Close", #selector(NSWindow.performClose(_:)), "w")
        check("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        check("Zoom", #selector(NSWindow.performZoom(_:)), "")
        check("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), "")
    }

    @Test func helpItemUsesGivenAction() {
        #expect(find("qalm Help", in: menu())?.action == #selector(Target.c))
    }
}
