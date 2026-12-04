import AppKit
import QalmAutomations
import QalmAutopilot
import QalmAutopilotTools
import QalmAutopilotUI
import QalmCapture
import QalmClaude
import QalmClipboard
import QalmControl
import QalmCore
import QalmIsland
import QalmLauncher
import QalmScale
import QalmSensors
import QalmTelemetry
import QalmTime
import QalmWindows
import UserNotifications

/// App shell: builds the context, migrates hotkey bindings, installs the sensor hub, constructs
/// the features, wires their command providers, starts the enabled ones, and owns the status
/// item, Settings, onboarding, the cheat sheet, the v2 notice and a clean quit.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var context: AppContext?
    private var env: ShellEnvironment?
    /// Starts and stops the feature modules; nil until they are built.
    private var runner: FeatureRunner?
    private var runningIDs: Set<FeatureID> { runner?.runningIDs ?? [] }
    private var sensorHub: LiveSensorHub?
    private var sensorsToken: ObservationToken?
    private var hapticsToken: ObservationToken?
    private var instrumentTokens: [ObservationToken] = []
    private var inputSourceWatcher: InputSourceWatcher?
    private var statusItem: NSStatusItem?
    private var statusBadge: StatusBadgeView?
    private var enablementTokens: [ObservationToken] = []
    private var hotkeyToken: ObservationToken?
    private var settingsController: SettingsController?
    private var onboardingController: OnboardingController?
    private var cheatSheetController: CheatSheetController?
    private var v2NoticeController: V2NoticeController?
    /// The v2 notice is due but waits for the user's first use of the menu bar menu: qalm never
    /// takes focus at launch.
    private var v2NoticePending = false
    #if DEBUG
    private var diagnosticsController: DiagnosticsController?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        KeyboardLayout.refresh()   // read the keyboard layout once; input source changes refresh it
        let context = AppContext.live()
        self.context = context
        // Saves are debounced, so nothing has written settings.json yet: this still tells a first launch.
        let settingsExisted = FileManager.default.fileExists(
            atPath: context.settingsDirectory.appendingPathComponent("settings.json").path)

        // Autopilot settings stored under their earlier names or shapes.
        if let store = context.settings as? SettingsStore {
            AutopilotSettingsMigration.run(on: store)
            FeatureDefaultsMigration.run(on: store, settingsExisted: settingsExisted)   // Background tasks and Automations: keep what an existing user had
            AppearanceSettingsMigration.run(on: store)   // the qalm/System style and motion switches are gone
        }

        // v1 -> v2 bindings (spec 2.8), before any feature declares a hotkey.
        let migration = HotkeyMigration.migrateIfNeeded(
            settings: context.settings,
            isExistingInstall: settingsExisted || context.settings.get(.onboardingCompleted))

        // Sensors (spec 3.2): the live hub while `feature.sensors.enabled` is on, `NoSensors` otherwise.
        installSensors(enabled: context.settings.get(.featureEnabled(.sensors)))
        sensorsToken = context.settings.observe(.featureEnabled(.sensors)) { [weak self] enabled in
            self?.installSensors(enabled: enabled)
        }

        // The cheat sheet (spec 2.7): its hotkey has no default binding. It belongs to the command
        // bar's feature, whose switch also removes the sheet's command-bar row.
        let cheatSheet = CheatSheetController(context: context)
        cheatSheetController = cheatSheet
        context.hotkeys.declare(
            HotkeyDescriptor(id: CheatSheet.hotkeyID, title: "Shortcut cheat sheet", feature: .launcher, defaultCombo: nil),
            handler: { [weak cheatSheet] in cheatSheet?.toggle() })
        let cheatSheetRow = CheatSheetCommandProvider(open: { [weak cheatSheet] in cheatSheet?.show() })
        cheatSheetRow.shortcut = { [unowned context] in context.hotkeys.state(of: CheatSheet.hotkeyID).combo.map { [$0.displayString] } }
        context.commandBar.register(cheatSheetRow)
        context.commandBar.register(InstrumentsCommandProvider(settings: context.settings))
        if let bar = context.commandBar as? CommandBarController {
            bar.emptyQueryKeys = { [unowned context] in CheatSheet.prefixKeys(context.hotkeys.all) }
            bar.settings = context.settings
            bar.usage = SettingsCommandUsageStore(settings: context.settings)
            bar.pasteboardGuard = context.pasteboardGuard
            // ⇧↩ on an answer (spec 3.6): same path as emoji paste.
            let pasteBack = context.pasteBack
            bar.pasteText = { [weak bar] text in
                let target = bar?.targetApplication?.processIdentifier
                bar?.hide()
                await pasteBack.paste(.text(text), into: target, what: "The answer")
            }
        }
        instrumentTokens = Instruments.watch(context.settings)
        // Trackpad feedback follows `appearance.haptics`.
        Haptics.isEnabled = context.settings.get(.appearanceHaptics)
        hapticsToken = context.settings.observe(.appearanceHaptics) { Haptics.isEnabled = $0 }

        AutopilotUIFeature.idleSeconds = {
            guard let any = CGEventType(rawValue: ~0) else { return nil }
            return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
        }
        let featureTypes: [any FeatureModule.Type] = [
            LauncherFeature.self, ClaudeFeature.self, WindowsFeature.self, ClipboardFeature.self,
            SensorsFeature.self, IslandFeature.self, TelemetryFeature.self, ScaleFeature.self, CaptureFeature.self,
            ControlFeature.self, TimeFeature.self, AutopilotFeature.self, AutopilotToolsFeature.self,
            AutopilotUIFeature.self, AutomationsFeature.self,
        ]
        let features = featureTypes.map { $0.init(context: context) }

        let env = ShellEnvironment(context: context, features: features)
        self.env = env
        let settings = SettingsController(env: env)
        let onboarding = OnboardingController(env: env)
        settingsController = settings
        onboardingController = onboarding
        v2NoticeController = V2NoticeController(env: env)
        env.showSettings = { settings.show(tab: $0) }
        env.showOnboarding = { onboarding.show(step: $0) }
        env.showCheatSheet = { [weak cheatSheet] in cheatSheet?.show() }
        context.navigator = ShellNavigator(settings: settings, onboarding: onboarding,
                                           telemetry: features.lazy.compactMap { $0 as? TelemetryFeature }.first)
        #if DEBUG
        diagnosticsController = DiagnosticsController(env: env) { [weak self] in self?.runningIDs ?? [] }
        #endif

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.setAccessibilityLabel("qalm")
        if let button = item.button {
            let badge = StatusBadgeView()
            button.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.widthAnchor.constraint(equalToConstant: StatusBadgeView.diameter),
                badge.heightAnchor.constraint(equalToConstant: StatusBadgeView.diameter),
                badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -StatusBadgeView.inset),
                badge.topAnchor.constraint(equalTo: button.topAnchor, constant: StatusBadgeView.inset),
            ])
            statusBadge = badge
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        let runner = FeatureRunner(modules: features, commandBar: context.commandBar)
        self.runner = runner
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
                revalidate: { [weak center] in
                    KeyboardLayout.refresh()   // letters on the keys changed: posts and labels follow
                    center?.revalidateAll()
                })
            watcher.start()
            inputSourceWatcher = watcher
        }

        updateStatusIcon()
        hotkeyToken = context.hotkeys.observeStates { [weak self] _, _ in self?.updateStatusIcon() }
        notifyOfConflictsOnce()

        if let store = context.settings as? SettingsStore,
           !store.get(.onboardingCompleted), !OnboardingProgress.isDue(settings: store) {
            // A returning user whose settings file was damaged: no welcome guide.
            store.set(.onboardingCompleted, true)
        }
        if let store = context.settings as? SettingsStore, store.damagedBackup != nil {
            context.notices.show(SettingsDamageNotice.make(backup: store.damagedBackup, recovered: store.recoveredKeyCount) { url in
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
        }
        if !context.settings.get(.onboardingCompleted) {
            onboarding.show(step: OnboardingProgress.resumeStep(context.settings))
        } else if V2NoticeController.isDue(settings: context.settings, migratedNow: migration.migratedFromV1) {
            v2NoticePending = true   // shown after the user first opens the menu bar menu, not now
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        enablementTokens.forEach { $0.cancel() }
        enablementTokens = []
        hotkeyToken?.cancel()
        hotkeyToken = nil
        inputSourceWatcher?.stop()
        sensorsToken?.cancel()
        hapticsToken?.cancel()
        instrumentTokens.forEach { $0.cancel() }
        sensorHub?.shutDown()
        settingsController?.close()
        v2NoticeController?.close()
        cheatSheetController?.close()
        #if DEBUG
        diagnosticsController?.close()
        #endif
        context?.commandBar.hide()
        runner?.stopAll()
        env?.center?.releaseAll()
        env?.afterShutdown?()
        (context?.settings as? SettingsStore)?.flush()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    // MARK: Features

    /// Installs the live hub or `NoSensors`. A swap after launch restarts the running features
    /// that captured the old hub when they started (`FeatureRunner.sensorConsumers`): `stop()`
    /// closes their dashboards and panels and drops their subscriptions, and `start()` picks up
    /// the new hub, so nothing keeps showing or reading a hub that was shut down.
    private func installSensors(enabled: Bool) {
        guard let context, enabled != (sensorHub != nil) else { return }
        let swap = { [self] in
            if enabled {
                let hub = LiveSensorHub(power: context.power, settings: context.settings, log: context.log,
                                        directory: context.settingsDirectory)
                sensorHub = hub
                context.sensors = hub
                context.force = hub.force
            } else {
                sensorHub?.shutDown()
                sensorHub = nil
                context.sensors = NoSensors()
                context.force = NoTrackpadForce()
            }
        }
        if let runner {
            runner.restart(FeatureRunner.sensorConsumers, around: swap)
            updateStatusIcon()
        } else {
            swap()   // at launch, before any feature exists
        }
    }

    private func setFeature(_ feature: any FeatureModule, enabled: Bool) {
        runner?.setEnabled(feature, enabled)
        updateStatusIcon()
    }

    // MARK: Status item

    private var conflictCount: Int { env?.center?.conflicts.count ?? 0 }

    /// The status item's glyph: the SF Symbol closest to the ripple mark (a drop inside a ring),
    /// a template image at the standard menu bar size that macOS tints for every state.
    static func statusItemImage() -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(systemSymbolName: "smallcircle.filled.circle", accessibilityDescription: "qalm")?
            .withSymbolConfiguration(config) ?? NSImage(size: NSSize(width: 18, height: 18))
        image.isTemplate = true
        return image
    }

    /// The template glyph; a conflict adds the 4 pt orange caution dot (spec 5.8), and the
    /// description and tooltip say so.
    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let count = conflictCount
        let conflicted = count > 0
        let image = Self.statusItemImage()
        image.accessibilityDescription = conflicted ? "qalm, \(count) shortcut conflict\(count == 1 ? "" : "s")" : "qalm"
        button.image = image
        button.setAccessibilityLabel(image.accessibilityDescription)
        statusBadge?.isHidden = !conflicted
        button.toolTip = conflicted ? "qalm: \(count) shortcut conflict\(count == 1 ? "" : "s")" : "qalm"
    }

    /// Rebuilt every time it opens, so feature items and warnings are always current.
    func menuDidClose(_ menu: NSMenu) {
        // The user opened the menu themselves: now the notice may come forward.
        guard v2NoticePending else { return }
        v2NoticePending = false
        v2NoticeController?.show()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let context, let runner else { return }

        // Every feature's items, in plain groups (Open, Tools, System), each with its shortcut when it has one.
        let sections = runner.runningModules.map { feature -> (feature: FeatureID, items: [NSMenuItem]) in
            let items = feature.menuItems()
            for item in items {
                if let hotkey = StatusMenuLayout.hotkeyByTitle[item.title] {
                    MenuShortcut.decorate(item, hotkey: hotkey, registry: context.hotkeys)
                }
            }
            return (type(of: feature).id, items)
        }
        for (index, group) in StatusMenuLayout.arrange(sections).enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: group.group.title))
            group.items.forEach { menu.addItem($0) }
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
        menu.addItem(item(Instruments.actionTitle(settings: context.settings), #selector(toggleInstruments)))
        let shortcuts = item("Shortcuts…", #selector(openCheatSheet))
        MenuShortcut.decorate(shortcuts, hotkey: CheatSheet.hotkeyID, registry: context.hotkeys)
        menu.addItem(shortcuts)
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        #if DEBUG
        menu.addItem(item("Diagnostics", #selector(openDiagnostics)))
        #endif
        let quit = NSMenuItem(title: "Quit qalm", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func toggleInstruments() {
        if let context { Instruments.toggle(settings: context.settings) }
    }
    @objc func openCheatSheet() { cheatSheetController?.show() }
    @objc func openSettings() { settingsController?.show(tab: .general) }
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
            content.title = "qalm: shortcut conflict"
            content.body = "\(count) shortcut\(count == 1 ? " is" : "s are") switched off because something else on this Mac uses \(count == 1 ? "it" : "them"). Open Settings > Shortcuts from the menu bar."
            try? await center.add(UNNotificationRequest(identifier: "qalm.conflicts", content: content, trigger: nil))
        }
    }
}

/// The status item's conflict badge (spec 5.8): a 4 pt system orange dot, beside the template mark,
/// so the mark itself stays a template that macOS tints for every menu bar state.
@MainActor final class StatusBadgeView: NSView {
    static let diameter: CGFloat = 4
    static let inset: CGFloat = 2

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = Self.diameter / 2
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.systemOrange.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
