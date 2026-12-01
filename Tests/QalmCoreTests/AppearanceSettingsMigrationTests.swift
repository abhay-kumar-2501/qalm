import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct AppearanceSettingsMigrationTests {
    let directory = makeTempDirectory()
    var fileURL: URL { directory.appendingPathComponent("settings.json") }

    private func store(_ json: String) throws -> SettingsStore {
        try json.write(to: fileURL, atomically: true, encoding: .utf8)
        return SettingsStore(fileURL: fileURL)
    }

    private static let legacy = """
    {"appearance.style": "system", "appearance.ripple": false, "appearance.breathing": true,
     "appearance.sound": false, "appearance.glow": true, "appearance.grid": false,
     "appearance.scanlines": true, "appearance.haptics": false}
    """

    @Test func retiredKeysAreRemovedAndHapticsIsKept() throws {
        let store = try store(Self.legacy)
        for key in AppearanceSettingsMigration.retiredKeys { #expect(store.rawValue(key) != nil) }
        AppearanceSettingsMigration.run(on: store)
        for key in AppearanceSettingsMigration.retiredKeys { #expect(store.rawValue(key) == nil, "\(key)") }
        #expect(store.get(.appearanceHaptics) == false)
        store.flush()
        let reloaded = SettingsStore(fileURL: fileURL)
        for key in AppearanceSettingsMigration.retiredKeys { #expect(reloaded.rawValue(key) == nil) }
        #expect(reloaded.get(.appearanceHaptics) == false)
    }

    @Test func runningTwiceChangesNothingTheSecondTime() throws {
        let store = try store(Self.legacy)
        AppearanceSettingsMigration.run(on: store)
        store.flush()
        AppearanceSettingsMigration.run(on: store)
        #expect(!store.hasPendingWrite)
        #expect(store.get(.appearanceHaptics) == false)
    }

    @Test func nothingStoredMeansNothingHappens() {
        let store = SettingsStore(fileURL: fileURL)
        AppearanceSettingsMigration.run(on: store)
        #expect(!store.hasPendingWrite)
    }
}
