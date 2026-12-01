import AppKit
import AvionicsCore
import SwiftUI

/// The command bar feature: apps, files, calculator, units, system actions and live queries.
/// `commandProviders` are registered by the shell; "Ask Claude" comes from `AvionicsClaude`.
@MainActor public final class LauncherFeature: FeatureModule {
    public static let id: FeatureID = .launcher
    static let toggleHotkey: HotkeyID = "launcher.toggle"

    private let context: AppContext
    private let appIndex: AppIndex
    private let store: LiveQueryStore
    private let windows: LiveQueryWindows
    private let providers: [any CommandProvider]

    public init(context: AppContext) {
        self.context = context
        let appIndex = AppIndex(fileSearch: context.fileSearch)
        let store = LiveQueryStore(log: context.log)
        let windows = LiveQueryWindows(fileSearch: context.fileSearch)
        let systemActions = SystemActions(permissions: context.permissions, confirm: context.confirm,
                                          keystrokes: context.keystrokes)
        self.appIndex = appIndex
        self.store = store
        self.windows = windows
        // Registration order breaks score ties: calculator and units first, then apps, and so on.
        self.providers = [
            CalculatorProvider(pasteboardGuard: context.pasteboardGuard),
            UnitsProvider(pasteboardGuard: context.pasteboardGuard),
            AppsProvider(index: appIndex),
            SystemProvider(actions: systemActions),
            LiveQueryProvider(store: store, fileSearch: context.fileSearch, windows: windows,
                              prompter: AlertNamePrompter(), pasteboardGuard: context.pasteboardGuard),
            FilesProvider(fileSearch: context.fileSearch, pasteboardGuard: context.pasteboardGuard),
        ]

        let commandBar = context.commandBar
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.toggleHotkey, title: "Show command bar", feature: .launcher,
                             defaultCombo: KeyCombo(keyCode: KeyCode.space,
                                                    modifiers: [.control, .option, .command])),
            handler: {
                if commandBar.isVisible { commandBar.hide() } else { commandBar.show(prefill: nil) }
            })
    }

    public func start() {
        store.load()
        appIndex.start()
    }

    public func stop() {
        appIndex.stop()
        windows.closeAll()
        if context.commandBar.isVisible { context.commandBar.hide() }
    }

    public var commandProviders: [any CommandProvider] { providers }

    public func makeSettingsView() -> AnyView? {
        AnyView(LauncherSettingsView(store: store, windows: windows))
    }

    public func menuItems() -> [NSMenuItem] { [] }
}
