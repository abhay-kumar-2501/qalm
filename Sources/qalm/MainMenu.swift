import AppKit
import QalmCore

/// Installs the standard main menu so Cmd-W, Cmd-Q, Cmd-C, Cmd-V, Cmd-Z and friends work in every
/// qalm window. The app is an accessory app, so the menu bar never shows it; AppKit only consults
/// it for key equivalents while one of qalm's windows is key. No global shortcut is registered.
@MainActor
enum MainMenu {
    static func install(on app: NSApplication, delegate: AppDelegate) {
        // The delegate's private @objc handlers are reached by selector, so AppDelegate needs no change.
        app.mainMenu = MainMenuBuilder.build(actions: .init(
            target: delegate,
            about: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            settings: NSSelectorFromString("openSettings"),
            help: NSSelectorFromString("openCheatSheet")))
        // About is an NSApplication action, not a delegate one.
        app.mainMenu?.items.first?.submenu?.items.first?.target = app
    }
}
