import Foundation

/// A Settings pane a feature can ask the app shell to show.
public enum SettingsPane: String, Sendable, CaseIterable {
    case general, shortcuts, claude, launcher, windows, clipboard, about

    /// The pane that holds a feature's own settings.
    public static func feature(_ id: FeatureID) -> SettingsPane {
        switch id {
        case .launcher: .launcher
        case .claude: .claude
        case .windows: .windows
        case .clipboard: .clipboard
        }
    }
}

/// An onboarding step a feature can ask the app shell to show (spec section 5.5).
public enum OnboardingStep: Int, Sendable, CaseIterable {
    case welcome, accessibility, screenRecording, apiKey, shortcuts, launchAtLogin
}

/// Opens the shell's own windows. Implemented by the `Avionics` target; features reach it through
/// `AppContext.navigator` and must not open Settings any other way (for example with
/// `showSettingsWindow:`, which the shell does not handle).
@MainActor public protocol AppNavigating: AnyObject {
    func openSettings(_ pane: SettingsPane)
    func openOnboarding(at step: OnboardingStep)
}

/// Used until the shell installs its navigator, and in tests. Records requests, opens nothing.
@MainActor public final class NoAppNavigation: AppNavigating {
    public private(set) var settingsRequests: [SettingsPane] = []
    public private(set) var onboardingRequests: [OnboardingStep] = []
    public init() {}
    public func openSettings(_ pane: SettingsPane) { settingsRequests.append(pane) }
    public func openOnboarding(at step: OnboardingStep) { onboardingRequests.append(step) }
}
