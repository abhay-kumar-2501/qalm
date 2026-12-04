import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct FeatureDefaultsMigrationTests {
    private func store() -> SettingsStore {
        SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    }

    @Test func anExistingInstallKeepsBackgroundTasksAndAutomationsOn() {
        let s = store()
        FeatureDefaultsMigration.run(on: s, settingsExisted: true)
        #expect(s.get(.featureEnabled(.autopilot)) && s.get(.featureEnabled(.automations)))
    }

    @Test func onboardingCompletedAloneCountsAsRanBefore() {
        let s = store()
        s.set(.onboardingCompleted, true)
        FeatureDefaultsMigration.run(on: s, settingsExisted: false)
        #expect(s.get(.featureEnabled(.autopilot)))
    }

    @Test func aNewInstallStartsOff() {
        let s = store()
        FeatureDefaultsMigration.run(on: s, settingsExisted: false)
        #expect(!s.get(.featureEnabled(.autopilot)) && !s.get(.featureEnabled(.automations)))
    }

    @Test func aSavedChoiceIsNeverChangedAndItRunsOnlyOnce() {
        // A file from the old default (on): the user had turned Background tasks off.
        let url = makeTempDirectory().appendingPathComponent("settings.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(#"{"feature.autopilot.enabled": false}"#.utf8).write(to: url)
        let s = SettingsStore(fileURL: url)
        FeatureDefaultsMigration.run(on: s, settingsExisted: true)
        #expect(!s.get(.featureEnabled(.autopilot)) && s.get(.featureEnabled(.automations)))
        s.resetAll(keeping: SettingsReset.kept)               // Reset All keeps the marker...
        FeatureDefaultsMigration.run(on: s, settingsExisted: true)
        #expect(!s.get(.featureEnabled(.automations)))        // ...so it is not switched back on
    }
}
