import Foundation

/// Background tasks and Automations now start off for a new install. Someone who already ran qalm
/// had them on (that was the default), so they keep that: once, a missing switch is written as on.
/// Runs once (a marker), so "Reset All Settings" later does not switch them back on.
public enum FeatureDefaultsMigration {
    public static let markerKey = SettingKey<Bool>("shell.featureDefaultsMigrated", default: false)
    static let features: [FeatureID] = [.autopilot, .automations]

    /// - Parameter settingsExisted: `settings.json` was there before this launch.
    @MainActor public static func run(on store: SettingsStore, settingsExisted: Bool) {
        guard !store.get(markerKey) else { return }
        let ranBefore = settingsExisted || store.get(.onboardingCompleted)
        if ranBefore {
            for id in features {
                let key = SettingKey<Bool>.featureEnabled(id)
                if store.rawValue(key.name) == nil { store.set(key, true) }
            }
        }
        store.set(markerKey, true)
    }
}
