import AppKit
import QalmCore

/// The standard main menu, so ⌘W, ⌘C, ⌘V and friends work in the Settings window. Never drawn
/// (accessory app); AppKit consults it only for key equivalents while a qalm window is key.
@MainActor
enum MainMenu {
    /// Menu items hold their target weakly, so keep it here.
    private static var controller: MainMenuController?

    static func install(on app: NSApplication, delegate: IslandAppDelegate) {
        let controller = MainMenuController(settings: { delegate.openSettings() }, help: nil)
        self.controller = controller
        app.mainMenu = controller.buildMenu()
    }
}
