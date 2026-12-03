import AppKit
import QalmCore

/// Installs the standard main menu so Cmd-W, Cmd-C, Cmd-V, Cmd-Z and friends work in every qalm
/// window. The menu bar never shows it (accessory app); AppKit only consults it for key
/// equivalents while one of qalm's windows is key. No global shortcut is registered.
@MainActor
enum MainMenu {
    /// Menu items hold their target weakly, so keep it here.
    private static var controller: MainMenuController?

    static func install(on app: NSApplication, delegate: AppDelegate) {
        let controller = MainMenuController(
            about: {
                app.activate()
                app.orderFrontStandardAboutPanel(nil)
            },
            settings: { delegate.openSettings() },
            help: { delegate.openCheatSheet() })
        self.controller = controller
        app.mainMenu = controller.buildMenu()
    }
}
