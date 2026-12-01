import AppKit
import Observation
import QalmCore
import SwiftUI

/// Holds the running engine for the Settings pane, which may be built before the feature starts
/// or after it stops.
@MainActor @Observable final class AutomationsHost {
    var engine: AutomationEngine?
}

/// Target for the menu item; `NSMenuItem.target` is not retained.
@MainActor private final class PauseMenuTarget: NSObject {
    let toggle: @MainActor () -> Void
    init(toggle: @escaping @MainActor () -> Void) { self.toggle = toggle }
    @objc func togglePause() { toggle() }
}

/// Automations: rules that run while qalm runs (spec 10B). WHEN a taxonomy leaf changes AND
/// conditions hold, DO verbs. Owns no sensors and no capabilities; installs nothing in macOS.
@MainActor public final class AutomationsFeature: FeatureModule {
    public static let id: FeatureID = .automations
    private let context: AppContext
    private let host = AutomationsHost()
    private var menuTarget: PauseMenuTarget?

    public init(context: AppContext) {
        self.context = context
    }

    public func start() {
        guard host.engine == nil else { return }
        let engine = AutomationEngine(context: context)
        engine.start()
        host.engine = engine
    }

    public func stop() {
        host.engine?.stop()
        host.engine = nil
        menuTarget = nil
    }

    public var commandProviders: [any CommandProvider] { [] }

    public func makeSettingsView() -> AnyView? {
        AnyView(AutomationsPane(host: host))
    }

    /// "Pause Automations" / "Resume Automations" in the menu bar menu (10B.4).
    public func menuItems() -> [NSMenuItem] {
        guard let engine = host.engine else { return [] }
        let target = PauseMenuTarget { [weak engine] in engine?.setPaused(!(engine?.isPaused ?? false)) }
        menuTarget = target
        let item = NSMenuItem(title: engine.isPaused ? "Resume Automations" : "Pause Automations",
                              action: #selector(PauseMenuTarget.togglePause), keyEquivalent: "")
        item.target = target
        item.image = NSImage(systemSymbolName: engine.isPaused ? "play.circle" : "pause.circle", accessibilityDescription: nil)
        return [item]
    }
}
