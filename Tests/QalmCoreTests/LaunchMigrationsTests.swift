import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct LaunchMigrationsTests {
    private func store() -> SettingsStore {
        SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    }

    @Test func aFreshInstallStartsOffAndIsNotTreatedAsV1() {
        let s = store()
        let result = LaunchMigrations.run(on: s, settingsExisted: false)
        #expect(!s.get(.featureEnabled(.autopilot)) && !s.get(.featureEnabled(.automations)))
        #expect(s.get(FeatureDefaultsMigration.markerKey))
        #expect(!result.migratedFromV1)
        #expect(s.get(.hotkeySchemaVersion) == HotkeyMigration.currentVersion)
    }

    @Test func anExistingInstallKeepsWhatItHadAndMigratesFromV1() {
        let s = store()
        let result = LaunchMigrations.run(on: s, settingsExisted: true)
        #expect(s.get(.featureEnabled(.autopilot)) && s.get(.featureEnabled(.automations)))
        #expect(result.migratedFromV1)
    }

    @Test func aFreshInstallThenAnotherLaunchStaysOff() {
        // The Island-only app opens first and creates settings.json; the full app then sees an
        // existing file. The markers written by the first run keep it a new install.
        let s = store()
        LaunchMigrations.run(on: s, settingsExisted: false)
        let second = LaunchMigrations.run(on: s, settingsExisted: true)
        #expect(!s.get(.featureEnabled(.autopilot)) && !s.get(.featureEnabled(.automations)))
        #expect(!second.migratedFromV1)
    }

    @Test func completedOnboardingCountsAsAnExistingInstall() {
        let s = store()
        s.set(.onboardingCompleted, true)
        let result = LaunchMigrations.run(on: s, settingsExisted: false)
        #expect(s.get(.featureEnabled(.autopilot)))
        #expect(result.migratedFromV1)
    }
}
