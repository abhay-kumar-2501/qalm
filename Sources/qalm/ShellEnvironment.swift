import AppKit
import QalmCore
import QalmTelemetry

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
    /// Runs during quit, after features stop and before settings are saved ("Remove All qalm Data").
    var afterShutdown: (() -> Void)?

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
    private weak var telemetry: TelemetryFeature?

    init(settings: SettingsController, onboarding: OnboardingController, telemetry: TelemetryFeature? = nil) {
        self.settings = settings
        self.onboarding = onboarding
        self.telemetry = telemetry
    }

    func openSettings(_ pane: SettingsPane) { settings?.show(tab: pane) }
    func openOnboarding(at step: OnboardingStep) { onboarding?.show(step: step) }
    /// The dashboard while Telemetry is on; Settings > Telemetry (where it is switched on) otherwise.
    func openTelemetryDashboard() {
        if telemetry?.showDashboard() != true { openSettings(.telemetry) }
    }
}
