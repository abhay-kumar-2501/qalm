import AppKit
import AvionicsAutomations
import AvionicsAutopilot
import AvionicsAutopilotTools
import AvionicsAutopilotUI
import AvionicsCapture
import AvionicsClaude
import AvionicsClipboard
import AvionicsControl
import AvionicsCore
import AvionicsIsland
import AvionicsLauncher
import AvionicsScale
import AvionicsSensors
import AvionicsTelemetry
import AvionicsTime
import AvionicsWindows
import UserNotifications

/// App shell: builds the context, migrates hotkey bindings, installs the sensor hub, constructs
/// the features, wires their command providers, starts the enabled ones, and owns the status
/// item, Settings, onboarding and a clean quit.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var context: AppContext?
    private var env: ShellEnvironment?
    private var features: [any FeatureModule] = []
    /// Running modules. Keyed by object, not `FeatureID`: the three Autopilot targets share one ID.
    private var running: Set<ObjectIdentifier> = []
    private var runningIDs: Set<FeatureID> {
        Set(features.filter { running.contains(ObjectIdentifier($0)) }.map { type(of: $0).id })
    }
    private var sensorHub: LiveSensorHub?
    private var sensorsToken: ObservationToken?
    private var inputSourceWatcher: InputSourceWatcher?
    private var statusItem: NSStatusItem?
    private var enablementTokens: [ObservationToken] = []
    private var hotkeyToken: ObservationToken?
    private var settingsController: SettingsController?
    private var onboardingController: OnboardingController?
    #if DEBUG
    private var diagnosticsController: DiagnosticsController?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settingsExisted = FileManager.default.fileExists(
            atPath: SettingsStore.defaultDirectory.appendingPathComponent("settings.json").path)
        let context = AppContext.live()
        self.context = context

        // v1 -> v2 bindings (spec 2.8), before any feature declares a hotkey.
        HotkeyMigration.migrateIfNeeded(
            settings: context.settings,
            isExistingInstall: settingsExisted || context.settings.get(.onboardingCompleted))

        // Sensors (spec 3.2): the live hub while `feature.sensors.enabled` is on, `NoSensors` otherwise.
        installSensors(enabled: context.settings.get(.featureEnabled(.sensors)))
        sensorsToken = context.settings.observe(.featureEnabled(.sensors)) { [weak self] enabled in
            self?.installSensors(enabled: enabled)
        }

        let featureTypes: [any FeatureModule.Type] = [
            LauncherFeature.self, ClaudeFeature.self, WindowsFeature.self, ClipboardFeature.self,
            SensorsFeature.self, IslandFeature.self, TelemetryFeature.self, ScaleFeature.self, CaptureFeature.self,
            ControlFeature.self, TimeFeature.self, AutopilotFeature.self, AutopilotToolsFeature.self,
            AutopilotUIFeature.self, AutomationsFeature.self,
        ]
        features = featureTypes.map { $0.init(context: context) }

        let env = ShellEnvironment(context: context, features: features)
        self.env = env
        let settings = SettingsController(env: env)
        let onboarding = OnboardingController(env: env)
        settingsController = settings
        onboardingController = onboarding
        env.showSettings = { settings.show(tab: $0) }
        env.showOnboarding = { onboarding.show(step: $0) }
        context.navigator = ShellNavigator(settings: settings, onboarding: onboarding)
        #if DEBUG
        diagnosticsController = DiagnosticsController(env: env) { [weak self] in self?.runningIDs ?? [] }
        #endif

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.setAccessibilityLabel("Avionics")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        for feature in features {
            let id = type(of: feature).id
            setFeature(feature, enabled: context.settings.get(.featureEnabled(id)))
            enablementTokens.append(context.settings.observe(.featureEnabled(id)) { [weak self, weak feature] enabled in
                guard let self, let feature else { return }
                self.setFeature(feature, enabled: enabled)
            })
        }

        if let center = env.center {
            let watcher = InputSourceWatcher(
                hotkeys: center, settings: context.settings, notices: context.notices,
                navigator: { [unowned context] in context.navigator },
                revalidate: { [weak center] in center?.revalidateAll() })
            watcher.start()
            inputSourceWatcher = watcher
        }

        updateStatusIcon()
        hotkeyToken = context.hotkeys.observeStates { [weak self] _, _ in self?.updateStatusIcon() }
        notifyOfConflictsOnce()

        if !context.settings.get(.onboardingCompleted) { onboarding.show(step: .welcome) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        enablementTokens.forEach { $0.cancel() }
        enablementTokens = []
        hotkeyToken?.cancel()
        hotkeyToken = nil
        inputSourceWatcher?.stop()
        sensorsToken?.cancel()
        sensorHub?.shutDown()
        settingsController?.close()
        #if DEBUG
        diagnosticsController?.close()
        #endif
        context?.commandBar.hide()
        for feature in features where running.contains(ObjectIdentifier(feature)) { feature.stop() }
        running.removeAll()
        env?.center?.releaseAll()
        (context?.settings as? SettingsStore)?.flush()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    // MARK: Features

    private func installSensors(enabled: Bool) {
        guard let context else { return }
        if enabled, sensorHub == nil {
            let hub = LiveSensorHub(power: context.power, settings: context.settings, log: context.log)
            sensorHub = hub
            context.sensors = hub
            context.force = hub.force
        } else if !enabled, let hub = sensorHub {
            hub.shutDown()
            sensorHub = nil
            context.sensors = NoSensors()
            context.force = NoTrackpadForce()
        }
    }

    private func setFeature(_ feature: any FeatureModule, enabled: Bool) {
        guard let context else { return }
        let id = ObjectIdentifier(feature)
        if enabled, !running.contains(id) {
            feature.commandProviders.forEach { context.commandBar.register($0) }
            feature.start()
            running.insert(id)
        } else if !enabled, running.contains(id) {
            feature.stop()
            feature.commandProviders.forEach { context.commandBar.unregister(providerID: $0.id) }
            running.remove(id)
        }
        updateStatusIcon()
    }

    // MARK: Status item

    private var conflictCount: Int { env?.center?.conflicts.count ?? 0 }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let conflicted = conflictCount > 0
        let name = conflicted ? "exclamationmark.triangle.fill" : "command.square"
        button.image = NSImage(systemSymbolName: name, accessibilityDescription: conflicted ? "Avionics, shortcut conflicts" : "Avionics")
        button.toolTip = conflicted ? "Avionics: \(conflictCount) shortcut conflict\(conflictCount == 1 ? "" : "s")" : "Avionics"
    }

    /// Rebuilt every time it opens, so feature items and warnings are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let context else { return }

        if runningIDs.contains(.launcher) {
            menu.addItem(item("Open Command Bar", #selector(openCommandBar)))
        }
        for feature in features where running.contains(ObjectIdentifier(feature)) {
            let items = feature.menuItems()
            if !items.isEmpty {
                if menu.items.count > 0 { menu.addItem(.separator()) }
                items.forEach { menu.addItem($0) }
            }
        }

        var warnings: [NSMenuItem] = []
        if context.permissions.status(.accessibility) != .granted {
            warnings.append(item("Accessibility permission needed…", #selector(openOnboarding)))
        }
        if conflictCount > 0 {
            let conflicts = item("Shortcut conflicts (\(conflictCount))…", #selector(openShortcuts))
            conflicts.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")
            warnings.append(conflicts)
        }
        if !warnings.isEmpty {
            if menu.items.count > 0 { menu.addItem(.separator()) }
            warnings.forEach { menu.addItem($0) }
        }

        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        #if DEBUG
        menu.addItem(item("Diagnostics", #selector(openDiagnostics)))
        #endif
        let quit = NSMenuItem(title: "Quit Avionics", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openCommandBar() { context?.commandBar.show(prefill: nil) }
    @objc private func openSettings() { settingsController?.show(tab: .general) }
    @objc private func openShortcuts() { settingsController?.show(tab: .shortcuts) }
    @objc private func openOnboarding() { onboardingController?.show(step: .accessibility) }
    #if DEBUG
    @objc private func openDiagnostics() { diagnosticsController?.show() }
    #endif

    // MARK: Conflict notification

    /// One notification per launch (spec 4.3). Skipped when not running as an app bundle.
    private func notifyOfConflictsOnce() {
        let count = conflictCount
        guard count > 0, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = "Avionics: shortcut conflict"
            content.body = "\(count) shortcut\(count == 1 ? " is" : "s are") switched off because something else on this Mac uses \(count == 1 ? "it" : "them"). Open Settings > Shortcuts from the menu bar."
            try? await center.add(UNNotificationRequest(identifier: "avionics.conflicts", content: content, trigger: nil))
        }
    }
}
