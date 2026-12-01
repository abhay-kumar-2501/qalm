import Foundation

/// A Settings pane a feature can ask the app shell to show.
public enum SettingsPane: String, Sendable, CaseIterable {
    case general, shortcuts, claude, launcher, windows, clipboard, about      // v1
    case appearance, island, telemetry, sensors, scale, capture, control, time, autopilot, automations   // v2

    /// The pane that holds a feature's own settings.
    public static func feature(_ id: FeatureID) -> SettingsPane {
        switch id {
        case .launcher: .launcher
        case .claude: .claude
        case .windows: .windows
        case .clipboard: .clipboard
        case .island: .island
        case .telemetry: .telemetry
        case .scale: .scale
        case .capture: .capture
        case .control: .control
        case .time: .time
        case .autopilot: .autopilot
        case .automations: .automations
        case .sensors: .sensors
        }
    }
}

/// An onboarding step a feature can ask the app shell to show (v1 spec 5.5; v2 spec 11.2).
public enum OnboardingStep: Int, Sendable, CaseIterable {
    case welcome, accessibility, screenRecording, apiKey, shortcuts, hud, launchAtLogin   // `hud` ("Your cockpit") is new
}

/// Opens the shell's own windows. Implemented by the `qalm` target; features reach it through
/// `AppContext.navigator` and must not open Settings any other way (for example with
/// `showSettingsWindow:`, which the shell does not handle).
@MainActor public protocol AppNavigating: AnyObject {
    func openSettings(_ pane: SettingsPane)
    func openOnboarding(at step: OnboardingStep)
    /// Shows the Telemetry dashboard (spec 7; the readout's "Open Telemetry", 8.1). Default:
    /// Settings > Telemetry, for navigators that cannot reach the dashboard.
    func openTelemetryDashboard()
}

public extension AppNavigating {
    func openTelemetryDashboard() { openSettings(.telemetry) }
}

/// Used until the shell installs its navigator, and in tests. Records requests, opens nothing.
@MainActor public final class NoAppNavigation: AppNavigating {
    public private(set) var settingsRequests: [SettingsPane] = []
    public private(set) var onboardingRequests: [OnboardingStep] = []
    public private(set) var telemetryDashboardRequests = 0
    public init() {}
    public func openSettings(_ pane: SettingsPane) { settingsRequests.append(pane) }
    public func openOnboarding(at step: OnboardingStep) { onboardingRequests.append(step) }
    public func openTelemetryDashboard() { telemetryDashboardRequests += 1 }
}
