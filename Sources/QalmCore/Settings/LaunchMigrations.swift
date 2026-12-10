import Foundation

/// Everything that runs on the stored settings at launch, before any feature starts. Shared by the
/// full app and the Island-only app, so a fresh install gets the same first-launch markers
/// whichever app opens first (otherwise the other one would treat a new user as an existing one).
public enum LaunchMigrations {
    /// - Parameters:
    ///   - settings: the app's store. The store migrations run only on the real `SettingsStore`.
    ///   - settingsExisted: whether `settings.json` was there when the store opened (see
    ///     `SettingsStore.fileExistedAtLaunch`); a new install is not an existing one.
    /// - Returns: the hotkey migration's result, for the v2 notice.
    @MainActor @discardableResult
    public static func run(on settings: any SettingsStoring, settingsExisted: Bool) -> HotkeyMigration.Result {
        // Autopilot settings stored under their earlier names or shapes.
        if let store = settings as? SettingsStore {
            AutopilotSettingsMigration.run(on: store)
            FeatureDefaultsMigration.run(on: store, settingsExisted: settingsExisted)   // Background tasks and Automations: keep what an existing user had
            AppearanceSettingsMigration.run(on: store)   // the qalm/System style and motion switches are gone
        }

        // v1 -> v2 bindings (spec 2.8), before any feature declares a hotkey.
        return HotkeyMigration.migrateIfNeeded(
            settings: settings,
            isExistingInstall: settingsExisted || settings.get(.onboardingCompleted))
    }
}
