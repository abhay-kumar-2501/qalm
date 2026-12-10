import Foundation

/// What "Reset All Settings" leaves alone: the migration markers (so shortcuts are not migrated
/// again), privacy choices, and what the user made or collected (quicklinks, history, calibration,
/// recent items, timers) plus the pauses the user chose on purpose. Everything else goes back to
/// its default.
public enum SettingsReset {
    /// Kept keys declared in QalmCore, taken from the real constants so a rename cannot drift.
    static var coreKept: [String] {
        [
            // Shell markers
            SettingKey<Bool>.onboardingCompleted.name, SettingKey<Bool>.v2NoticeShown.name,
            FeatureDefaultsMigration.markerKey.name,
            // Shortcut migration (resetting these would run the migration again)
            SettingKey<Int?>.hotkeySchemaVersion.name, SettingKey<[String: KeyCombo?]?>.hotkeyBindingsV1Backup.name,
            SettingKey<Bool>.hotkeyInputSourceNoticeShown.name,
            // Clipboard privacy
            SettingKey<Bool>.featureEnabled(.clipboard).name,
            // Things the user collected
            SettingKey<[CommandUsageRecord]>.launcherUsage.name,
        ]
    }

    /// Kept keys declared in feature modules, which QalmCore cannot import. Each module's tests
    /// assert that these names match its own key constants (`SettingsResetKeptNames`).
    public static let moduleKept: [String] = [
        // Clipboard: privacy choices and the pause and retention the user set
        "clipboard.excludedBundleIDs", "clipboard.paused", "clipboard.maxAgeDays",
        // Launcher: things the user made or collected
        "launcher.quicklinks", "launcher.calcHistory", "launcher.emojiRecents", "launcher.currency.pinned",
        "launcher.scriptFolders", "launcher.scriptHashes",
        // Scale calibration (v3; v2 stays until it is migrated; the old scale.calibration,
        // scale.history and scale.maxRaw are retired)
        "scale.calibration.v3", "scale.calibration.v2",
        "capture.recentColors",
        "time.timers", "time.recentDurations", "time.focusLedger",
        "autopilot.spend.daily",
        // Automations: a global pause the user chose
        "automations.paused",
        // Control: the mic level to put back after qalm muted a mic by gain (not a preference;
        // losing it would leave that mic at zero)
        "control.mic.gainBeforeMute",
        // ...and the mics qalm muted with their own mute switch (losing it would leave them muted)
        "control.mic.mutedBySwitch",
    ]

    public static let kept: Set<String> = Set(coreKept + moduleKept)
}
