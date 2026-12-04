import AppKit
import QalmCore
import SwiftUI

/// The command bar feature: calculator (with history), units, time zones, date maths, currency
/// (opt-in), quicklinks, script commands, emoji and symbols, apps, live queries and files. `commandProviders` are registered by the shell;
/// "Ask Claude" comes from `QalmClaude`. System commands live in `QalmControl`.
@MainActor public final class LauncherFeature: FeatureModule {
    public static let id: FeatureID = .launcher
    static let toggleHotkey: HotkeyID = "launcher.toggle"
    /// ⌃⌥Space (v2 2.1).
    static let toggleDefault = KeyCombo(keyCode: KeyCode.space, modifiers: [.control, .option])

    private let context: AppContext
    private let appIndex: AppIndex
    private let store: LiveQueryStore
    private let windows: LiveQueryWindows
    private let workspace: any WorkspaceOpening
    let scripts: ScriptsController
    let quicklinks: QuicklinksProvider
    let emoji: EmojiProvider
    let calcHistory: CalcHistoryStore
    private let timeZones: TimeZonesProvider
    private let currencyRates: CurrencyRateStore
    private let providers: [any CommandProvider]

    public convenience init(context: AppContext) {
        self.init(context: context, workspace: SystemWorkspace(), scriptRunner: ProcessScriptRunner(),
                  outputPresenter: ScriptOutputPanels(hud: context.hud), appScopes: AppIndex.scopes())
    }

    init(context: AppContext, workspace: any WorkspaceOpening, scriptRunner: any ScriptProcessRunning,
         outputPresenter: any ScriptOutputPresenting, appScopes: [URL],
         emojiStore: EmojiIndexStore = EmojiIndexStore(),
         scriptFolders: (@MainActor () -> [URL])? = nil) {
        self.context = context
        self.workspace = workspace
        let appIndex = AppIndex(fileSearch: context.fileSearch, scopes: appScopes)
        let directory = context.settingsDirectory
        let store = LiveQueryStore(fileURL: directory.appendingPathComponent("live-queries.json"), log: context.log)
        let windows = LiveQueryWindows(fileSearch: context.fileSearch)
        let settings = context.settings
        let history = CalcHistoryStore(settings: settings)
        let catalog = ScriptCatalog(folders: scriptFolders ?? { ScriptCatalog.folders(settings: settings, settingsDirectory: directory) })
        let scripts = ScriptsController(catalog: catalog, runner: scriptRunner, settings: settings,
                                        confirm: context.confirm, activities: context.activities,
                                        presenter: outputPresenter, pasteboardGuard: context.pasteboardGuard)
        let quicklinks = QuicklinksProvider(settings: settings, workspace: workspace)
        let emoji = EmojiProvider(store: emojiStore, settings: settings, keystrokes: context.keystrokes,
                                  pasteboardGuard: context.pasteboardGuard, log: context.log)
        self.appIndex = appIndex
        self.store = store
        self.windows = windows
        self.scripts = scripts
        self.quicklinks = quicklinks
        self.emoji = emoji
        self.calcHistory = history
        let guardian = context.pasteboardGuard
        let paster = ResultPaster(keystrokes: context.keystrokes, pasteboardGuard: guardian,
                                  activities: context.activities, log: context.log)
        let timeZones = TimeZonesProvider(pasteboardGuard: guardian, paster: paster)
        let currencyRates = CurrencyRateStore(fileURL: directory.appendingPathComponent("currency-rates.json"),
                                              fetcher: ECBRateFetcher())
        self.timeZones = timeZones
        self.currencyRates = currencyRates
        // Registration order breaks score ties.
        self.providers = [
            CalculatorProvider(pasteboardGuard: guardian, history: history, paster: paster),
            UnitsProvider(pasteboardGuard: guardian, history: history, paster: paster),
            timeZones,
            DateMathProvider(pasteboardGuard: guardian, paster: paster),
            CurrencyProvider(settings: settings, store: currencyRates, pasteboardGuard: guardian, paster: paster),
            quicklinks,
            ScriptsProvider(controller: scripts),
            emoji,
            AppsProvider(index: appIndex),
            LiveQueryProvider(store: store, fileSearch: context.fileSearch, windows: windows, pasteboardGuard: guardian),
            FilesProvider(fileSearch: context.fileSearch, pasteboardGuard: guardian),
        ]

        let commandBar = context.commandBar
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.toggleHotkey, title: "Show command bar", feature: .launcher,
                             defaultCombo: Self.toggleDefault),
            handler: {
                if commandBar.isVisible { commandBar.hide() } else { commandBar.show(prefill: nil) }
            })
    }

    public func start() {
        store.load()
        appIndex.start()
        for verb in LauncherVerbs.all(scripts: scripts, quicklinks: quicklinks, apps: appIndex, workspace: workspace) {
            context.verbs.register(verb)
        }
        context.scriptResolver = scripts.catalog
    }

    public func stop() {
        context.verbs.unregisterAll(for: Self.id)
        if context.scriptResolver === scripts.catalog { context.scriptResolver = nil }
        appIndex.stop()
        windows.closeAll()
        scripts.stopAll()
        emoji.stop()
        timeZones.drop()
        currencyRates.drop()
        if context.commandBar.isVisible { context.commandBar.hide() }
    }

    public var commandProviders: [any CommandProvider] { providers }

    public func makeSettingsView() -> AnyView? {
        AnyView(LauncherSettingsView(store: store, windows: windows, settings: context.settings,
                                     catalog: scripts.catalog,
                                     scriptsFolder: ScriptCatalog.defaultFolder(in: context.settingsDirectory),
                                     history: calcHistory))
    }

    public func menuItems() -> [NSMenuItem] {
        let bar = context.commandBar
        let action = LauncherMenuAction { bar.show(prefill: nil) }
        menuTargets = [action]
        let item = NSMenuItem(title: "Command Bar", action: #selector(LauncherMenuAction.run), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        MenuShortcut.decorate(item, hotkey: Self.toggleHotkey, registry: context.hotkeys)
        return [item]
    }
    private var menuTargets: [LauncherMenuAction] = []
}

/// Target object for the status-menu item (NSMenuItem holds its target weakly).
@MainActor final class LauncherMenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}
