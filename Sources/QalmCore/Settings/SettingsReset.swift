import Foundation

/// What "Reset All Settings" leaves alone: the migration markers (so shortcuts are not migrated
/// again), privacy choices, and what the user made or collected (quicklinks, history, calibration,
/// recent items, timers). Everything else goes back to its default.
public enum SettingsReset {
    public static let kept: Set<String> = [
        // Shell markers
        "app.onboardingCompleted", "shell.v2NoticeShown",
        // Shortcut migration (resetting these would run the migration again)
        "hotkeys.schemaVersion", "hotkeys.bindings.v1", "hotkeys.inputSourceNoticeShown",
        // Clipboard privacy
        "clipboard.excludedBundleIDs", "feature.clipboard.enabled",
        // Things the user made or collected
        "launcher.quicklinks", "launcher.calcHistory", "launcher.emojiRecents", "launcher.currency.pinned",
        "launcher.usage", "launcher.scriptFolders", "launcher.scriptHashes",
        "scale.calibration", "scale.history", "scale.maxRaw",
        "capture.recentColors",
        "time.timers", "time.recentDurations", "time.focusLedger",
        "autopilot.spend.daily",
    ]
}
