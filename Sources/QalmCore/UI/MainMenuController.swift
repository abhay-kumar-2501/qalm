import AppKit

/// Owns the standard main menu (App, Edit, Window, Help) and the targets of its qalm-specific
/// items. qalm is an accessory app, so the menu is never drawn; AppKit consults it only for key
/// equivalents while one of qalm's windows is key. Nothing here registers a global shortcut.
/// Edit and Window items have a nil target so the responder chain handles them. `NSMenuItem.target`
/// is weak, so whoever installs the menu must keep this controller alive.
@MainActor
public final class MainMenuController: NSObject, NSMenuItemValidation {
    private let appName: String
    private let showAbout: () -> Void
    private let showSettings: () -> Void
    private let showHelp: (() -> Void)?
    /// Seams for tests.
    private let isAppActive: () -> Bool
    private let terminate: () -> Void

    public init(appName: String = "qalm",
                about: @escaping () -> Void,
                settings: @escaping () -> Void,
                help: (() -> Void)?,
                isAppActive: @escaping () -> Bool = { NSApp.isActive },
                terminate: @escaping () -> Void = { NSApp.terminate(nil) }) {
        self.appName = appName
        self.showAbout = about
        self.showSettings = settings
        self.showHelp = help
        self.isAppActive = isAppActive
        self.terminate = terminate
        super.init()
    }

    @objc func about(_ sender: Any?) { showAbout() }
    @objc func settings(_ sender: Any?) { showSettings() }
    @objc func help(_ sender: Any?) { showHelp?() }
    @objc func quit(_ sender: Any?) { terminate() }

    /// Non-activating panels can be key while another app is frontmost, so Cmd-Q must only work
    /// when qalm itself is the active app (Settings, onboarding), never as a stray quit.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(quit(_:)) { return isAppActive() }
        return true
    }

    public func buildMenu() -> NSMenu {
        let main = NSMenu(title: "")
        main.addItem(submenuItem(appMenu()))
        main.addItem(submenuItem(editMenu()))
        main.addItem(submenuItem(windowMenu()))
        if showHelp != nil { main.addItem(submenuItem(helpMenu())) }
        return main
    }

    private func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func item(_ title: String, _ action: Selector?, _ key: String = "",
                      _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = mods }
        item.target = target
        return item
    }

    // No Hide / Hide Others / Show All: an accessory app has no Dock icon to bring its panels back.
    // No Find submenu: qalm has no find bar, and it would claim Cmd-F/G/E.
    private func appMenu() -> NSMenu {
        let menu = NSMenu(title: appName)
        menu.addItem(item("About \(appName)", #selector(about(_:)), target: self))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(settings(_:)), ",", target: self))
        menu.addItem(.separator())
        menu.addItem(item("Quit \(appName)", #selector(quit(_:)), "q", target: self))
        return menu
    }

    private func editMenu() -> NSMenu {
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
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    private func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(item("\(appName) Help", #selector(help(_:)), "?", target: self))
        return menu
    }
}
