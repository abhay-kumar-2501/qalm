import AppKit
import QalmCore

/// Settings tabs are Core's `SettingsPane`, so features can name one through `AppNavigating`.
typealias SettingsTab = SettingsPane

/// What the Settings and onboarding views need from the app shell.
@MainActor final class ShellEnvironment {
    let context: AppContext
    let center: HotkeyCenter?
    let features: [any FeatureModule]
    var showOnboarding: (OnboardingStep) -> Void = { _ in }
    var showSettings: (SettingsTab) -> Void = { _ in }
    var showCheatSheet: () -> Void = {}

    init(context: AppContext, features: [any FeatureModule]) {
        self.context = context
        self.center = context.hotkeys as? HotkeyCenter
        self.features = features
    }
}

/// The shell's implementation of Core's `AppNavigating`, installed on `AppContext.navigator`.
@MainActor final class ShellNavigator: AppNavigating {
    private weak var settings: SettingsController?
    private weak var onboarding: OnboardingController?

    init(settings: SettingsController, onboarding: OnboardingController) {
        self.settings = settings
        self.onboarding = onboarding
    }

    func openSettings(_ pane: SettingsPane) { settings?.show(tab: pane) }
    func openOnboarding(at step: OnboardingStep) { onboarding?.show(step: step) }
}
