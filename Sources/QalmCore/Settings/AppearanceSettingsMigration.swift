import Foundation

/// Removes the retired appearance settings. qalm now always uses the native macOS look outside the
/// Island, so `appearance.style` (qalm or System), the ripple and breathing switches, the sound
/// switch that never shipped a sound, and the long-retired glow, grid and scanline switches are
/// dropped from `settings.json`. `appearance.haptics` stays. Safe to run on every launch: it does
/// nothing once the keys are gone.
public enum AppearanceSettingsMigration {
    static let retiredKeys = [
        "appearance.style", "appearance.ripple", "appearance.breathing", "appearance.sound",
        "appearance.glow", "appearance.grid", "appearance.scanlines",
    ]

    @MainActor public static func run(on store: SettingsStore) {
        for key in retiredKeys where store.rawValue(key) != nil {
            store.removeRaw(key)
        }
    }
}
