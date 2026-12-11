import AppKit
import QalmCore
import QalmIsland
import QalmSensors
import QalmTime

/// The Island-only app's composition root: the Island (`.islandOnly`) over an island-profile
/// sensor hub, QalmTime for the calendar activity, Core's notices, and the same launch migrations
/// as the full app. No hotkeys, command bar, onboarding, readout or other features. It shares the
/// bundle id and `settings.json` with the full app and leaves every key it does not use untouched.
@MainActor final class IslandAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var context: AppContext?
    private var runner: FeatureRunner?
    private var island: IslandFeature?
    private var sensorHub: LiveSensorHub?
    private var statusItem: NSStatusItem?
    private var settingsWindow: IslandSettingsWindowController?

    /// Keeps the Island's calendar kind on while Events is on (Events is the only calendar switch here).
    private var calendarLink: ObservationToken?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The real folder only for dev.qalm.qalm; a review build or a bare executable gets its own.
        let directory = SettingsLocation.directory(bundleID: Bundle.main.bundleIdentifier,
                                                   environment: ProcessInfo.processInfo.environment)
        let context = Self.makeContext(settingsDirectory: directory)
        self.context = context
        let settingsExisted = (context.settings as? SettingsStore)?.fileExistedAtLaunch
            ?? FileManager.default.fileExists(atPath: directory.appendingPathComponent("settings.json").path)
        // The same first-launch markers as the full app, whichever of the two opens first.
        LaunchMigrations.run(on: context.settings, settingsExisted: settingsExisted)

        // The Island cannot work without its sensors: the hub runs whatever `feature.sensors.enabled` says.
        let hub = LiveSensorHub(power: context.power, settings: context.settings, log: context.log,
                                directory: context.settingsDirectory, profile: .island)
        sensorHub = hub
        context.sensors = hub
        context.force = NoTrackpadForce()
        context.navigator = IslandOnlyNavigator { [weak self] in self?.openSettings() }

        // Events (Time's calendar switch) is the one calendar control: on also shows it on the Island.
        calendarLink = IslandFeature.follow(TimeFeature.calendarActivityKey, enabling: .calendar, in: context.settings)

        // Both always run, whatever `feature.<id>.enabled` says; `island.visible` is the user's on/off.
        let island = IslandFeature(context: context, configuration: .islandOnly)
        self.island = island
        let time = TimeFeature(context: context)
        let runner = FeatureRunner(modules: [island, time], commandBar: context.commandBar)
        self.runner = runner
        runner.setEnabled(island, true)
        runner.setEnabled(time, true)
        settingsWindow = IslandSettingsWindowController(context: context, island: island)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.statusItemImage()
        item.button?.setAccessibilityLabel("qalm")
        item.button?.toolTip = "qalm"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        showSettingsFileNotices(context)
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsWindow?.close()
        calendarLink?.cancel()
        runner?.stopAll()
        sensorHub?.shutDown()
        (context?.settings as? SettingsStore)?.flush()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    @objc func openSettings() { settingsWindow?.show() }

    // MARK: Context

    /// The live context, except that hotkeys are never registered: no feature here has a default
    /// shortcut, and one bound in the full app (Plan & time) must not open the Time panel here.
    private static func makeContext(settingsDirectory: URL) -> AppContext {
        let log = Log()
        let settings = SettingsStore(directory: settingsDirectory, log: log)
        return AppContext(
            hotkeys: NoHotkeys(),
            settings: settings,
            secrets: KeychainStore(),
            permissions: PermissionCenter(),
            commandBar: CommandBarController(),
            confirm: ConfirmationPresenter(),
            keystrokes: KeystrokePoster(),
            pasteboardGuard: PasteboardGuard(),
            fileSearch: FileSearch(),
            power: PowerState(),
            log: log,
            hud: HUDEnvironment(settings: settings),
            settingsDirectory: settingsDirectory)
    }

    /// A damaged or unreadable settings file, said once, as in the full app.
    private func showSettingsFileNotices(_ context: AppContext) {
        guard let store = context.settings as? SettingsStore else { return }
        let notices = context.notices
        if store.writesBlocked {
            notices.show(SettingsFileNotice.blocked(file: store.fileURL) { url in
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
        } else if store.damagedBackup != nil {
            notices.show(SettingsDamageNotice.make(backup: store.damagedBackup, recovered: store.recoveredKeyCount) { url in
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
        }
        store.onSaveFailure = { [weak notices] in notices?.show(SettingsFileNotice.saveFailed()) }
    }

    // MARK: Status item

    /// The same glyph as the full app: the SF Symbol closest to the ripple mark, a template image.
    static func statusItemImage() -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(systemSymbolName: "smallcircle.filled.circle", accessibilityDescription: "qalm")?
            .withSymbolConfiguration(config) ?? NSImage(size: NSSize(width: 18, height: 18))
        image.isTemplate = true
        return image
    }

    /// Rebuilt each time it opens, so the Show/Hide title is current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let context else { return }
        let visible = context.settings.get(IslandFeature.visibilityKey)
        menu.addItem(item(visible ? "Hide the Island" : "Show the Island", #selector(toggleIsland)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(NSMenuItem(title: "Quit qalm", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func toggleIsland() {
        guard let settings = context?.settings else { return }
        settings.set(IslandFeature.visibilityKey, !settings.get(IslandFeature.visibilityKey))
    }
}

/// Every "open Settings" request (the Island's own, Time's) opens the one Settings window.
/// There is no onboarding here.
@MainActor final class IslandOnlyNavigator: AppNavigating {
    private let open: @MainActor () -> Void
    init(open: @escaping @MainActor () -> Void) { self.open = open }
    func openSettings(_ pane: SettingsPane) { open() }
    func openOnboarding(at step: OnboardingStep) {}
    func openTelemetryDashboard() { open() }
}

/// Declares nothing to the system: the Island-only app has no global shortcuts.
@MainActor final class NoHotkeys: HotkeyRegistering {
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {}
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { [] }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    @discardableResult func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}
