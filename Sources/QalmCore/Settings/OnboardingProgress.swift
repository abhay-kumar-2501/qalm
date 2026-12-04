import Foundation

/// Remembers the onboarding step, so "Show Setup Guide…" resumes where the user stopped.
public enum OnboardingProgress {
    public static let key = SettingKey<Int>("app.onboardingStep", default: 0)

    @MainActor public static func resumeStep(_ settings: any SettingsStoring) -> OnboardingStep {
        OnboardingStep(rawValue: settings.get(key)) ?? .welcome
    }

    @MainActor public static func record(_ step: OnboardingStep, in settings: any SettingsStoring) {
        settings.set(key, step.rawValue)
    }

    /// Finished: the next guide starts from the top.
    @MainActor public static func finish(_ settings: any SettingsStoring) {
        settings.set(key, 0)
    }
}
