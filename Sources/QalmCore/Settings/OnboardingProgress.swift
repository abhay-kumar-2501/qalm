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
        if settings.get(.onboardingCompleted) { return false }
        // A recent backup and a settings file that was there at launch: an existing install.
        return !(settings.hasRecentBackup() && settings.fileExistedAtLaunch)
    }
}

/// The one-time notice after `settings.json` was found damaged and replaced.
public enum SettingsDamageNotice {
    public static let message = "qalm's settings file was damaged, so default settings were restored."
    public static let recoveredMessage = "qalm's settings file was damaged. Some settings were recovered, and the rest were reset to defaults."

    /// `reveal` shows the backup in Finder. Nil when the damaged file could not be kept.
    @MainActor public static func make(backup: URL?, recovered: Int = 0, reveal: @escaping @MainActor @Sendable (URL) -> Void) -> Notice {
        Notice(id: "settings.damaged", title: "Settings restored", message: recovered > 0 ? recoveredMessage : message, symbol: "exclamationmark.triangle",
               actions: backup.map { url in
                   [Notice.Action(id: "settings.revealBackup", title: "Show Backup in Finder", role: .primary) { reveal(url) }]
               } ?? [])
    }
}

/// Words the welcome guide shows that depend on the user's real shortcuts.
public enum OnboardingText {
    public static let welcomeIntro = "qalm adds a few things to your Mac, all switchable: a command bar, Claude, keyboard window snapping with a window switcher, clipboard history, and live readouts of what your Mac is doing."

    /// The shortcut `id` has right now, as keys ("⌃⌥D"), or nil when it has none or cannot be used
    /// (cleared, or clashing with something else). Follows rebinding, so help text never lies.
    @MainActor public static func shortcut(_ id: HotkeyID, in registry: any HotkeyRegistering) -> String? {
        switch registry.state(of: id) {
        case .active(let combo), .suspended(let combo): combo.displayString
        default: nil
        }
    }

    /// The "Your instruments" opening line; a shortcut is mentioned only when one is set.
    public static func instrumentsIntro(dashboardShortcut: String?, scaleShortcut: String?) -> String {
        let dashboard = dashboardShortcut.map { " (\($0))" } ?? ""
        let scale = scaleShortcut.map { " (\($0))" } ?? ""
        return "qalm can show what your Mac is doing: an Island around the notch, a readout in the menu bar, a Mac Stats dashboard\(dashboard) and a trackpad scale\(scale). Each has its own switch in Settings."
    }
}
