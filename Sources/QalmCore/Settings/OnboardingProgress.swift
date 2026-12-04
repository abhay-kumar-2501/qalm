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

    /// Whether the welcome guide should open at launch. Not after it was finished or skipped, and
    /// not when a damaged-settings backup exists: that qalm ran here before, and only the settings
    /// file was lost, so the guide would make a returning user start over.
    @MainActor public static func isDue(settings: SettingsStore) -> Bool {
        !settings.get(.onboardingCompleted) && !settings.hasBackup
    }
}

/// The one-time notice after `settings.json` was found damaged and replaced.
public enum SettingsDamageNotice {
    public static let message = "qalm's settings file was damaged; defaults restored."

    /// `reveal` shows the backup in Finder. Nil when the damaged file could not be kept.
    @MainActor public static func make(backup: URL?, reveal: @escaping @MainActor @Sendable (URL) -> Void) -> Notice {
        Notice(id: "settings.damaged", title: "Settings restored", message: message, symbol: "exclamationmark.triangle",
               actions: backup.map { url in
                   [Notice.Action(id: "settings.revealBackup", title: "Reveal backup", role: .primary) { reveal(url) }]
               } ?? [])
    }
}
