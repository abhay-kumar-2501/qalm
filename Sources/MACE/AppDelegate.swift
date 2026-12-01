import AppKit
import MACECore
import MACEClaude
import MACEClipboard
import MACELauncher
import MACEWindows

/// Minimal shell: builds the context, constructs the four features, registers their command
/// providers, starts the enabled ones and shows a status item. The shell owner fleshes this out
/// (Settings, onboarding, conflict badge, feature toggles).
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var context: AppContext?
    private var features: [any FeatureModule] = []
    private var running: Set<FeatureID> = []
    private var statusItem: NSStatusItem?
    private var enablementTokens: [ObservationToken] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let context = AppContext.live()
        self.context = context

        let featureTypes: [any FeatureModule.Type] = [
            LauncherFeature.self, ClaudeFeature.self, WindowsFeature.self, ClipboardFeature.self,
        ]
        features = featureTypes.map { $0.init(context: context) }

        for feature in features {
            let id = type(of: feature).id
            setFeature(feature, enabled: context.settings.get(.featureEnabled(id)))
            enablementTokens.append(context.settings.observe(.featureEnabled(id)) { [weak self, weak feature] enabled in
                guard let self, let feature else { return }
                self.setFeature(feature, enabled: enabled)
            })
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: "MACE")
        item.menu = makeMenu()
        statusItem = item
    }

    func applicationWillTerminate(_ notification: Notification) {
        for feature in features where running.contains(type(of: feature).id) { feature.stop() }
        (context?.hotkeys as? HotkeyCenter)?.releaseAll()
        (context?.settings as? SettingsStore)?.flush()
    }

    private func setFeature(_ feature: any FeatureModule, enabled: Bool) {
        guard let context else { return }
        let id = type(of: feature).id
        if enabled, !running.contains(id) {
            feature.commandProviders.forEach { context.commandBar.register($0) }
            feature.start()
            running.insert(id)
        } else if !enabled, running.contains(id) {
            feature.stop()
            feature.commandProviders.forEach { context.commandBar.unregister(providerID: $0.id) }
            running.remove(id)
        }
        statusItem?.menu = makeMenu()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Command Bar", action: #selector(openCommandBar), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        for feature in features where running.contains(type(of: feature).id) {
            let items = feature.menuItems()
            if !items.isEmpty {
                menu.addItem(.separator())
                items.forEach { menu.addItem($0) }
            }
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit MACE", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    @objc private func openCommandBar() {
        context?.commandBar.show(prefill: nil)
    }
}
