import AppKit

/// Builds the standard main menu (App, Edit, Window, Help). qalm is an accessory app, so this menu
/// is never drawn; it exists because AppKit resolves the standard key equivalents (Cmd-W, Cmd-Q,
/// Cmd-C, Cmd-V, Cmd-Z ...) through it, and only while one of qalm's windows is key. Nothing here
/// registers a global shortcut. Every editing and window item uses a nil target, so the responder
/// chain delivers it to whatever is focused.
@MainActor
public enum MainMenuBuilder {
    /// Where the three qalm-specific items go. `target` receives the selectors below.
    public struct Actions {
        public var target: AnyObject?
        public var about: Selector
        public var settings: Selector
        /// nil leaves the Help item out.
        public var help: Selector?
        public init(target: AnyObject?, about: Selector, settings: Selector, help: Selector?) {
            self.target = target; self.about = about; self.settings = settings; self.help = help
        }
    }

    public static func build(appName: String = "qalm", actions: Actions) -> NSMenu {
        let main = NSMenu(title: "")
        main.addItem(submenuItem(appMenu(appName, actions)))
        main.addItem(submenuItem(editMenu()))
        main.addItem(submenuItem(windowMenu()))
        if let help = actions.help {
            main.addItem(submenuItem(helpMenu(appName, help, actions.target)))
        }
        return main
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = mods }
        item.target = target
        return item
    }

    private static func appMenu(_ name: String, _ a: Actions) -> NSMenu {
        let menu = NSMenu(title: name)
        menu.addItem(item("About \(name)", a.about, target: a.target))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", a.settings, ",", target: a.target))
        menu.addItem(.separator())
        menu.addItem(item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(item("Undo", Selector(("undo:")), "z"))
        menu.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]))
        menu.addItem(item("Delete", #selector(NSText.delete(_:))))
        menu.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())

        let find = NSMenu(title: "Find")
        for (title, key, mods, tag) in [
            ("Find…", "f", NSEvent.ModifierFlags.command, NSTextFinder.Action.showFindInterface),
            ("Find Next", "g", .command, .nextMatch),
            ("Find Previous", "g", [.command, .shift], .previousMatch),
            ("Use Selection for Find", "e", .command, .setSearchString),
        ] {
            let entry = item(title, #selector(NSResponder.performTextFinderAction(_:)), key, mods)
            entry.tag = tag.rawValue
            find.addItem(entry)
        }
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = find
        menu.addItem(findItem)
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    private static func helpMenu(_ name: String, _ help: Selector, _ target: AnyObject?) -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(item("\(name) Help", help, "?", target: target))
        return menu
    }
}
