import AppKit
import MACECore

enum SettingsTab: Hashable {
    case general, shortcuts, claude, launcher, windows, clipboard, about

    static func feature(_ id: FeatureID) -> SettingsTab {
        switch id {
        case .launcher: .launcher
        case .claude: .claude
        case .windows: .windows
        case .clipboard: .clipboard
        }
    }
}

/// What the Settings and onboarding views need from the app shell.
@MainActor final class ShellEnvironment {
    let context: AppContext
    let center: HotkeyCenter?
    let features: [any FeatureModule]
    var showOnboarding: () -> Void = {}
    var showSettings: (SettingsTab) -> Void = { _ in }

    init(context: AppContext, features: [any FeatureModule]) {
        self.context = context
        self.center = context.hotkeys as? HotkeyCenter
        self.features = features
    }
}
